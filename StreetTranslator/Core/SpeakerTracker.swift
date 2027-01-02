import Foundation

enum Speaker: Int, CaseIterable {
    case woman, man

    var other: Speaker { self == .woman ? .man : .woman }
    var label: String { self == .woman ? "ж" : "м" }
    var voice: String { self == .woman ? "Kore" : "Charon" }

    /// Сеанс слышит всех, но каждого переводит в своём роде. Без этого Gemini переводит любое «я» в мужском.
    var instruction: String {
        let (forms, who) = self == .woman ? ("feminine", "a woman") : ("masculine", "a man")
        return "Whoever is speaking, translate everything they say about themselves with \(forms) grammatical forms, as if \(who) were speaking."
    }
}

/// Следит, кто говорит, и запоминает, когда человек сменился.
struct SpeakerTracker {
    struct Turn: Equatable {
        let speaker: Speaker
        /// Когда человек заговорил.
        let start: TimeInterval
    }

    private enum State { case pause, deciding(quiet: Int), running }

    private var current: Speaker?
    private var state = State.pause
    private var meter = SpeakerMeter()
    private var evidence: [Float] = []
    private var start: TimeInterval = 0
    /// С этого момента голос непонятен: если окажется, что это другой человек, заговорил он здесь.
    private var unsureSince: TimeInterval?

    /// Кусочек 100 мс, который начался в `position`. Возвращает новую реплику, если заговорил другой.
    mutating func process(_ samples: [Float], at position: TimeInterval) -> Turn? {
        let answers = meter.process(samples)
        let isVoiced = answers.count >= 2
        switch state {
        case .running:
            guard isVoiced else {
                state = .pause
                return nil
            }
            // Перебили без паузы: замечаем по долгому несовпадению.
            evidence = Array((evidence + answers).suffix(15))
            guard evidence.count == 15, abs(average) > 2, speaker != current else { return nil }
            return settle(at: position - 0.3)
        case .pause:
            guard isVoiced else { return nil }
            start = position
            evidence = answers
            state = .deciding(quiet: 0)
        case .deciding(let quiet):
            evidence += answers
            state = .deciding(quiet: isVoiced ? 0 : quiet + 1)
            // Короткое «да» и тишина: решаем по тому, что есть.
            if !isVoiced, quiet + 1 >= 3 {
                state = .pause
                return decide(evidence.count >= 4 && abs(average) > 0.5)
            }
        }
        guard isClear else { return nil }
        state = .running
        return decide(current == nil || abs(average) > 0.5)
    }

    private mutating func decide(_ isSure: Bool) -> Turn? {
        if isSure { return settle(at: start) }
        unsureSince = unsureSince ?? start
        return nil
    }

    private var average: Float { evidence.isEmpty ? 0 : evidence.reduce(0, +) / Float(evidence.count) }
    private var speaker: Speaker { average > 0 ? .woman : .man }

    /// Кадр = 20 мс, ответ сети от -4 до 4. Явный голос узнаём за шесть кадров, сомнительный слушаем дольше.
    private var isClear: Bool {
        let count = evidence.count, certainty = abs(average)
        return count >= 24 || (count >= 12 && certainty > 1)
            || (speaker == current ? count >= 4 && certainty > 1 : count >= 6 && certainty > 2)
    }

    private mutating func settle(at start: TimeInterval) -> Turn? {
        defer {
            evidence = []
            unsureSince = nil
        }
        guard speaker != current else { return nil }
        current = speaker
        let begin = unsureSince.map { start - $0 < 2 ? min($0, start) : start } ?? start
        return Turn(speaker: speaker, start: max(0, begin))
    }
}
