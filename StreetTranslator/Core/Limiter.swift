import Foundation

/// Меняет громкость плавно и заранее прижимает громкие места, чтобы голос не хрипел.
struct Limiter {
    static let ceiling: Float = 0.95
    private static let block = 120 // 5 мс
    private var last: Float?

    mutating func process(_ samples: [Float], gain: Float) -> [Float] {
        guard !samples.isEmpty else { return [] }
        // Допустимая громкость каждого кусочка.
        var allowed: [Float] = stride(from: 0, to: samples.count, by: Self.block).map { start in
            let peak = samples[start..<min(start + Self.block, samples.count)].reduce(Float(0)) { max($0, abs($1)) }
            return min(gain, Self.ceiling / max(peak, 1e-6))
        }
        // Тише — сразу, громче — постепенно, примерно за 100 мс.
        var previous = last ?? allowed[0]
        for i in allowed.indices {
            allowed[i] = min(allowed[i], previous + max(gain, 0.1) * 0.05)
            previous = allowed[i]
        }
        var output = samples
        var from = last ?? allowed[0]
        for i in allowed.indices {
            let start = i * Self.block, end = min(start + Self.block, samples.count)
            let to = i + 1 < allowed.count ? min(allowed[i], allowed[i + 1]) : allowed[i]
            for j in start..<end {
                let level = from + (to - from) * Float(j - start) / Float(end - start)
                output[j] = max(-1, min(1, samples[j] * level))
            }
            from = to
        }
        last = from
        return output
    }
}
