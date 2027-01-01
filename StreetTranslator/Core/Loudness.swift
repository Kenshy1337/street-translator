import Foundation

/// Делает перевод таким же громким, как оригинал: далёкий голос — тихо, близкий — громко.
///
/// Перевод приходит на несколько секунд позже речи, поэтому берём громкость не «сейчас»,
/// а из окна в прошлом, где человек, скорее всего, и говорил.
struct LoudnessTracker {
    /// Уровень, который звучит на полную громкость / на минимальную.
    var nearDb: Float = -25
    var farDb: Float = -60
    var minGain: Float = 0.12
    var windowStart: TimeInterval = 6
    var windowEnd: TimeInterval = 1

    private var history: [(time: TimeInterval, db: Float)] = []
    private var lastGain: Float = 0.6

    mutating func add(levelDb: Float, at time: TimeInterval) {
        history.append((time, levelDb))
        history.removeAll { $0.time < time - 15 }
    }

    mutating func gain(at time: TimeInterval) -> Float {
        let window = history.filter { $0.time >= time - windowStart && $0.time <= time - windowEnd }
        guard !window.isEmpty else { return lastGain }
        // Среднее по энергии: паузы между словами почти не занижают результат.
        let power = window.reduce(Float(0)) { $0 + pow(10, $1.db / 10) } / Float(window.count)
        lastGain = gain(forDb: 10 * log10(power))
        return lastGain
    }

    func gain(forDb db: Float) -> Float {
        let position = max(0, min(1, (db - farDb) / (nearDb - farDb)))
        // Интерполяция в децибелах, а не в разах: так громкость меняется естественно для слуха.
        let minGainDb = 20 * log10(minGain)
        return pow(10, minGainDb * (1 - position) / 20)
    }
}
