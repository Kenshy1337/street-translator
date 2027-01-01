import Foundation

/// Решает, какие кусочки звука отправлять в платную модель.
///
/// Пока речи нет, последние `prerollChunks` кусочков лежат в буфере.
/// Речь началась — буфер уходит целиком, поэтому первое слово не теряется.
/// Речь закончилась — ещё `hangoverChunks` кусочков отправляются, чтобы модель услышала паузу.
struct SpeechGate {
    var startConfidence: Double = 0.6
    var keepConfidence: Double = 0.35
    /// Тише этого уровня речь считаем фоном и не переводим.
    var minLevelDb: Float = -60
    /// Кусочек = 100 мс. Детектор отвечает с задержкой до ~0,6 с, поэтому буфер больше секунды.
    var prerollChunks = 12
    var hangoverChunks = 18

    private(set) var isOpen = false
    private var preroll: [Data] = []
    private var quietChunks = 0

    /// Возвращает кусочки, которые нужно отправить прямо сейчас (часто — ни одного).
    mutating func process(_ chunk: Data, confidence: Double, levelDb: Float) -> [Data] {
        if isOpen {
            let speaking = confidence >= keepConfidence && levelDb >= minLevelDb
            quietChunks = speaking ? 0 : quietChunks + 1
            if quietChunks >= hangoverChunks {
                isOpen = false
                quietChunks = 0
            }
            return [chunk]
        }

        preroll.append(chunk)
        if preroll.count > prerollChunks { preroll.removeFirst(preroll.count - prerollChunks) }

        guard confidence >= startConfidence, levelDb >= minLevelDb else { return [] }
        isOpen = true
        quietChunks = 0
        defer { preroll.removeAll() }
        return preroll
    }
}
