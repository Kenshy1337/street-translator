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
            if started, playedUntil < time { gaps += 1; if prebuffer { jitter.ranDry(at: playedUntil) } }
            let isPlaying = playedUntil > time
            let chunk = [Float](repeating: 0.1, count: 2400)
            let ready = prebuffer ? jitter.push(chunk, isPlaying: isPlaying, at: time) : chunk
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
