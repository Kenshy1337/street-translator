import Foundation

/// Убирает из перевода лишние паузы. Gemini присылает тишину вместе с речью,
/// и если ставить её в очередь, каждое следующее слово звучит позже, чем могло бы.
struct PauseTrimmer {
    static let frame = 240 // 10 мс при 24 кГц
    var thresholdDb: Float = -50
    /// Естественная пауза между словами, которую сохраняем.
    var maxPauseFrames = 18
    /// Чуть тишины перед словом: тихие согласные не должны срезаться.
    var leadInFrames = 4

    private var quietFrames = Int.max / 2 // тишина до первого слова не нужна вовсе
    private var skipped: [[Float]] = []

    /// `isIdle` — в наушниках сейчас тихо, то есть пауза уже случилась сама.
    /// `canShorten` — запаса хватает. Иначе паузу не трогаем: срезав её, останемся без запаса посреди слова.
    mutating func process(_ samples: [Float], isIdle: Bool, canShorten: Bool = true) -> [Float] {
        var output: [Float] = []
        output.reserveCapacity(samples.count)
        for start in stride(from: 0, to: samples.count, by: Self.frame) {
            let piece = Array(samples[start..<min(start + Self.frame, samples.count)])
            if PCM.levelDb(piece) > thresholdDb {
                skipped.forEach { output += $0 }
                skipped.removeAll(keepingCapacity: true)
                quietFrames = 0
                output += piece
            } else if quietFrames < maxPauseFrames || !canShorten, !(isIdle && output.isEmpty) {
                skipped.forEach { output += $0 }
                skipped.removeAll(keepingCapacity: true)
                quietFrames = min(quietFrames, maxPauseFrames) + 1
                output += piece
            } else {
                skipped.append(piece)
                if skipped.count > leadInFrames { skipped.removeFirst() }
            }
        }
        return output
    }
}
