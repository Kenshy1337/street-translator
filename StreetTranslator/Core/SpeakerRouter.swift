import Foundation

enum Speaker: Int, CaseIterable {
    case woman, man

    var label: String { self == .woman ? "ж" : "м" }
    /// Ровный голос, если подражать говорящему не нужно.
    var presetVoice: String { self == .woman ? "Kore" : "Charon" }

    /// Без этой подсказки Gemini переводит любое «я» в мужском роде.
    var instruction: String {
        self == .woman
            ? "The speaker is a woman. She refers to herself with feminine grammatical forms."
            : "The speaker is a man. He refers to himself with masculine grammatical forms."
    }
}

/// Делит речь между двумя сеансами Gemini: женщины в один, мужчины в другой.
///
/// Люди сменяют друг друга после паузы, поэтому после каждой паузы звук чуть придерживаем,
/// пока не станет ясно, кто говорит. Потом отправляем накопленное разом, и перевод догоняет.
struct SpeakerRouter {
    private enum State { case pause, deciding(quiet: Int), running }

    /// Кадр = 20 мс, ответ сети от -4 до 4. Явный голос узнаём за шесть кадров, сомнительный слушаем дольше.
    private func isClear(_ mean: Float, _ count: Int) -> Bool {
        let stays = speaker(mean) == current, certainty = abs(mean)
        return count >= 24 || (count >= 12 && certainty > 0.5) || (stays ? count >= 4 && certainty > 1 : count >= 6 && certainty > 2)
    }

    private(set) var current: Speaker?
    private var state = State.pause
    private var meter = SpeakerMeter()
    private var held: [Data] = []
    private var evidence: [Float] = []
    /// Что уже отправили с начала этой фразы: если ошиблись, повторим правильному сеансу.
    private var sent: [Data] = []

    mutating func route(_ chunks: [Data]) -> [(speaker: Speaker, chunks: [Data])] {
        var output: [(speaker: Speaker, chunks: [Data])] = []
        for chunk in chunks { route(chunk, meter.process(PCM.decodeInt16(chunk)), into: &output) }
        return output
    }

    /// Речь кончилась: отдаём придержанное.
    mutating func finish() -> [(speaker: Speaker, chunks: [Data])] {
        var output: [(speaker: Speaker, chunks: [Data])] = []
        if case .deciding = state { settle(into: &output) } else { emit(held, into: &output) }
        held = []
        state = .pause
        return output
    }

    private mutating func route(_ chunk: Data, _ answers: [Float], into output: inout [(speaker: Speaker, chunks: [Data])]) {
        let isVoiced = answers.count >= 2
        switch state {
        case .running:
            guard isVoiced else {
                state = .pause
                held = [chunk]
                return
            }
            emit([chunk], into: &output)
            // Перебили без паузы: замечаем по долгому несовпадению.
            sent = Array((sent + [chunk]).suffix(15))
            evidence = Array((evidence + answers).suffix(15))
            let mean = average
            if evidence.count == 15, abs(mean) > 2, speaker(mean) != current {
                current = speaker(mean)
                evidence = []
                emit(sent, into: &output)
            }
        case .pause:
            held.append(chunk)
            if isVoiced {
                evidence = answers
                state = .deciding(quiet: 0)
                decide(into: &output)
            } else if held.count > 3 {
                emit([held.removeFirst()], into: &output)
            }
        case .deciding(let quiet):
            held.append(chunk)
            evidence += answers
            state = .deciding(quiet: isVoiced ? 0 : quiet + 1)
            // Короткое «да» и тишина: решаем по тому, что есть.
            if !isVoiced, quiet + 1 >= 3 {
                settle(into: &output)
                state = .pause
            } else {
                decide(into: &output)
            }
        }
    }

    private var average: Float { evidence.isEmpty ? 0 : evidence.reduce(0, +) / Float(evidence.count) }
    private func speaker(_ value: Float) -> Speaker { value > 0 ? .woman : .man }

    private mutating func decide(into output: inout [(speaker: Speaker, chunks: [Data])]) {
        guard isClear(average, evidence.count) else { return }
        settle(into: &output)
        state = .running
    }

    private mutating func settle(into output: inout [(speaker: Speaker, chunks: [Data])]) {
        let mean = average
        // Сомневаемся — голос не меняем.
        if current == nil || (abs(mean) > 0.5 && evidence.count >= 4) { current = speaker(mean) }
        emit(held, into: &output)
        sent = held
        held = []
        evidence = []
    }

    private func emit(_ chunks: [Data], into output: inout [(speaker: Speaker, chunks: [Data])]) {
        guard let current, !chunks.isEmpty else { return }
        if output.last?.speaker == current { output[output.count - 1].chunks += chunks } else { output.append((current, chunks)) }
    }
}
