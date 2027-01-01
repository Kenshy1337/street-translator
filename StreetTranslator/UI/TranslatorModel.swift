import AVFoundation
import SwiftUI

@MainActor
final class TranslatorModel: ObservableObject {
    static let models = ["gemini-4-live-translate", "gemini-3.5-live-translate-preview"]
    static let languages = [("ru", "Русский"), ("en", "English"), ("de", "Deutsch")]

    @Published var isRunning = false
    @Published var status = AudioPipeline.Status()
    @Published var original = ""
    @Published var translation = ""
    @Published var message: String?

    @Published var apiKey = Keychain.load() { didSet { Keychain.save(apiKey.trimmingCharacters(in: .whitespacesAndNewlines)) } }
    @AppStorage("model") var model = TranslatorModel.models[0]
    @AppStorage("language") var language = "ru"
    @AppStorage("budget") var budget = 1.0
    @AppStorage("minLevelDb") var minLevelDb = -60.0 { didSet { pushLevels() } }
    @AppStorage("volume") var volume = 1.0 { didSet { pushLevels() } }

    private var pipeline: AudioPipeline?

    func toggle() async {
        if isRunning { stop(); return }
        message = nil
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { message = "Впиши ключ Gemini API в настройках."; return }
        guard await AVAudioApplication.requestRecordPermission() else {
            message = "Нет доступа к микрофону. Включи его в настройках iPhone."
            return
        }
        guard !isRunning else { return }
        start(key: key)
    }

    func stop(reason: String? = nil) {
        pipeline?.stop()
        pipeline = nil
        isRunning = false
        status.isSpeech = false
        if let reason { message = reason }
    }

    private func start(key: String) {
        let pipeline = AudioPipeline(settings: .init(
            apiKey: key, model: model, targetLanguage: language,
            minLevelDb: Float(minLevelDb), volume: Float(volume)
        ))
        pipeline.onStatus = { [weak self, weak pipeline] status in
            Task { @MainActor in
                guard let self, let pipeline, self.pipeline === pipeline else { return }
                self.status = status
                if status.cost.dollars >= self.budget { self.stop(reason: "Достигнут лимит расходов.") }
            }
        }
        pipeline.onOriginal = { [weak self] text in
            Task { @MainActor in if let self { self.original = String((self.original + text).suffix(600)) } }
        }
        pipeline.onTranslation = { [weak self] text in
            Task { @MainActor in if let self { self.translation = String((self.translation + text).suffix(600)) } }
        }
        pipeline.onStopped = { [weak self, weak pipeline] reason in
            Task { @MainActor in
                guard let self, let pipeline, self.pipeline === pipeline else { return }
                self.stop(reason: reason)
            }
        }

        original = ""
        translation = ""
        status = .init()
        self.pipeline = pipeline
        do {
            try pipeline.start()
            isRunning = true
        } catch {
            stop(reason: error.localizedDescription)
        }
    }

    private func pushLevels() {
        pipeline?.update(minLevelDb: Float(minLevelDb), volume: Float(volume))
    }
}
