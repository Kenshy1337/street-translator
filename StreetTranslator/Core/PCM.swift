import Foundation

enum PCM {
    /// Тишина: ниже этого уровня не опускаемся, чтобы не получить -inf.
    static let silenceDb: Float = -100

    /// Громкость фрагмента в dBFS (0 — максимум, -60 — почти тишина).
    static func levelDb(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return silenceDb }
        let power = samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count)
        guard power > 0 else { return silenceDb }
        return max(silenceDb, 10 * log10(power))
    }

    /// Усиливает голос, не давая громким местам хрипеть.
    static func amplify(_ samples: [Float], by gain: Float) -> [Float] {
        samples.map { sample in
            let value = sample * gain, size = abs(value)
            guard size > 0.8 else { return value }
            return (value < 0 ? -1 : 1) * (0.8 + 0.2 * tanh((size - 0.8) / 0.2))
        }
    }

    /// Float [-1, 1] → 16-битный little-endian PCM.
    static func encodeInt16(_ samples: [Float]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            let value = Int16(max(-1, min(1, sample)) * 32767)
            let bits = UInt16(bitPattern: value)
            data.append(UInt8(bits & 0xFF))
            data.append(UInt8(bits >> 8))
        }
        return data
    }

    /// 16-битный little-endian PCM → Float [-1, 1].
    static func decodeInt16(_ data: Data) -> [Float] {
        let bytes = [UInt8](data)
        return stride(from: 0, to: bytes.count - bytes.count % 2, by: 2).map { i in
            let bits = UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8
            return Float(Int16(bitPattern: bits)) / 32768
        }
    }
}
