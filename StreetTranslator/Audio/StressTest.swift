#if DEBUG
import Foundation

/// Запускается в симуляторе с аргументом -stress. Снимает и надевает наушники, включает и выключает
/// перевод и проверяет, что приложение живо и слушает именно то, что должно.
@MainActor
enum StressTest {
    static func run() async {
        var failures: [String] = []
        let started = Date()
        for round in 0..<12 {
            write("раунд \(round), прошло \(Int(Date().timeIntervalSince(started))) с, ошибок \(failures.count)")
            let phone = round % 3 != 2
            AudioPipeline.simulated = (headphones: round % 2 == 0, phone: phone)
            let pipeline = AudioPipeline(settings: .init(
                apiKey: "stress", model: "m", targetLanguage: "ru", minLevelDb: -60, volume: 1,
                canUseMicrophone: true, includesPhone: phone, ducksOriginal: round % 2 == 0, fastVoice: round % 4 == 0,
                voice: round % 2 == 0 ? .single("Kore") : .mirror, logFolder: round % 3 == 0 ? .temporaryDirectory.appending(path: "stress-log") : nil
            ))
            var stopReason: String?
            pipeline.onStopped = { reason in
                if !reason.hasPrefix("Gemini") { DispatchQueue.main.async { stopReason = reason } }
            }
            do {
                try await pipeline.start()
            } catch {
                // Без наушников и без телефона слушать нечего: это правильный отказ.
                if phone || round % 2 == 0 { failures.append("раунд \(round): \(error.localizedDescription)") }
                pipeline.stop()
                continue
            }
            for step in 0..<6 {
                let headphones = step % 2 == 1
                AudioPipeline.simulated = (headphones: headphones, phone: phone)
                // Несколько событий подряд, как присылает iOS.
                for _ in 0..<3 { pipeline.simulateRouteChange() }
                try? await Task.sleep(for: .milliseconds(900))
                let expected = SourcePlan.sources(headphones: headphones, microphone: true, phone: phone)
                if expected.isEmpty {
                    if stopReason == nil { failures.append("раунд \(round): не объяснил остановку") }
                    break
                }
                if pipeline.activeSources != expected { failures.append("раунд \(round).\(step): слушает \(pipeline.activeSources), ждали \(expected)") }
                if !pipeline.isHealthy { failures.append("раунд \(round).\(step): движок стоит") }
            }
            pipeline.stop()
        }
        let report = failures.isEmpty ? "STRESS OK" : "STRESS FAILED\n" + failures.joined(separator: "\n")
        write(report + "\nвсего \(Int(Date().timeIntervalSince(started))) с")
    }

    private static func write(_ text: String) {
        try? text.write(to: .documentsDirectory.appending(path: "stress.txt"), atomically: true, encoding: .utf8)
    }
}
#endif
