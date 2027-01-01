import Foundation

/// Если перевод копится в очереди, проигрываем его чуть быстрее, чтобы догнать говорящего.
enum PlaybackPacer {
    static let maxRate: Float = 1.25

    static func rate(backlog: TimeInterval) -> Float {
        let progress = max(0, min(1, (backlog - 0.5) / 2))
        return 1 + Float(progress) * (maxRate - 1)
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
