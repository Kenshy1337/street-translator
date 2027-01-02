import Foundation

/// Ускоряет речь, не меняя высоту голоса: время от времени плавно склеивает два соседних
/// периода голоса в один. Всё остальное копируется как есть, а при обычной скорости
/// звук проходит насквозь без единого изменения.
struct TimeCompressor {
    private static let minLag = 60   // 400 Гц при 24 кГц
    private static let maxLag = 360  // 67 Гц
    private var buffer: [Float] = []
    private var toCopy = 0

    mutating func process(_ samples: [Float], rate: Float) -> [Float] {
        guard rate > 1.01 else { return flush() + samples }
        buffer += samples
        var output: [Float] = []
        output.reserveCapacity(buffer.count)
        var position = 0
        while true {
            if toCopy > 0 {
                let count = min(toCopy, buffer.count - position)
                output += buffer[position..<position + count]
                position += count
                toCopy -= count
                if toCopy > 0 { break }
            }
            guard buffer.count - position >= Self.maxLag * 2 else { break }
            let lag = bestLag(at: position)
            for i in 0..<lag {
                let mix = Float(i) / Float(lag)
                output.append(buffer[position + i] * (1 - mix) + buffer[position + lag + i] * mix)
            }
            position += lag * 2
            toCopy = Int(Float(lag) * (2 - rate) / (rate - 1))
        }
        buffer.removeFirst(position)
        return output
    }

    /// Остаток, который ждал продолжения.
    mutating func flush() -> [Float] {
        defer { buffer.removeAll(); toCopy = 0 }
        return buffer
    }

    /// Сдвиг, при котором соседние куски похожи сильнее всего.
    private func bestLag(at start: Int) -> Int {
        buffer.withUnsafeBufferPointer { x in
            var best = Self.minLag, bestScore = -Float.infinity
            for lag in stride(from: Self.minLag, through: Self.maxLag, by: 2) {
                var cross: Float = 0, a: Float = 1e-9, b: Float = 1e-9
                for i in stride(from: 0, to: Self.maxLag, by: 2) {
                    let p = x[start + i], q = x[min(start + lag + i, x.count - 1)]
                    cross += p * q; a += p * p; b += q * q
                }
                let score = cross / (a * b).squareRoot()
                if score > bestScore { bestScore = score; best = lag }
            }
            return best
        }
    }
}
