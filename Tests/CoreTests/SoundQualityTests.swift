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

    func testTrackerNoticesWhoSpeaks() {
        var tracker = SpeakerTracker()
        let script: [(Speaker?, Int)] = [(nil, 3), (.woman, 15), (nil, 2), (.man, 20), (nil, 3), (.man, 10), (nil, 6), (.woman, 8)]
        var turns: [SpeakerTracker.Turn] = [], index = 0
        for (speaker, count) in script {
            for chunk in chunks(speaker, count) {
                if let turn = tracker.process(PCM.decodeInt16(chunk), at: Double(index) * 0.1) { turns.append(turn) }
                index += 1
            }
        }
        XCTAssertEqual(turns.map(\.speaker), [.woman, .man, .woman])
        XCTAssertEqual(turns[1].start, 2, accuracy: 0.15)
        XCTAssertEqual(turns[2].start, 5.9, accuracy: 0.15)
    }

    private static let phrases = ["дом стоит", "кот спит", "лес шумит", "мяч летит", "снег идёт"]

    /// Оба переводчика говорят одно и то же: женский знаком «плюс», мужской «минус».
    /// Фразы длиной `length` секунд, между ними пауза 0,2 с. Текст приходит раньше звука.
    private func feed(_ duet: inout Duet, sentences: [Double], turns: [SpeakerTracker.Turn], manDelay: Double = 0,
                      original: [Double], stall: Range<Double>? = nil, each: (Double, inout Duet) -> Duet.Output = { _, _ in Duet.Output() }) -> Duet.Output {
        var output = Duet.Output(), turns = turns, original = original
        func add(_ more: Duet.Output) { output.samples += more.samples; output.text += more.text }
        func sound(_ time: Double, _ sign: Float) -> Float {
            sentences.contains { time >= $0 && time < $0 + 1.3 } ? sign * 0.2 : 0
        }
        for step in 0..<Int((sentences.last! + 4) / 0.25) {
            let time = Double(step) * 0.25
            while let turn = turns.first, turn.start + 0.4 <= time + 1.2 { add(duet.turn(turn)); turns.removeFirst() }
            while let end = original.first, end <= time { duet.original("x.", .woman); duet.original("x.", .man); original.removeFirst() }
            for speaker in Speaker.allCases {
                let delay = speaker == .man ? manDelay : 0
                for (i, start) in sentences.enumerated() where start + delay - 0.5 >= time && start + delay - 0.5 < time + 0.25 {
                    add(duet.translation(" \(Self.phrases[i])\(speaker.label).", speaker))
                }
                // Приходит с опозданием до 0,1 с, как по сети.
                var late = Double((step * 7 + speaker.rawValue * 3) % 5) * 0.025
                if let stall, stall.contains(time) { late += stall.upperBound - time }
                add(duet.audio((0..<6000).map { sound(time + Double($0) / 24_000 - delay, speaker == .woman ? 1 : -1) }, speaker, at: time + 0.25 + 0.97 + late))
            }
            add(each(time, &duet))
        }
        return output
    }

    func testDuetSwitchesBetweenSentences() {
        for manDelay in [0, 0.4, -0.4] {
            var duet = Duet()
            _ = duet.started(.woman, at: 0.97)
            _ = duet.started(.man, at: 0.97)
            // Она говорит две фразы, он две, она одну. Перевод отстаёт на полторы секунды.
            let output = feed(&duet, sentences: [2, 3.5, 5, 6.5, 8],
                              turns: [.init(speaker: .woman, start: 0.5), .init(speaker: .man, start: 3.5), .init(speaker: .woman, start: 6.5)],
                              manDelay: manDelay, original: [2, 3.4, 5, 6.4, 8])
            XCTAssertEqual(output.text, " дом стоитж. кот спитж.\nлес шумитм. мяч летитм.\nснег идётж.")
            let signs = output.samples.filter { abs($0) > 0.1 }.map { $0 > 0 }
            XCTAssertEqual(zip(signs, signs.dropFirst()).filter { $0 != $1 }.count, 2, "голос сменился ровно дважды")
            XCTAssertEqual(Double(signs.count) / 24_000, 6.5, accuracy: 0.1, "ничего не потеряно и не повторено")
        }
    }

    /// Сервер замер на две секунды и дослал всё разом: переключения остаются на местах.
    func testDuetSurvivesServerStall() {
        var duet = Duet()
        _ = duet.started(.woman, at: 0.97)
        _ = duet.started(.man, at: 0.97)
        let output = feed(&duet, sentences: [2, 3.5, 5, 6.5, 8],
                          turns: [.init(speaker: .woman, start: 0.5), .init(speaker: .man, start: 3.5), .init(speaker: .woman, start: 6.5)],
                          original: [2, 3.4, 5, 6.4, 8], stall: 4..<7)
        XCTAssertEqual(output.text, " дом стоитж. кот спитж.\nлес шумитм. мяч летитм.\nснег идётж.")
        let signs = output.samples.filter { abs($0) > 0.1 }.map { $0 > 0 }
        XCTAssertEqual(zip(signs, signs.dropFirst()).filter { $0 != $1 }.count, 2)
    }

    /// Gemini склеил две фразы в одну: счёт не сходится, но переключения остаются на местах.
    func testDuetIgnoresMergedSentences() {
        var duet = Duet()
        _ = duet.started(.woman, at: 0.97)
        _ = duet.started(.man, at: 0.97)
        let output = feed(&duet, sentences: [2, 3.5, 5, 6.5, 8],
                          turns: [.init(speaker: .woman, start: 0.5), .init(speaker: .man, start: 3), .init(speaker: .woman, start: 6)],
                          original: [1.2, 1.6, 2, 2.6, 4, 4.6, 5.2, 5.6, 8])
        XCTAssertEqual(output.text, " дом стоитж. кот спитж.\nлес шумитм. мяч летитм.\nснег идётж.")
    }

    func testDuetSurvivesLostAndRestartedSessions() {
        // Мужской сеанс не дали: всё говорит женский.
        var alone = Duet()
        _ = alone.started(.woman, at: 0.97)
        _ = alone.lost(.man)
        let output = feed(&alone, sentences: [2, 3.5, 5], turns: [.init(speaker: .man, start: 0.5), .init(speaker: .woman, start: 3.5)], original: [2, 3.4, 5])
        XCTAssertEqual(Double(output.samples.filter { $0 > 0.1 }.count) / 24_000, 3.9, accuracy: 0.1)

        // Звучащий сеанс пропал посреди речи: продолжает второй.
        var duet = Duet()
        _ = duet.started(.woman, at: 0.97)
        _ = duet.started(.man, at: 0.97)
        let rest = feed(&duet, sentences: [2, 3.5, 5, 6.5], turns: [.init(speaker: .woman, start: 0.5)], original: [2, 3.4, 5]) { time, duet in
            time == 4 ? duet.lost(.woman) : Duet.Output()
        }
        XCTAssertGreaterThan(rest.samples.filter { $0 < -0.1 }.count, 24_000 * 2)
        // И вернулся.
        XCTAssertEqual(duet.started(.woman, at: 20), Duet.Output())
    }

    func testLanguageGuard() {
        var guardian = LanguageGuard(target: "ru")
        XCTAssertFalse(guardian.isWrong(after: "Я купил iPhone и MacBook Pro в магазине Apple Store вчера вечером"))
        XCTAssertFalse(guardian.isWrong(after: "Springboks"))
        XCTAssertTrue(guardian.isWrong(after: " So the scope is an advantage from the start of the second set"))
        XCTAssertFalse(guardian.isWrong(after: " again"), "после перезапуска считаем заново")
        var english = LanguageGuard(target: "en")
        XCTAssertFalse(english.isWrong(after: "So the scope is an advantage from the start of the second set"))
    }

    func testRestartRepeatsLastSeconds() throws {
        let server = try MockGemini(countsAnyLoudSpeech: true)
        let client = GeminiClient(apiKey: "test", model: "m", targetLanguage: "ru", endpoint: server.url)
        defer { client.stop(); server.stop() }
        for _ in 0..<50 { client.send([MockGemini.speech]) }
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(server.received, 50)
        client.restart()
        client.send([MockGemini.speech])
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(server.received, 81, "три секунды повторены")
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
