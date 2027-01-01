import Foundation
import Network
@testable import Core

/// Игрушечный Gemini: на каждый кусочек речи отвечает кусочком перевода, но на 4 секунды позже
/// по часам входящего звука. Нет звука на входе — часы стоят.
final class MockGemini {
    static let speech = Data(repeating: 0x22, count: 3200)
    static let room = Data(repeating: 0x01, count: 3200)
    private let lag: Int
    /// Звук перевода и паузы. Без паузы сервер молчит, когда переводить нечего.
    private let voice: Data
    private let pause: Data?
    /// На сколько текст опережает звук.
    private let textLead: Int
    private let countsAnyLoudSpeech: Bool

    private let listener: NWListener
    private let queue = DispatchQueue(label: "mock")
    private var connections: [NWConnection] = []
    private var clock = 0
    private var due: [Int] = []
    private var textDue: [Int] = []
    private var speechCount = 0
    private var firstVoice: TimeInterval?

    var received: Int { queue.sync { speechCount } }
    var url: URL { URL(string: "ws://127.0.0.1:\(listener.port!.rawValue)")! }

    var firstVoiceAt: TimeInterval? { queue.sync { firstVoice } }

    init(lag: Int = 40, voice: Data = Data([0x22, 0x22]), pause: Data? = nil, textLead: Int = 0, countsAnyLoudSpeech: Bool = false) throws {
        self.countsAnyLoudSpeech = countsAnyLoudSpeech
        self.lag = lag
        self.voice = voice
        self.pause = pause
        self.textLead = textLead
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
        if pcm == Self.speech || (countsAnyLoudSpeech && PCM.levelDb(PCM.decodeInt16(pcm)) > -40) {
            speechCount += 1
            due.append(clock + lag)
            textDue.append(clock + lag - textLead)
        }
        while let next = textDue.first, next <= clock {
            textDue.removeFirst()
            send(#"{"serverContent":{"outputTranscription":{"text":"слово "}}}"#, connection)
        }
        var spoke = false
        while let next = due.first, next <= clock {
            due.removeFirst()
            spoke = true
            firstVoice = firstVoice ?? ProcessInfo.processInfo.systemUptime
            send(audio: voice, connection)
        }
        if !spoke, let pause { send(audio: pause, connection) }
    }

    private func send(audio: Data, _ connection: NWConnection) {
        send(#"{"serverContent":{"modelTurn":{"parts":[{"inlineData":{"data":"\#(audio.base64EncodedString())"}}]}}}"#, connection)
    }

    private func send(_ text: String, _ connection: NWConnection) {
        let context = NWConnection.ContentContext(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        connection.send(content: Data(text.utf8), contentContext: context, completion: .idempotent)
    }
}
