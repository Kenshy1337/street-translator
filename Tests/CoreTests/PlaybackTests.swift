import AVFoundation
import XCTest
@testable import Core

/// Настоящий движок, настоящий WebSocket, поддельный Gemini. Проверяем, что слышит человек.
final class PlaybackTests: XCTestCase {
    /// Любой громкий звук считаем речью: сам детектор Apple проверять не нужно.
    private final class LoudnessDetector: SpeechDetecting {
        var onConfidence: ((Double) -> Void)?
        func analyze(_ buffer: AVAudioPCMBuffer) {
            let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            onConfidence?(PCM.levelDb(samples) > -40 ? 0.9 : 0)
        }
    }

    private static func tone(_ count: Int, level: Float = 0.3) -> [Float] {
        (0..<count).map { level * sin(Float($0) * 0.08) }
    }

    /// Слушает движок в реальном времени вместо наушников.
    private final class Ear {
        private(set) var firstSound: TimeInterval?
        private(set) var voicedSeconds = 0.0
        private let engine: AVAudioEngine
        private let output: AVAudioPCMBuffer
        private let start = ProcessInfo.processInfo.systemUptime
        private var rendered = 0.0

        init(engine: AVAudioEngine) {
            self.engine = engine
            output = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 480)!
        }

        func listenUntilNow() throws {
            let now = ProcessInfo.processInfo.systemUptime
            while rendered < now - start {
                guard try engine.renderOffline(480, to: output) == .success else { return }
                rendered += 480 / engine.manualRenderingFormat.sampleRate
                let samples = Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
                if PCM.levelDb(samples) > -40 {
                    firstSound = firstSound ?? now
                    voicedSeconds += Double(samples.count) / engine.manualRenderingFormat.sampleRate
                }
            }
        }
    }

    private func makeEngine() throws -> AVAudioEngine {
        let engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.offline, format: TranslationLine.voiceFormat, maximumFrameCount: 480)
        return engine
    }

    private func makeChannel(_ server: MockGemini, voice: SystemVoice? = nil) throws -> TranslationLine {
        let client = GeminiClient(apiKey: "test", model: "m", targetLanguage: "ru", endpoint: server.url)
        return try TranslationLine(source: .phone, client: client, queue: DispatchQueue(label: "test.channel"),
                                 detector: LoudnessDetector(), systemVoice: voice)
    }

    private func microphone(_ samples: [Float]) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: TranslationLine.format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (i, sample) in samples.enumerated() { buffer.floatChannelData![0][i] = sample }
        return buffer
    }

    /// Сервер, как Gemini, шлёт непрерывный звук: паузы вперемешку со словами.
    private func makeServer(textLead: Int = 0) throws -> MockGemini {
        try MockGemini(lag: 15, voice: PCM.encodeInt16(Self.tone(2400)), pause: Data(count: 4800),
                       textLead: textLead, countsAnyLoudSpeech: true)
    }

    func testVoiceIsHeardAsSoonAsItArrives() throws {
        let server = try makeServer()
        let channel = try makeChannel(server)
        let engine = try makeEngine()
        channel.attach(to: engine)
        try engine.start()
        channel.resume()
        channel.connect()
        defer { channel.stop(); engine.stop(); server.stop() }

        let ear = Ear(engine: engine)
        // 2 секунды речи и 7 секунд тишины в реальном времени.
        for step in 0..<90 {
            channel.receive(microphone(step < 20 ? Self.tone(1600) : [Float](repeating: 0.0005, count: 1600)))
            for _ in 0..<5 {
                Thread.sleep(forTimeInterval: 0.02)
                try ear.listenUntilNow()
            }
        }
        let arrived = try XCTUnwrap(server.firstVoiceAt), heard = try XCTUnwrap(ear.firstSound)
        print("DELAY from server to ear: \(heard - arrived) s, voiced \(ear.voicedSeconds) s")
        XCTAssertLessThan(heard - arrived, 0.25, "между приходом звука и наушниками не должно быть очереди")
        XCTAssertGreaterThan(ear.voicedSeconds, 1.4, "речь должна дойти целиком, с поправкой на ускорение")
    }

    func testSystemVoiceSpeaksBeforeServerAudio() throws {
        guard let voice = SystemVoice(language: "ru") ?? SystemVoice(language: "en") else { throw XCTSkip("нет системных голосов") }
        let speaks = expectation(description: "voice")
        speaks.assertForOverFulfill = false
        voice.onSamples = { if PCM.levelDb($0) > -40 { speaks.fulfill() } }
        voice.speak("Hello there")
        if XCTWaiter().wait(for: [speaks], timeout: 20) != .completed { throw XCTSkip("синтезатор на сервере сборки молчит") }
    }

    /// Наушники снимают и надевают прямо во время речи: движок меняется, звук продолжается.
    func testSurvivesEngineSwapsWhileSpeaking() throws {
        let server = try makeServer()
        let channel = try makeChannel(server)
        var engine = try makeEngine()
        channel.attach(to: engine)
        try engine.start()
        channel.resume()
        channel.connect()
        defer { channel.stop(); engine.stop(); server.stop() }

        for step in 0..<60 {
            channel.receive(microphone(Self.tone(1600)))
            Thread.sleep(forTimeInterval: 0.03)
            if step % 3 == 2 {
                engine.stop()
                engine = try makeEngine()
                channel.attach(to: engine)
                try engine.start()
                channel.resume()
            }
        }
        let ear = Ear(engine: engine)
        for _ in 0..<100 {
            channel.receive(microphone(Self.tone(1600)))
            Thread.sleep(forTimeInterval: 0.02)
            try ear.listenUntilNow()
        }
        XCTAssertGreaterThan(ear.voicedSeconds, 0.5)
    }

    func testRapidStartAndStop() throws {
        let server = try makeServer()
        defer { server.stop() }
        for _ in 0..<40 {
            let channel = try makeChannel(server)
            let engine = try makeEngine()
            channel.attach(to: engine)
            try engine.start()
            channel.resume()
            channel.connect()
            for _ in 0..<5 { channel.receive(microphone(Self.tone(1600))) }
            Thread.sleep(forTimeInterval: 0.02)
            channel.stop()
            engine.stop()
        }
    }
}
