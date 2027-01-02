import Foundation

/// Порядок реплик. Два сеанса Gemini переводят одновременно, а звучать должны по очереди:
/// кто раньше сказал, того раньше и слышно.
struct TurnQueue {
    private struct Turn {
        let voice: Int
        var ended: TimeInterval?
        var spoke = false
    }

    private var turns: [Turn] = []

    /// Чья очередь звучать.
    var floor: Int? { turns.first?.voice }
    /// За этой репликой уже ждёт следующая.
    var isHurrying: Bool { turns.count > 1 }

    mutating func began(_ voice: Int, at time: TimeInterval) {
        if turns.last?.voice == voice {
            turns[turns.count - 1].ended = nil
            return
        }
        if let last = turns.indices.last, turns[last].ended == nil { turns[last].ended = time }
        turns.append(Turn(voice: voice))
    }

    mutating func ended(at time: TimeInterval) {
        if let last = turns.indices.last, turns[last].ended == nil { turns[last].ended = time }
    }

    /// Перевод первой реплики зазвучал.
    mutating func spoke() { if !turns.isEmpty { turns[0].spoke = true } }

    /// Возвращает true, если первая реплика договорена и очередь перешла к следующей.
    /// `silence` — сколько молчит её голос, `isSentenceOver` — текст закончился точкой.
    mutating func advance(at time: TimeInterval, silence: TimeInterval, isSentenceOver: Bool) -> Bool {
        guard turns.count > 1, let ended = turns[0].ended else { return false }
        let isDone = turns[0].spoke
            ? silence > 1.2 || (isSentenceOver && silence > 0.3 && time - ended > 1.2)
            : time - ended > 3.5 // переводить было нечего
        if isDone { turns.removeFirst() }
        return isDone
    }
}
