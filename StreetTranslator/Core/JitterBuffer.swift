import Foundation

/// Небольшой запас звука перед началом фразы. Сеть приносит звук неровно,
/// и без запаса слово рвётся посередине: это слышно как треск.
struct JitterBuffer {
    static let minTarget: TimeInterval = 0.3
    static let maxTarget: TimeInterval = 0.5

    /// На сколько задерживаем фразу. Растёт, если сеть подводит, и потихоньку возвращается.
    private(set) var target = minTarget
    private(set) var underruns = 0
    /// Когда начать играть накопленное. nil — ничего не держим.
    private(set) var heldUntil: TimeInterval?
    private var held: [Float] = []

    /// Возвращает звук, который пора играть. `playsUntil` — когда опустеет очередь.
    /// `lead` — сколько тишины срезали перед первым словом: следующий кусок придёт позже ровно на столько.
    mutating func push(_ samples: [Float], playsUntil: TimeInterval, endsLoud: Bool, lead: TimeInterval, at time: TimeInterval) -> [Float] {
        if heldUntil == nil {
            if playsUntil > time { return samples }
            // Очередь опустела посреди слова, а продолжение пришло почти сразу: это обрыв.
            if endsLoud, time - playsUntil < 0.5 {
                underruns += 1
                target = min(Self.maxTarget, target + 0.08)
                // Слово уже разорвано: продолжаем сразу, большой запас наберём в ближайшей паузе.
                heldUntil = time + 0.05
            } else {
                target = max(Self.minTarget, target - 0.01)
                heldUntil = time + target + lead
            }
        }
        held += samples
        return time >= heldUntil! ? release() : []
    }

    mutating func release() -> [Float] {
        defer { held.removeAll(); heldUntil = nil }
        return held
    }
}
