import Foundation

/// Небольшой запас звука перед началом фразы. Сеть приносит звук неровно,
/// и без запаса слово рвётся посередине: это слышно как треск.
struct JitterBuffer {
    static let minTarget: TimeInterval = 0.12
    static let maxTarget: TimeInterval = 0.45

    /// Сколько копить перед началом. Растёт, если сеть подводит, и потихоньку возвращается.
    private(set) var target = minTarget
    private(set) var underruns = 0
    private var held: [Float] = []
    private var ranDryAt: TimeInterval?

    /// Возвращает звук, который пора играть. `isPlaying` — в очереди ещё что-то есть.
    mutating func push(_ samples: [Float], isPlaying: Bool, at time: TimeInterval) -> [Float] {
        if isPlaying, held.isEmpty {
            ranDryAt = nil
            return samples
        }
        if let dry = ranDryAt {
            // Очередь опустела, а продолжение пришло почти сразу: это обрыв, а не пауза.
            if time - dry < 0.35 {
                underruns += 1
                target = min(Self.maxTarget, target + 0.08)
            }
            ranDryAt = nil
        }
        held += samples
        guard Double(held.count) / GeminiProtocol.outputRate >= target else { return [] }
        return release()
    }

    /// Продолжения нет: играем то, что накопили.
    mutating func release() -> [Float] {
        defer { held.removeAll() }
        return held
    }

    mutating func ranDry(at time: TimeInterval) {
        ranDryAt = time
        target = max(Self.minTarget, target - 0.01)
    }
}
