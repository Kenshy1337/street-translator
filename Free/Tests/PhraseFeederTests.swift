import XCTest
@testable import Logic

final class PhraseFeederTests: XCTestCase {
    func testWaitsForStableSentence() {
        var feeder = PhraseFeeder()
        XCTAssertEqual(feeder.update("Hello there.", isFinal: false, at: 0), [])
        XCTAssertEqual(feeder.update("Hello there. Today", isFinal: false, at: 0.3), [])
        XCTAssertEqual(feeder.update("Hello there. Today we", isFinal: false, at: 0.6), ["Hello there."])
    }

    func testFinalTextIsNotRepeated() {
        var feeder = PhraseFeeder()
        _ = feeder.update("One two three. Four five", isFinal: false, at: 0)
        XCTAssertEqual(feeder.take(at: 0.6), ["One two three."])
        XCTAssertEqual(feeder.update("One two three. Four five six.", isFinal: true, at: 0.8), ["Four five six."])
        XCTAssertEqual(feeder.take(at: 9), [])
    }

    func testRewordedFinalLosesNothing() {
        var feeder = PhraseFeeder()
        _ = feeder.update("We're gonna look at cells. They are", isFinal: false, at: 0)
        XCTAssertEqual(feeder.take(at: 0.6), ["We're gonna look at cells."])
        XCTAssertEqual(feeder.update("We're going to look at cells. They are small.", isFinal: true, at: 1), ["They are small."])
    }

    func testFinalCoversOnlyPartOfDraft() {
        var feeder = PhraseFeeder()
        _ = feeder.update("First one here. Second one here. And", isFinal: false, at: 0)
        XCTAssertEqual(feeder.take(at: 0.6), ["First one here.", "Second one here."])
        XCTAssertEqual(feeder.update("First one here.", isFinal: true, at: 0.7), [])
        XCTAssertEqual(feeder.update("Second one here. And the third.", isFinal: true, at: 1), ["And the third."])
    }

    func testSilenceReleasesRest() {
        var feeder = PhraseFeeder()
        _ = feeder.update("and that is", isFinal: false, at: 0)
        XCTAssertEqual(feeder.take(at: 1), [])
        XCTAssertEqual(feeder.take(at: 1.3), ["and that is"])
    }

    func testLongSentenceIsCutAtComma() {
        var feeder = PhraseFeeder()
        let text = "when the enzyme binds to the protein surface, it changes shape and then"
        _ = feeder.update(text, isFinal: false, at: 0)
        XCTAssertEqual(feeder.take(at: 0.6), ["when the enzyme binds to the protein surface,"])
    }

    func testAbbreviationsAndNumbers() {
        XCTAssertFalse(PhraseFeeder.endsSentence("Dr."))
        XCTAssertFalse(PhraseFeeder.endsSentence("U.S."))
        XCTAssertTrue(PhraseFeeder.endsSentence("3.5."))
        XCTAssertTrue(PhraseFeeder.endsSentence("cells.”"))
    }

    /// Час речи с черновиками: каждое слово ровно один раз и по порядку, память не растёт.
    func testLongLecture() {
        var feeder = PhraseFeeder(), output: [String] = [], expected: [String] = [], now = 0.0, number = 0
        for _ in 0..<900 {
            var draft: [String] = []
            for index in 0..<10 {
                draft.append("w\(number)" + (index == 9 ? "." : ""))
                number += 1
                now += 0.4
                output += feeder.update(draft.joined(separator: " "), isFinal: false, at: now)
            }
            expected += draft
            output += feeder.update(draft.joined(separator: " "), isFinal: true, at: now)
            XCTAssertLessThan(feeder.pending, 30)
        }
        output += feeder.take(at: now + 5)
        XCTAssertEqual(output.flatMap { $0.split(separator: " ").map(String.init) }, expected)
    }
}
