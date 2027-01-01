import AVFoundation
import Network
import XCTest
@testable import Core

/// Проверяет весь путь по настоящему WebSocket: детектор → клиент → сервер → перевод.
/// Сервер ведёт себя как Gemini: отстаёт и выдаёт перевод только в ответ на входящий звук.
final class TranslationTailTests: XCTestCase {
    func testLastWordIsNotSwallowed() throws {
        let fixed = try run(gate: SpeechGate())
        XCTAssertEqual(fixed.heard, fixed.spoken, "перевод должен договорить всё до конца")
    }

    /// Старое поведение: звук обрывается сразу после паузы. Тест доказывает, что сервер воспроизводит ошибку.
    func testWithoutTailTheEndIsLost() throws {
        var old = SpeechGate()
        old.minTailChunks = 0
        old.maxTailChunks = 0
        let result = try run(gate: old)
        XCTAssertLessThan(result.heard, result.spoken)
    }

    func testReconnectsAfterServerClosesSession() throws {
        let server = try MockGemini()
        let client = GeminiClient(apiKey: "test", model: "m", targetLanguage: "ru", endpoint: server.url)
        defer { client.stop(); server.stop() }
        let first = expectation(description: "first"), second = expectation(description: "second")
        var readies = 0
        client.onEvent = { event in
            guard event == .ready else { return }
            readies += 1
            (readies == 1 ? first : second).fulfill()
        }
        client.connect()
        wait(for: [first], timeout: 10)
        server.dropConnections()
        Thread.sleep(forTimeInterval: 0.5)
        client.send([MockGemini.speech])
        wait(for: [second], timeout: 10)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(server.received, 1, "речь после обрыва не теряется")
    }

    /// Вторая подозреваемая: ускорение голоса не должно съедать конец фразы.
    func testSpeedUpKeepsTheEnd() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
        let engine = AVAudioEngine(), player = AVAudioPlayerNode(), pitch = AVAudioUnitTimePitch()
        engine.attach(player); engine.attach(pitch)
        engine.connect(player, to: pitch, format: format)
        engine.connect(pitch, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        pitch.rate = 1.25
        try engine.start()

        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_000)!
        buffer.frameLength = 24_000
        for i in 0..<24_000 { buffer.floatChannelData![0][i] = 0.5 * sin(Float(i) * 0.06) }
        player.scheduleBuffer(buffer, completionHandler: nil)
        player.play()

        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        var loudFrames = 0
        while engine.manualRenderingSampleTime < 72_000 {
            guard try engine.renderOffline(1024, to: output) == .success else { break }
            let samples = Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
            if PCM.levelDb(samples) > -30 { loudFrames += samples.count }
        }
        XCTAssertEqual(Double(loudFrames) / 24_000, 1 / 1.25, accuracy: 0.12)
    }

    private func run(gate: SpeechGate) throws -> (spoken: Int, heard: Int) {
        var gate = gate
        let server = try MockGemini()
        let client = GeminiClient(apiKey: "test", model: "m", targetLanguage: "ru", endpoint: server.url)
        defer { client.stop(); server.stop() }

        let ready = expectation(description: "ready")
        let lock = NSLock()
        var heard = 0, tick = 0, lastVoice = -100
        client.onEvent = { event in
            if event == .ready { ready.fulfill() }
            if case .audio = event { lock.withLock { heard += 1; lastVoice = tick } }
        }
        client.connect()
        wait(for: [ready], timeout: 10)

        // 4 секунды речи, потом 16 секунд тишины; время ускорено в 20 раз.
        for index in 0..<200 {
            let speech = index < 40
            let isTranslating = lock.withLock { tick = index; return index - lastVoice < 15 }
            let chunks = gate.process(speech ? MockGemini.speech : MockGemini.room, confidence: speech ? 0.9 : 0,
                                      levelDb: speech ? -30 : -55, isTranslating: isTranslating)
            if !chunks.isEmpty { client.send(chunks) }
            Thread.sleep(forTimeInterval: 0.005)
        }
        Thread.sleep(forTimeInterval: 0.5)
        return (40, lock.withLock { heard })
    }
}

/// Игрушечный Gemini: на каждый кусочек речи отвечает кусочком перевода, но на 4 секунды позже
/// по часам входящего звука. Нет звука на входе — часы стоят.
private final class MockGemini {
    static let speech = Data(repeating: 0x22, count: 3200)
    static let room = Data(repeating: 0x01, count: 3200)
    private static let lag = 40

    private let listener: NWListener
    private let queue = DispatchQueue(label: "mock")
    private var connections: [NWConnection] = []
    private var clock = 0
    private var due: [Int] = []
    private var speechCount = 0

    var received: Int { queue.sync { speechCount } }
    var url: URL { URL(string: "ws://127.0.0.1:\(listener.port!.rawValue)")! }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        listener = try NWListener(using: parameters, on: .any)
        let started = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if $0 == .ready { started.signal() } }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.connections.append(connection)
            connection.start(queue: self.queue)
            self.receive(connection)
        }
        listener.start(queue: queue)
        guard started.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
    }

    func stop() { listener.cancel(); dropConnections() }

    func dropConnections() {
        queue.sync { connections.forEach { $0.cancel() }; connections = [] }
    }

    private func receive(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil, let data, !data.isEmpty else { return }
            self.answer(data, connection)
            self.receive(connection)
        }
    }

    private func answer(_ data: Data, _ connection: NWConnection) {
        let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if message?["setup"] != nil { send(#"{"setupComplete":{}}"#, connection); return }
        let audio = (message?["realtimeInput"] as? [String: Any])?["audio"] as? [String: Any]
        guard let pcm = (audio?["data"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return }
        clock += 1
        if pcm == Self.speech { speechCount += 1; due.append(clock + Self.lag) }
        while let next = due.first, next <= clock {
            due.removeFirst()
            send(#"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"data":"IiI="}}]}}}"#, connection)
        }
    }

    private func send(_ text: String, _ connection: NWConnection) {
        let context = NWConnection.ContentContext(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        connection.send(content: Data(text.utf8), contentContext: context, completion: .idempotent)
    }
}
