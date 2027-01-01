import XCTest
@testable import Core

final class CoreTests: XCTestCase {
    private func chunk(_ n: Int) -> Data { Data([UInt8(n), 0]) }

    private func feed(_ gate: inout SpeechGate, _ data: Data, speech: Bool, db: Float = -30, translating: Bool = false) -> [Data] {
        gate.process(data, confidence: speech ? 0.9 : 0, levelDb: db, isTranslating: translating)
    }

    func testSilenceSendsNothing() {
        var gate = SpeechGate()
        for i in 0..<100 { XCTAssertTrue(feed(&gate, chunk(i), speech: false).isEmpty) }
    }

    func testPrerollKeepsFirstWord() {
        var gate = SpeechGate()
        for i in 0..<20 { _ = feed(&gate, chunk(i), speech: false) }
        XCTAssertEqual(feed(&gate, chunk(20), speech: true), (9...20).map(chunk))
        XCTAssertEqual(feed(&gate, chunk(21), speech: true), [chunk(21)])
    }

    func testShortPauseDoesNotClose() {
        var gate = SpeechGate()
        _ = feed(&gate, chunk(0), speech: true)
        for _ in 0..<10 { _ = feed(&gate, chunk(1), speech: false) }
        XCTAssertTrue(gate.isOpen)
    }

    func testTailLastsWhileTranslationIsPlaying() {
        var gate = SpeechGate()
        _ = feed(&gate, chunk(0), speech: true)
        for _ in 0..<80 { XCTAssertEqual(feed(&gate, chunk(1), speech: false, translating: true).count, 1) }
        XCTAssertFalse(gate.isOpen)
        XCTAssertTrue(feed(&gate, chunk(1), speech: false).isEmpty, "перевод договорил, дальше тишина бесплатна")
        XCTAssertEqual(gate.state, .closed)
    }

    func testTailNeverRunsForever() {
        var gate = SpeechGate()
        _ = feed(&gate, chunk(0), speech: true)
        var sent = 0
        for _ in 0..<1000 { sent += feed(&gate, chunk(1), speech: false, translating: true).count }
        XCTAssertEqual(sent, gate.hangoverChunks + gate.maxTailChunks)
    }

    func testSpeechDuringTailReopensWithPreroll() {
        var gate = SpeechGate()
        _ = feed(&gate, chunk(0), speech: true)
        for _ in 0..<30 { _ = feed(&gate, chunk(1), speech: false) }
        XCTAssertFalse(gate.isOpen)
        XCTAssertEqual(feed(&gate, chunk(7), speech: true).last, chunk(7))
        XCTAssertTrue(gate.isOpen)
    }

    func testHushIsQuietButNotZero() {
        let hush = PCM.decodeInt16(SpeechGate.hush(bytes: 3200))
        XCTAssertEqual(hush.count, 1600)
        XCTAssertLessThan(PCM.levelDb(hush), -70)
        XCTAssertGreaterThan(PCM.levelDb(hush), PCM.silenceDb)
    }

    func testQuietSpeechIsBackground() {
        var gate = SpeechGate()
        gate.minLevelDb = -45
        XCTAssertTrue(feed(&gate, chunk(0), speech: true, db: -50).isEmpty)
        XCTAssertFalse(feed(&gate, chunk(1), speech: true, db: -40).isEmpty)
    }

    func testLoudnessFollowsSpeaker() {
        let tracker = LoudnessTracker()
        XCTAssertEqual(tracker.gain(forDb: -10), 1, accuracy: 0.001)
        XCTAssertEqual(tracker.gain(forDb: -90), tracker.minGain, accuracy: 0.001)
        XCTAssertLessThan(tracker.gain(forDb: -50), tracker.gain(forDb: -35))
    }

    func testLoudnessUsesPastNotPresent() {
        var tracker = LoudnessTracker()
        for i in 0..<20 { tracker.add(levelDb: -55, at: Double(i) * 0.1) }
        tracker.add(levelDb: -20, at: 5) // уже заговорил кто-то громкий
        XCTAssertEqual(tracker.gain(at: 5), tracker.gain(forDb: -55), accuracy: 0.01)
    }

    func testCostPerMinuteMatchesPriceList() {
        var meter = CostMeter()
        meter.sent(60)
        meter.received(60)
        XCTAssertEqual(meter.dollars, 0.0368, accuracy: 0.0001)
    }

    func testPacerSpeedsUpOnlyWithBacklog() {
        XCTAssertEqual(PlaybackPacer.rate(backlog: 0.2), 1)
        XCTAssertGreaterThan(PlaybackPacer.rate(backlog: 0.8), 1)
        XCTAssertEqual(PlaybackPacer.rate(backlog: 30), PlaybackPacer.maxRate)
    }

    func testPauseTrimmer() {
        var trimmer = PauseTrimmer()
        let voice = [Float](repeating: 0.3, count: 2400), silence = [Float](repeating: 0, count: 24_000)
        XCTAssertTrue(trimmer.process(silence, isIdle: true).isEmpty, "тишина до первого слова не нужна")
        // Слово приходит вместе с парой тихих миллисекунд перед ним, чтобы не срезать согласную.
        XCTAssertEqual(trimmer.process(voice, isIdle: true).count, 2400 + trimmer.leadInFrames * PauseTrimmer.frame)
        let pause = trimmer.process(silence, isIdle: false)
        XCTAssertEqual(pause.count, trimmer.maxPauseFrames * PauseTrimmer.frame, "секунда тишины сжимается до естественной паузы")
        XCTAssertTrue(trimmer.process(silence, isIdle: false).isEmpty)
    }

    func testPauseTrimmerNeverLosesVoice() {
        var trimmer = PauseTrimmer()
        var source: [Float] = [], heard: [Float] = []
        for i in 0..<200 {
            let chunk = [Float](repeating: i % 7 < 3 ? 0.2 : 0, count: 100 + i * 13 % 900)
            source += chunk
            heard += trimmer.process(chunk, isIdle: i % 5 == 0)
        }
        XCTAssertEqual(heard.filter { $0 > 0 }.count, source.filter { $0 > 0 }.count)
    }

    func testPhraseCutter() {
        var cutter = PhraseCutter()
        XCTAssertEqual(cutter.add("Здравствуйте, "), [])
        XCTAssertEqual(cutter.add("сколько стоит этот хлеб?"), ["Здравствуйте, сколько стоит этот хлеб?"])
        XCTAssertEqual(cutter.add(" Три с половиной лари, но"), ["Три с половиной лари,"])
        XCTAssertEqual(cutter.add(" цена 3.5 и 12,50"), [], "числа не режем")
        XCTAssertEqual(cutter.flush(), "но цена 3.5 и 12,50")
        XCTAssertNil(cutter.flush())
        XCTAssertEqual(cutter.add("..."), [], "одни знаки не произносим")
    }

    func testPhraseCutterDoesNotWaitForPunctuation() {
        var cutter = PhraseCutter()
        var spoken: [String] = []
        let words = (1...20).map { "слово\($0)" }
        for word in words { spoken += cutter.add(word + " ") }
        XCTAssertEqual(spoken.count, 2)
        if let rest = cutter.flush() { spoken.append(rest) }
        XCTAssertEqual(spoken.joined(separator: " "), words.joined(separator: " "), "ни одно слово не потерялось")
    }

    func testSourcePlan() {
        XCTAssertEqual(SourcePlan.sources(headphones: false, microphone: true, phone: true), [.phone], "видео переводим и без наушников")
        XCTAssertEqual(SourcePlan.sources(headphones: true, microphone: true, phone: true), [.around, .phone])
        XCTAssertEqual(SourcePlan.sources(headphones: true, microphone: true, phone: false), [.around])
        XCTAssertEqual(SourcePlan.sources(headphones: true, microphone: false, phone: true), [.phone])
        XCTAssertEqual(SourcePlan.sources(headphones: false, microphone: true, phone: false), [])
    }

    func testDeliveryMeter() {
        var meter = DeliveryMeter()
        meter.textArrived(at: 10)
        meter.textArrived(at: 10.5)
        meter.voiceArrived(at: 12, queued: 0)
        meter.voiceArrived(at: 12.1, queued: 0.2)
        XCTAssertEqual(meter.server ?? 0, 2, accuracy: 0.001)
        XCTAssertEqual(meter.playback ?? 0, 0.1, accuracy: 0.001)
    }

    func testAmplifyStaysInRange() {
        let loud = PCM.amplify([0.1, 0.9, -1, 1], by: 2)
        XCTAssertEqual(loud[0], 0.2, accuracy: 0.001)
        XCTAssertTrue(loud.allSatisfy { abs($0) <= 1 })
    }

    func testLatency() {
        var meter = LatencyMeter()
        meter.speechStarted(at: 10)
        meter.audioArrived(at: 12)
        meter.audioArrived(at: 12.5)
        XCTAssertEqual(meter.last, 2)
        meter.speechStarted(at: 13) // прошлый перевод ещё звучит
        meter.audioArrived(at: 13.1)
        XCTAssertEqual(meter.last, 2)
        meter.speechStarted(at: 20)
        meter.audioArrived(at: 24)
        XCTAssertEqual(meter.average ?? 0, 3, accuracy: 0.001)
    }

    func testCostOfTwoChannels() {
        var a = CostMeter(), b = CostMeter()
        a.listened(10); a.sent(4)
        b.listened(8); b.sent(3); b.received(2)
        a.add(b)
        XCTAssertEqual(a.listenedSeconds, 10)
        XCTAssertEqual(a.sentSeconds, 7)
        XCTAssertEqual(a.receivedSeconds, 2)
    }

    func testPCMRoundTrip() {
        let source: [Float] = [0, 0.5, -0.5, 1, -1]
        for (a, b) in zip(source, PCM.decodeInt16(PCM.encodeInt16(source))) { XCTAssertEqual(a, b, accuracy: 0.001) }
        XCTAssertEqual(PCM.levelDb([1, -1, 1, -1]), 0, accuracy: 0.001)
        XCTAssertEqual(PCM.levelDb([0, 0]), PCM.silenceDb)
    }

    func testProtocol() throws {
        let setup = try JSONSerialization.jsonObject(with: Data(GeminiProtocol.setup(model: "m", targetLanguage: "ru").utf8)) as? [String: Any]
        let body = setup?["setup"] as? [String: Any]
        XCTAssertEqual(body?["model"] as? String, "models/m")
        let translation = (body?["generationConfig"] as? [String: Any])?["translationConfig"] as? [String: Any]
        XCTAssertEqual(translation?["targetLanguageCode"] as? String, "ru")

        XCTAssertEqual(GeminiProtocol.parse(Data(#"{"setupComplete":{}}"#.utf8)), [.ready])
        let message = #"{"serverContent":{"inputTranscription":{"text":"გამარჯობა"},"outputTranscription":{"text":"Привет"},"modelTurn":{"parts":[{"inlineData":{"data":"AAE="}}]}}}"#
        XCTAssertEqual(GeminiProtocol.parse(Data(message.utf8)), [.original("გამარჯობა"), .translation("Привет"), .audio(Data([0, 1]))])
        XCTAssertEqual(GeminiProtocol.parse(Data("мусор".utf8)), [])
    }
}
