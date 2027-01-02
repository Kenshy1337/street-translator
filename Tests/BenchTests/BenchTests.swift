import AVFoundation
import XCTest
@testable import Core

/// Прогоняет записи диалогов через тот же код, что в приложении, и настоящий Gemini, в реальном времени.
/// Только записывает результат; оценки ставит bench/score.py.
final class BenchTests: XCTestCase {
    private struct Variant {
        let name: String
        var voice: String?
        var instruction: String?
        var choice: VoiceChoice?
        var hint: (Speaker) -> String? = { $0.instruction }
    }

    private static let variants = [
        Variant(name: "default"),
        Variant(name: "hint", instruction: """
        The audio is a conversation between several people. When a speaker talks about themselves, \
        use grammatical gender that matches the speaker's voice: feminine forms for a woman's voice, \
        masculine forms for a man's voice.
        """),
        Variant(name: "fixed", voice: "Kore"),
        // Как в приложении: женщины и мужчины в отдельных сеансах.
        Variant(name: "mirror", choice: .mirror),
        Variant(name: "pair", choice: .pair),
        // Подбор подсказки.
        Variant(name: "none", choice: .mirror, hint: { _ in nil }),
        Variant(name: "russian", choice: .mirror, hint: {
            $0 == .woman ? "Говорит женщина. О себе она говорит в женском роде." : "Говорит мужчина. О себе он говорит в мужском роде."
        }),
        Variant(name: "anylang", choice: .mirror, hint: {
            let (who, forms) = $0 == .woman ? ("a woman", "feminine") : ("a man", "masculine")
            return """
            Translate into Russian. The speech can be in any language: recognize the language only from the audio. \
            The speaker is \(who): in Russian, use \(forms) grammatical forms when the speaker talks about themselves.
            """
        }),
    ]

    private struct Moment: Codable { let time: Double; let kind: String; let text: String }

    func testBench() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let root = env["BENCH_DIR"], let key = env["GEMINI_API_KEY"], !key.isEmpty else {
            throw XCTSkip("нет BENCH_DIR или ключа")
        }
        let base = URL(fileURLWithPath: root)
        let names = Set((env["BENCH_VARIANTS"] ?? "default").split(separator: ",").map(String.init))
        let scenes = try FileManager.default.contentsOfDirectory(at: base.appending(path: "scenes"), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wav" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var jobs = Self.variants.filter { names.contains($0.name) }.flatMap { variant in scenes.map { ($0, variant) } }
        XCTAssertFalse(jobs.isEmpty)

        // Сразу несколько сеансов: каждый идёт в реальном времени.
        let parallel = Int(env["BENCH_PARALLEL"] ?? "") ?? 2
        var failures: [String] = []
        await withTaskGroup(of: String?.self) { group in
            func next() {
                guard !jobs.isEmpty else { return }
                let (scene, variant) = jobs.removeFirst()
                group.addTask {
                    let name = "\(scene.deletingPathExtension().lastPathComponent).\(variant.name)"
                    do {
                        try await Self.run(scene, variant, key: key, model: env["BENCH_MODEL"] ?? "gemini-4-live-translate",
                                           folder: base.appending(path: "results/\(name)"))
                        print("SCENE \(name) ok")
                        return nil
                    } catch {
                        print("SCENE \(name) FAILED \(error)")
                        return "\(name): \(error)"
                    }
                }
            }
            for _ in 0..<parallel { next() }
            for await failure in group {
                if let failure { failures.append(failure) }
                // Лимит исчерпан: дальше стучаться бесполезно.
                if failures.count >= 3 { jobs.removeAll() }
                next()
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    private static func run(_ scene: URL, _ variant: Variant, key: String, model: String, folder: URL) async throws {
        let input = try AVAudioFile(forReading: scene, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard input.processingFormat == TranslationLine.format,
              let sound = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: AVAudioFrameCount(input.length)) else {
            throw Problem("нужен моно WAV 16 кГц")
        }
        try input.read(into: sound)

        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = try SessionLog(folder: folder.appending(path: "log"))
        let clients = variant.choice.map { GeminiClient.clients(apiKey: key, model: model, targetLanguage: "ru", voice: $0, instruction: variant.hint) }
            ?? [GeminiClient(apiKey: key, model: model, targetLanguage: "ru", voice: variant.voice, instruction: variant.instruction)]
        let line = try TranslationLine(source: .phone, clients: clients, queue: DispatchQueue(label: "bench"), log: log)

        let start = ProcessInfo.processInfo.systemUptime
        let lock = NSLock()
        var moments: [Moment] = []
        var fatal: String?
        func add(_ kind: String, _ text: String) {
            lock.withLock { moments.append(Moment(time: ProcessInfo.processInfo.systemUptime - start, kind: kind, text: text)) }
        }
        line.onOriginal = { add("original", $0) }
        line.onTranslation = { add("translation", $0) }
        line.onFatal = { reason in lock.withLock { fatal = reason } }

        let engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.offline, format: TranslationLine.voiceFormat, maximumFrameCount: 480)
        line.attach(to: engine)
        try engine.start()
        line.resume()
        line.connect()
        defer { line.stop(); engine.stop(); log.close() }

        // То, что слышит человек, с настоящими паузами и обрывами.
        let heard = AVAudioPCMBuffer(pcmFormat: TranslationLine.voiceFormat, frameCapacity: 480)!
        let ear = try AVAudioFile(forWriting: folder.appending(path: "heard.wav"), settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 24_000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)

        // После диалога 15 секунд тихой комнаты: перевод должен договорить сам.
        let step = 800
        let total = Int(sound.frameLength) + 15 * 16_000
        var fed = 0, rendered = 0
        while fed < total {
            let now = ProcessInfo.processInfo.systemUptime - start
            while Double(fed) < now * 16_000, fed < total {
                let chunk = AVAudioPCMBuffer(pcmFormat: TranslationLine.format, frameCapacity: AVAudioFrameCount(step))!
                chunk.frameLength = AVAudioFrameCount(step)
                for i in 0..<step {
                    chunk.floatChannelData![0][i] = fed + i < Int(sound.frameLength)
                        ? sound.floatChannelData![0][fed + i] : Float.random(in: -0.0005...0.0005)
                }
                line.receive(chunk)
                fed += step
            }
            while Double(rendered) < now * 24_000 {
                guard try engine.renderOffline(480, to: heard) == .success else { break }
                try ear.write(from: heard)
                rendered += 480
            }
            if let reason = lock.withLock({ fatal }) { throw Problem(reason) }
            try await Task.sleep(nanoseconds: 8_000_000)
        }
        let all = lock.withLock { moments }
        try JSONEncoder().encode(all).write(to: folder.appending(path: "text.json"))
        if all.isEmpty { throw Problem("Gemini ничего не прислал") }
    }

    private struct Problem: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }
}
