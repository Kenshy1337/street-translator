import Foundation

/// Решает, какие кусочки звука отправлять в модель.
///
/// Пока речи нет, последние `prerollChunks` кусочков лежат в буфере.
/// Речь началась — буфер уходит целиком, поэтому первое слово не теряется.
/// Речь закончилась — досылаем тихий хвост, пока перевод не договорит: Gemini выдаёт
/// звук только в ответ на входящий, и без хвоста последнее слово обрывается на середине.
struct SpeechGate {
    enum State: Equatable {
        case closed
        case open(quiet: Int)
        case tail(sent: Int)
    }

    var startConfidence: Double = 0.6
    var keepConfidence: Double = 0.35
    /// Тише этого уровня речь считаем фоном и не переводим.
    var minLevelDb: Float = -60
    /// Кусочек = 100 мс. Детектор отвечает с задержкой до ~0,6 с, поэтому буфер больше секунды.
    var prerollChunks = 12
    var hangoverChunks = 18
    /// Перевод отстаёт примерно на 5 секунд, столько хвоста нужно всегда.
    var minTailChunks = 35
    /// Предохранитель, чтобы не слать тишину вечно.
    var maxTailChunks = 150

    private(set) var state = State.closed
    private var preroll: [Data] = []

    var isOpen: Bool { if case .open = state { true } else { false } }

    /// Возвращает кусочки, которые нужно отправить прямо сейчас (в тишине — ни одного).
    /// `isTranslating` — перевод последней фразы ещё звучит или ещё приходит.
    mutating func process(_ chunk: Data, confidence: Double, levelDb: Float, isTranslating: Bool) -> [Data] {
        let loud = levelDb >= minLevelDb

        if case .open(let quiet) = state {
            let now = confidence >= keepConfidence && loud ? 0 : quiet + 1
            state = now >= hangoverChunks ? .tail(sent: 0) : .open(quiet: now)
            return [chunk]
        }

        preroll.append(chunk)
        if preroll.count > prerollChunks { preroll.removeFirst(preroll.count - prerollChunks) }

        if confidence >= startConfidence, loud {
            state = .open(quiet: 0)
            defer { preroll.removeAll() }
            return preroll
        }

        guard case .tail(let sent) = state else { return [] }
        let finished = sent >= minTailChunks && !isTranslating
        if finished || sent >= maxTailChunks {
            state = .closed
            return []
        }
        state = .tail(sent: sent + 1)
        return [Self.hush(bytes: chunk.count)]
    }

    /// Едва слышный шорох вместо тишины: на абсолютных нулях модели Live иногда замирают.
    static func hush(bytes: Int) -> Data {
        var seed: UInt32 = 0x9E37_79B9
        var data = Data(capacity: bytes)
        while data.count + 1 < bytes {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let bits = UInt16(bitPattern: Int16(seed >> 29) - 3)
            data.append(UInt8(bits & 0xFF))
            data.append(UInt8(bits >> 8))
        }
        return data
    }
}
