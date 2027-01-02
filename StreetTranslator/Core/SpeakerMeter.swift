import Foundation

/// Женский или мужской голос. Крошечная нейросеть, обученная на живых людях (bench/train_voice.py),
/// работает прямо в телефоне. Признаки те же, что в bench/voice.py: менять только вместе.
struct SpeakerMeter {
    private static let window = 512, hop = 320, minLag = 40, maxLag = 230, bands = 24
    private static let span = window + maxLag
    private static let rate: Float = 16_000
    private static let hann: [Float] = (0..<window).map { 0.5 - 0.5 * cos(2 * .pi * Float($0) / Float(window)) }
    /// Какие частоты и с каким весом попадают в каждую полосу.
    private static let bank: [[(bin: Int, weight: Float)]] = {
        func mel(_ f: Double) -> Double { 2595 * log10(1 + f / 700) }
        let low = mel(100), high = mel(7000)
        let edges = (0..<bands + 2).map { i -> Double in
            let m = low + (high - low) * Double(i) / Double(bands + 1)
            return 700 * (pow(10, m / 2595) - 1) * Double(window) / Double(rate)
        }
        return (0..<bands).map { i in
            let a = edges[i], b = edges[i + 1], c = edges[i + 2]
            return (0...window / 2).compactMap { k in
                let weight = min((Double(k) - a) / (b - a), (c - Double(k)) / (c - b))
                return weight > 0 ? (k, Float(weight)) : nil
            }
        }
    }()
    private static let transform = FourierTransform(size: window)

    private var buffer: [Float] = []
    private var top: Float = -60

    /// Для каждого кадра с голосом — насколько он женский (больше нуля) или мужской (меньше нуля), от -4 до 4.
    mutating func process(_ samples: [Float]) -> [Float] {
        buffer += samples
        var answers: [Float] = []
        var start = 0
        while start + Self.span <= buffer.count {
            if let features = features(at: start) { answers.append(Self.network(features)) }
            start += Self.hop
        }
        buffer.removeFirst(start)
        return answers
    }

    private mutating func features(at start: Int) -> [Float]? {
        var frame = Array(buffer[start..<start + Self.span])
        let mean = frame.reduce(0, +) / Float(frame.count)
        for i in frame.indices { frame[i] -= mean }

        var energy: Float = 0
        for i in 0..<Self.window { energy += frame[i] * frame[i] }
        let level = 10 * log10(energy / Float(Self.window) + 1e-10)
        top = max(level, top - 0.05)
        guard level > max(-55, top - 22) else { return nil }

        // Высота голоса: сдвиг, при котором звук похож сам на себя.
        var score = [Float](repeating: 0, count: Self.maxLag + 1)
        var shifted = energy, peak: Float = 0
        frame.withUnsafeBufferPointer { x in
            for lag in 1...Self.maxLag {
                shifted += x[Self.window + lag - 1] * x[Self.window + lag - 1] - x[lag - 1] * x[lag - 1]
                guard lag >= Self.minLag else { continue }
                var sum: Float = 0
                for i in 0..<Self.window { sum += x[i] * x[i + lag] }
                score[lag] = sum / (energy * max(shifted, 0) + 1e-12).squareRoot()
                peak = max(peak, score[lag])
            }
        }
        guard peak > 0.7, let lag = (Self.minLag + 1..<Self.maxLag).first(where: {
            score[$0] > 0.88 * peak && score[$0] >= score[$0 - 1] && score[$0] >= score[$0 + 1]
        }) else { return nil }

        let power = Self.transform.power((0..<Self.window).map { frame[$0] * Self.hann[$0] })
        var result = Self.bank.map { band in log(band.reduce(Float(0)) { $0 + power[$1.bin] * $1.weight } + 1e-7) }
        let average = result.reduce(0, +) / Float(result.count)
        for i in result.indices { result[i] = (result[i] - average) / 2 }
        return result + [3 * log(Self.rate / Float(lag) / 160), peak]
    }

    private static func network(_ input: [Float]) -> Float {
        func layer(_ x: [Float], _ w: [Float], _ b: [Float]) -> [Float] {
            b.indices.map { row in
                var sum = b[row]
                for i in x.indices { sum += w[row * x.count + i] * x[i] }
                return sum
            }
        }
        let first = layer(input, SpeakerWeights.w0, SpeakerWeights.b0).map { max(0, $0) }
        let second = layer(first, SpeakerWeights.w1, SpeakerWeights.b1).map { max(0, $0) }
        return max(-4, min(4, layer(second, SpeakerWeights.w2, SpeakerWeights.b2)[0]))
    }
}

/// Обычное быстрое преобразование Фурье для размеров-степеней двойки.
struct FourierTransform {
    private let size: Int
    private let cosines: [Float]
    private let sines: [Float]

    init(size: Int) {
        self.size = size
        cosines = (0..<size / 2).map { cos(2 * .pi * Float($0) / Float(size)) }
        sines = (0..<size / 2).map { -sin(2 * .pi * Float($0) / Float(size)) }
    }

    /// Мощность частот от нуля до половины частоты дискретизации.
    func power(_ input: [Float]) -> [Float] {
        var re = input, im = [Float](repeating: 0, count: size)
        var j = 0
        for i in 1..<size {
            var bit = size >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if i < j { re.swapAt(i, j) }
        }
        var length = 2
        while length <= size {
            let half = length / 2, step = size / length
            for start in stride(from: 0, to: size, by: length) {
                for k in 0..<half {
                    let c = cosines[k * step], s = sines[k * step]
                    let a = start + k, b = a + half
                    let x = re[b] * c - im[b] * s, y = re[b] * s + im[b] * c
                    re[b] = re[a] - x; im[b] = im[a] - y
                    re[a] += x; im[a] += y
                }
            }
            length *= 2
        }
        return (0...size / 2).map { re[$0] * re[$0] + im[$0] * im[$0] }
    }
}
