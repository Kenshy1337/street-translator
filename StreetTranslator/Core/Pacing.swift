import Foundation

/// Если перевод копится в очереди, проигрываем его чуть быстрее, чтобы догнать говорящего.
enum PlaybackPacer {
    static let maxRate: Float = 1.3

    /// `isHurrying` — следующая реплика уже ждёт.
    static func rate(backlog: TimeInterval, isHurrying: Bool = false) -> Float {
        // Без запаса не ускоряем: очередь опустеет раньше, чем придёт следующий кусок.
        let progress = Float(max(0, min(1, isHurrying ? (backlog - 0.35) / 0.8 : (backlog - 0.6) / 2)))
        return 1 + progress * ((isHurrying ? 1.45 : maxRate) - 1)
    }
}

/// Сколько прошло от обнаружения речи до первого звука перевода.
struct LatencyMeter {
    private(set) var last: TimeInterval?
    private(set) var average: TimeInterval?
    private var speechStart: TimeInterval?
    private var lastAudio: TimeInterval = -.infinity
    private var count = 0

    mutating func speechStarted(at time: TimeInterval) {
        // Ещё звучит перевод прошлой фразы: замер получился бы ложным.
        speechStart = time - lastAudio > 1 ? time : nil
    }

    mutating func audioArrived(at time: TimeInterval) {
        lastAudio = time
        guard let start = speechStart else { return }
        speechStart = nil
        let value = time - start
        last = value
        count += 1
        average = (average ?? 0) + (value - (average ?? 0)) / Double(count)
    }
}

/// Где теряется время между текстом перевода и голосом.
struct DeliveryMeter {
    /// Ждали звук от Gemini после появления текста.
    private(set) var server: TimeInterval?
    /// Звук ждал своей очереди в телефоне.
    private(set) var playback: TimeInterval?

    private var textAt: TimeInterval?
    private var lastEvent: TimeInterval = -.infinity
    private var serverCount = 0
    private var playbackCount = 0

    mutating func textArrived(at time: TimeInterval) {
        // Меряем только начало фразы, после паузы.
        if textAt == nil, time - lastEvent > 1 { textAt = time }
        lastEvent = time
    }

    mutating func voiceArrived(at time: TimeInterval, queued: TimeInterval) {
        if let start = textAt {
            serverCount += 1
            server = Self.average(server, time - start, serverCount)
            textAt = nil
        }
        lastEvent = time
        playbackCount += 1
        playback = Self.average(playback, queued, playbackCount)
    }

    private static func average(_ old: TimeInterval?, _ new: TimeInterval, _ count: Int) -> TimeInterval {
        (old ?? 0) + (new - (old ?? 0)) / Double(count)
    }
}
