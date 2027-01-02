import Foundation

/// Меняет громкость плавно и заранее прижимает громкие места, чтобы голос не хрипел.
/// Последние 5 мс придерживает: так он видит громкий звук до того, как тот прозвучит.
struct Limiter {
    static let ceiling: Float = 0.95
    private static let block = 120 // 5 мс
    private var carry: [Float] = []
    private var level: Float?   // громкость на границе с уже отданным звуком
    private var previous: Float? // громкость последнего отданного куска

    mutating func process(_ samples: [Float], gain: Float) -> [Float] {
        guard !samples.isEmpty else { return [] }
        return apply(carry + samples, gain: gain, isLast: false)
    }

    /// Фраза кончилась: отдаём придержанное.
    mutating func flush(gain: Float) -> [Float] {
        defer { carry = [] }
        return carry.isEmpty ? [] : apply(carry, gain: gain, isLast: true)
    }

    private mutating func apply(_ input: [Float], gain: Float, isLast: Bool) -> [Float] {
        let starts = Array(stride(from: 0, to: input.count, by: Self.block))
        var allowed: [Float] = starts.map { start in
            let peak = input[start..<min(start + Self.block, input.count)].reduce(Float(0)) { max($0, abs($1)) }
            return min(gain, Self.ceiling / max(peak, 1e-6))
        }
        // Тише — сразу, громче — постепенно, примерно за 100 мс.
        var last = previous ?? allowed[0]
        for i in allowed.indices {
            allowed[i] = min(allowed[i], last + max(gain, 0.1) * 0.05)
            last = allowed[i]
        }
        let ready = isLast ? starts.count : starts.count - 1
        var output: [Float] = []
        output.reserveCapacity(input.count)
        var from = level ?? allowed[0]
        for i in 0..<ready {
            let start = starts[i], end = min(start + Self.block, input.count)
            let to = i + 1 < allowed.count ? min(allowed[i], allowed[i + 1]) : allowed[i]
            for j in start..<end {
                let now = from + (to - from) * Float(j - start) / Float(end - start)
                output.append(max(-1, min(1, input[j] * now)))
            }
            from = to
            previous = allowed[i]
        }
        level = from
        carry = isLast ? [] : Array(input[starts[ready]...])
        return output
    }
}
