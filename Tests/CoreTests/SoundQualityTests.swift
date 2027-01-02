import AVFoundation
import XCTest
@testable import Core

/// Ищет хрип: разрывы, перегрузку и щелчки.
final class SoundQualityTests: XCTestCase {
    private func tone(_ count: Int, level: Float = 0.3, period: Float = 160, from offset: Int = 0) -> [Float] {
        (0..<count).map { level * sin(2 * .pi * Float($0 + offset) / period) }
    }

    /// Самый большой скачок между соседними отсчётами: щелчок виден сразу.
    private func biggestStep(_ samples: [Float]) -> Float {
        zip(samples, samples.dropFirst()).reduce(0) { max($0, abs($1.1 - $1.0)) }
    }

    // MARK: Скорость

    func testNormalSpeedIsUntouched() {
        var compressor = TimeCompressor()
        let source = tone(5000)
        XCTAssertEqual(compressor.process(source, rate: 1), source)
    }

    func testSpeedUpIsShorterSmoothAndSamePitch() {
        for rate: Float in [1.1, 1.2, 1.3] {
            var compressor = TimeCompressor()
            let source = tone(48_000)
            var output: [Float] = []
            for start in stride(from: 0, to: source.count, by: 1111) {
                output += compressor.process(Array(source[start..<min(start + 1111, source.count)]), rate: rate)
            }
            output += compressor.flush()
            XCTAssertEqual(Float(output.count), 48_000 / rate, accuracy: 900)
            XCTAssertLessThan(biggestStep(output), biggestStep(source) * 1.5, "щелчок при скорости \(rate)")
            let crossings = zip(output, output.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
            XCTAssertEqual(Float(output.count) / Float(crossings), 160, accuracy: 3, "высота голоса изменилась")
        }
    }

    func testChangingSpeedDoesNotClickOrLoseSound() {
        var compressor = TimeCompressor()
        let source = tone(48_000)
        var output: [Float] = []
        let rates: [Float] = [1, 1.2, 1, 1.3, 1.05, 1, 1.15]
        for (i, start) in stride(from: 0, to: source.count, by: 2400).enumerated() {
            output += compressor.process(Array(source[start..<min(start + 2400, source.count)]), rate: rates[i % rates.count])
        }
        output += compressor.flush()
        XCTAssertLessThan(biggestStep(output), biggestStep(source) * 1.5)
        XCTAssertGreaterThan(output.count, 38_000)
    }

    // MARK: Громкость

    func testLimiterNeverClips() {
        var limiter = Limiter()
        var output: [Float] = []
        for i in 0..<40 { output += limiter.process(tone(2400, level: i % 2 == 0 ? 0.98 : 0.2, from: i * 2400), gain: 2) }
        // После первых миллисекунд ни один отсчёт не упирается в потолок.
        let clipped = output.dropFirst(240).filter { abs($0) >= 0.999 }.count
        XCTAssertLessThan(Double(clipped) / Double(output.count), 0.001)
    }

    func testLimiterKeepsNormalVoiceExact() {
        var limiter = Limiter()
        let source = tone(4800)
        XCTAssertEqual(limiter.process(Array(source[..<2000]), gain: 1) + limiter.process(Array(source[2000...]), gain: 1) + limiter.flush(gain: 1), source)
    }

    func testVolumeChangesSmoothly() {
        var limiter = Limiter()
        let source = [Float](repeating: 0.3, count: 2400)
        let output = limiter.process(source, gain: 1) + limiter.process(source, gain: 0.2) + limiter.process(source, gain: 1)
        XCTAssertLessThan(biggestStep(output), 0.01)
    }

    // MARK: Запас от неровной сети

    /// Звук приходит раз в 100 мс, но сеть задерживает куски на 0–90 мс.
    private func gaps(prebuffer: Bool) -> Int {
        var jitter = JitterBuffer()
        var playedUntil = 0.0, gaps = 0, started = false
        var seed: UInt32 = 7
        for i in 0..<300 {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let time = Double(i) * 0.1 + Double(seed >> 16) / 65_535 * 0.09
            if started, playedUntil < time { gaps += 1 }
            let chunk = [Float](repeating: 0.1, count: 2400)
            var ready = chunk
            if prebuffer {
                if let until = jitter.heldUntil, until < time {
                    // В приложении это делает таймер.
                    playedUntil = until + Double(jitter.release().count) / 24_000
                    started = true
                }
                ready = jitter.push(chunk, playsUntil: playedUntil, endsLoud: started, lead: 0, at: time)
            }
            guard !ready.isEmpty else { continue }
            started = true
            playedUntil = max(playedUntil, time) + Double(ready.count) / 24_000
        }
        return gaps
    }

    func testJitterBufferRemovesGaps() {
        let before = gaps(prebuffer: false), after = gaps(prebuffer: true)
        print("GAPS without buffer \(before), with buffer \(after)")
        XCTAssertGreaterThan(before, 2, "без запаса ошибка должна воспроизводиться")
        XCTAssertLessThanOrEqual(after, 2)
    }

    // MARK: Журнал и голос

    func testLogKeepsEventsAndSound() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "log-test-\(UUID().uuidString)")
        let log = try SessionLog(folder: folder)
        log.event(.phone, "ПЕРЕВОД: привет")
        for i in 0..<20 {
            log.audio(.phone, .input, tone(1600, from: i * 1600))
            log.audio(.phone, .gemini, tone(2400, from: i * 2400))
            log.audio(.phone, .played, tone(2400, from: i * 2400))
        }
        log.close()
        log.event(.phone, "после закрытия не падает")
        log.audio(.phone, .input, tone(1600))
        log.close()
        let text = try String(contentsOf: folder.appending(path: "events.txt"), encoding: .utf8)
        XCTAssertTrue(text.contains("ПЕРЕВОД: привет"))
        let sounds = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "m4a" }
        XCTAssertEqual(sounds.count, 3)
        for url in sounds { XCTAssertGreaterThan(try AVAudioFile(forReading: url).length, 16_000) }
    }

    func testFixedVoiceOnlyForGemini4() throws {
        XCTAssertTrue(try GeminiProtocol.setup(model: "gemini-4-live-translate", targetLanguage: "ru", voice: "Kore").contains("Kore"))
        XCTAssertFalse(try GeminiProtocol.setup(model: "gemini-4-live-translate", targetLanguage: "ru").contains("speechConfig"))
        XCTAssertFalse(try GeminiProtocol.setup(model: "gemini-3.5-live-translate-preview", targetLanguage: "ru", voice: "Kore").contains("Kore"))
    }

    func testLanguageIsParsed() {
        let message = #"{"serverContent":{"inputTranscription":{"text":"こんにちは","languageCode":"ja"}}}"#
        XCTAssertEqual(GeminiProtocol.parse(Data(message.utf8)), [.language("ja"), .original("こんにちは")])
    }
}

/// Кто говорит: женщина или мужчина.
final class SpeakerTests: XCTestCase {
    /// Тот же сигнал, что в bench/train_voice.py.
    private func probe(pitch: Double, formant: Double, seconds: Double = 1) -> [Float] {
        (0..<Int(seconds * 16_000)).map { i in
            let t = Double(i) / 16_000
            return Float((1..<Int(7000 / pitch)).reduce(0.0) { sum, k in
                let f = pitch * Double(k)
                return sum + sin(2 * .pi * f * t) / (1 + pow((f - formant) / 400, 2))
            } * 0.1)
        }
    }

    func testMeterMatchesTraining() {
        for check in SpeakerWeights.checks {
            var meter = SpeakerMeter()
            let answers = meter.process(probe(pitch: check.pitch, formant: check.formant))
            XCTAssertEqual(answers.count, check.frames)
            XCTAssertEqual(answers.reduce(0, +) / Float(max(1, answers.count)), check.answer, accuracy: 0.1)
        }
    }

    func testFourierTransform() {
        let wave = (0..<512).map { sin(2 * .pi * Float($0) * 20 / 512) }
        let power = FourierTransform(size: 512).power(wave)
        XCTAssertEqual(power.indices.max { power[$0] < power[$1] }, 20)
        XCTAssertEqual(power[20], 256 * 256, accuracy: 300)
        XCTAssertLessThan(power[30], 1)
    }

    /// Голоса из проверочных сигналов: первый мужской, второй женский.
    private func chunks(_ speaker: Speaker?, _ count: Int) -> [Data] {
        guard let speaker else { return (0..<count).map { _ in SpeechGate.hush(bytes: 3200) } }
        let check = SpeakerWeights.checks[speaker == .man ? 0 : 1]
        let sound = probe(pitch: check.pitch, formant: check.formant, seconds: Double(count) / 10)
        return (0..<count).map { PCM.encodeInt16(Array(sound[$0 * 1600..<($0 + 1) * 1600])) }
    }

    func testRouterSplitsSpeakersAndLosesNothing() {
        var router = SpeakerRouter()
        let script: [(Speaker?, Int)] = [(nil, 3), (.woman, 15), (nil, 2), (.man, 20), (nil, 3), (.woman, 10), (nil, 6), (.woman, 8)]
        var sent: [Speaker: Int] = [:], order: [Speaker] = [], total = 0
        func take(_ parts: [(speaker: Speaker, chunks: [Data])]) {
            for part in parts {
                sent[part.speaker, default: 0] += part.chunks.count
                if order.last != part.speaker { order.append(part.speaker) }
            }
        }
        for (speaker, count) in script {
            for chunk in chunks(speaker, count) { take(router.route([chunk])); total += 1 }
        }
        take(router.finish())
        XCTAssertEqual(order, [.woman, .man, .woman])
        XCTAssertEqual(sent.values.reduce(0, +), total, "ни один кусочек не потерян")
        XCTAssertEqual(sent[.man]!, 22, accuracy: 3)
    }

    func testRouterBarelyDelaysTheSameSpeaker() {
        var router = SpeakerRouter()
        _ = chunks(.man, 15).map { router.route([$0]) }
        _ = chunks(nil, 2).map { router.route([$0]) }
        let released = chunks(.man, 3).firstIndex { !router.route([$0]).isEmpty }
        XCTAssertLessThanOrEqual(try XCTUnwrap(released), 1, "не дольше 200 мс")
    }

    func testTwoVoicesSpeakInTurn() throws {
        let woman = try MockGemini(lag: 15, voice: PCM.encodeInt16([Float](repeating: 0.2, count: 2400)), pause: Data(count: 4800), countsAnyLoudSpeech: true)
        let man = try MockGemini(lag: 15, voice: PCM.encodeInt16([Float](repeating: -0.2, count: 2400)), pause: Data(count: 4800), countsAnyLoudSpeech: true)
        let clients = [woman, man].map { GeminiClient(apiKey: "test", model: "m", targetLanguage: "ru", endpoint: $0.url) }
        let line = try TranslationLine(source: .phone, clients: clients, queue: DispatchQueue(label: "test.two"), detector: LoudDetector())
        let engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.offline, format: TranslationLine.voiceFormat, maximumFrameCount: 480)
        line.attach(to: engine)
        try engine.start()
        line.resume()
        line.connect()
        defer { line.stop(); engine.stop(); woman.stop(); man.stop() }

        let input = chunks(.woman, 20) + chunks(nil, 3) + chunks(.man, 20) + chunks(nil, 90)
        let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 480)!
        var signs: [Float] = [], rendered = 0.0
        let start = ProcessInfo.processInfo.systemUptime
        for (index, chunk) in input.enumerated() {
            let sound = PCM.decodeInt16(chunk)
            let microphone = AVAudioPCMBuffer(pcmFormat: TranslationLine.format, frameCapacity: 1600)!
            microphone.frameLength = 1600
            for i in 0..<1600 { microphone.floatChannelData![0][i] = sound[i] }
            line.receive(microphone)
            while ProcessInfo.processInfo.systemUptime - start < Double(index + 1) * 0.1 {
                Thread.sleep(forTimeInterval: 0.01)
                while rendered < ProcessInfo.processInfo.systemUptime - start {
                    guard try engine.renderOffline(480, to: buffer) == .success else { break }
                    rendered += 0.02
                    let middle = buffer.floatChannelData![0][240]
                    if abs(middle) > 0.05 { signs.append(middle > 0 ? 1 : -1) }
                }
            }
        }
        XCTAssertGreaterThan(woman.received, 15)
        XCTAssertGreaterThan(man.received, 15)
        let changes = zip(signs, signs.dropFirst()).filter { $0 != $1 }.count
        XCTAssertEqual(changes, 1, "сначала договаривает она, потом начинает он")
        XCTAssertGreaterThan(signs.count, 150, "обе реплики прозвучали почти целиком")
    }

    func testTurnsKeepOrder() {
        var turns = TurnQueue()
        turns.began(0, at: 0)
        turns.began(1, at: 3)
        XCTAssertEqual(turns.floor, 0)
        turns.spoke()
        XCTAssertFalse(turns.advance(at: 3.5, silence: 0.4, isSentenceOver: true), "ещё может прийти следующее предложение")
        XCTAssertFalse(turns.advance(at: 5, silence: 1.3, isSentenceOver: false), "пауза посреди фразы")
        XCTAssertTrue(turns.advance(at: 5, silence: 0.4, isSentenceOver: true))
        XCTAssertEqual(turns.floor, 1)
        XCTAssertFalse(turns.advance(at: 60, silence: 60, isSentenceOver: true), "никто не ждёт")
        turns.began(0, at: 61)
        XCTAssertFalse(turns.advance(at: 62, silence: 60, isSentenceOver: true), "его перевод ещё не пришёл")
        XCTAssertTrue(turns.advance(at: 65, silence: 60, isSentenceOver: true), "и уже не придёт")
    }

    /// Второй сеанс не дали: перевод продолжается одним.
    func testWorksWhenSecondSessionIsRefused() throws {
        let woman = try MockGemini(lag: 5, countsAnyLoudSpeech: true)
        let refused = GeminiClient(apiKey: "test", model: "m", targetLanguage: "ru", endpoint: URL(string: "ws://127.0.0.1:9")!)
        let good = GeminiClient(apiKey: "test", model: "m", targetLanguage: "ru", endpoint: woman.url)
        let line = try TranslationLine(source: .phone, clients: [good, refused], queue: DispatchQueue(label: "test.refused"), detector: LoudDetector())
        line.onFatal = { XCTFail("перевод не должен останавливаться: \($0)") }
        line.connect()
        defer { line.stop(); woman.stop() }
        for chunk in chunks(.man, 80) {
            let sound = PCM.decodeInt16(chunk)
            let microphone = AVAudioPCMBuffer(pcmFormat: TranslationLine.format, frameCapacity: 1600)!
            microphone.frameLength = 1600
            for i in 0..<1600 { microphone.floatChannelData![0][i] = sound[i] }
            line.receive(microphone)
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertGreaterThan(woman.received, 10)
    }

    private final class LoudDetector: SpeechDetecting {
        var onConfidence: ((Double) -> Void)?
        func analyze(_ buffer: AVAudioPCMBuffer) {
            let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            onConfidence?(PCM.levelDb(samples) > -40 ? 0.9 : 0)
        }
    }
}
