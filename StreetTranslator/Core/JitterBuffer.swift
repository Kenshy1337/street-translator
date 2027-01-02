import Foundation

/// Небольшой запас звука перед началом фразы. Сеть приносит звук неровно,
/// и без запаса слово рвётся посередине: это слышно как треск.
struct JitterBuffer {
    static let minTarget: TimeInterval = 0.15
    static let maxTarget: TimeInterval = 0.45
    /// Накопили столько сверх запаса — ждать больше незачем.
    private static let plenty: TimeInterval = 0.3

    /// На сколько задерживаем начало. Растёт, если сеть подводит, и потихоньку возвращается.
    private(set) var target = minTarget
    private(set) var underruns = 0
    /// Когда начали копить. nil — ничего не держим.
    private(set) var heldSince: TimeInterval?
    private var held: [Float] = []
    private var ranDryAt: TimeInterval?

    /// Возвращает звук, который пора играть. `isPlaying` — в очереди ещё что-то есть.
    mutating func push(_ samples: [Float], isPlaying: Bool, at time: TimeInterval) -> [Float] {
        if isPlaying, heldSince == nil {
            ranDryAt = nil
            return samples
        }
        if let dry = ranDryAt {
            // Очередь опустела посреди слова, а продолжение пришло почти сразу: это обрыв.
            if time - dry < 0.35 {
                underruns += 1
                target = min(Self.maxTarget, target + 0.08)
            }
            ranDryAt = nil
        }
        let since = heldSince ?? time
        heldSince = since
        held += samples
        let isReady = time - since >= target || Double(held.count) / GeminiProtocol.outputRate >= target + Self.plenty
        return isReady ? release() : []
    }

    mutating func release() -> [Float] {
        defer { held.removeAll(); heldSince = nil }
        return held
    }

    /// Очередь опустела. `midWord` — на громком месте, а не в паузе.
    mutating func ranDry(at time: TimeInterval, midWord: Bool) {
        ranDryAt = midWord ? time : nil
        target = max(Self.minTarget, target - 0.01)
    }
}
