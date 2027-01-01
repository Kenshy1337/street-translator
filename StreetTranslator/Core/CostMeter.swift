import Foundation

/// Оценка расходов по длительности звука. Точные суммы — в кабинете Google.
struct CostMeter {
    /// Цены Gemini Live Translate на декабрь 2026: 25 токенов в секунду, $3.50 / $21 за 1M токенов.
    static let inputPerSecond = 25 * 3.5 / 1_000_000
    static let outputPerSecond = 25 * 21.0 / 1_000_000

    private(set) var listenedSeconds: Double = 0
    private(set) var sentSeconds: Double = 0
    private(set) var receivedSeconds: Double = 0

    mutating func listened(_ seconds: Double) { listenedSeconds += seconds }
    mutating func sent(_ seconds: Double) { sentSeconds += seconds }
    mutating func received(_ seconds: Double) { receivedSeconds += seconds }

    var dollars: Double {
        sentSeconds * Self.inputPerSecond + receivedSeconds * Self.outputPerSecond
    }
}
