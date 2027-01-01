import XCTest
@testable import Core

final class CoreTests: XCTestCase {
    private func chunk(_ n: Int) -> Data { Data([UInt8(n)]) }

    func testSilenceSendsNothing() {
        var gate = SpeechGate()
        for i in 0..<100 { XCTAssertTrue(gate.process(chunk(i), confidence: 0.1, levelDb: -30).isEmpty) }
    }

    func testPrerollKeepsFirstWord() {
        var gate = SpeechGate()
        for i in 0..<20 { _ = gate.process(chunk(i), confidence: 0, levelDb: -30) }
        let sent = gate.process(chunk(20), confidence: 0.9, levelDb: -30)
        XCTAssertEqual(sent, (9...20).map(chunk))
        XCTAssertEqual(gate.process(chunk(21), confidence: 0.9, levelDb: -30), [chunk(21)])
    }

    func testClosesAfterHangoverAndSurvivesShortPause() {
        var gate = SpeechGate()
        _ = gate.process(chunk(0), confidence: 0.9, levelDb: -30)
        for _ in 0..<10 { _ = gate.process(chunk(1), confidence: 0, levelDb: -30) }
        XCTAssertTrue(gate.isOpen)
        _ = gate.process(chunk(1), confidence: 0.9, levelDb: -30)
        var sent = 0
        for _ in 0..<50 { sent += gate.process(chunk(1), confidence: 0, levelDb: -30).count }
        XCTAssertFalse(gate.isOpen)
        XCTAssertEqual(sent, gate.hangoverChunks)
    }

    func testQuietSpeechIsBackground() {
        var gate = SpeechGate()
        gate.minLevelDb = -45
        XCTAssertTrue(gate.process(chunk(0), confidence: 0.9, levelDb: -50).isEmpty)
        XCTAssertFalse(gate.process(chunk(1), confidence: 0.9, levelDb: -40).isEmpty)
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
        XCTAssertEqual(PlaybackPacer.rate(backlog: 0.3), 1)
        XCTAssertGreaterThan(PlaybackPacer.rate(backlog: 1.5), 1)
        XCTAssertEqual(PlaybackPacer.rate(backlog: 30), PlaybackPacer.maxRate)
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
