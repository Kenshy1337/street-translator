import AVFoundation
import SwiftUI

@MainActor
final class TranslatorModel: ObservableObject {
    static let shared = TranslatorModel()
    static let models = ["gemini-4-live-translate", "gemini-3.5-live-translate-preview"]
    static func name(of model: String) -> String { model.hasPrefix("gemini-4") ? "Gemini 4" : "Gemini 3.5" }
    static let voices = [
        ("split", "Женщины и мужчины отдельно"),
        ("Kore", "Женский, уверенный"), ("Aoede", "Женский, лёгкий"), ("Leda", "Женский, молодой"),
        ("Charon", "Мужской, спокойный"), ("Puck", "Мужской, живой"), ("Orus", "Мужской, твёрдый"),
    ]
    static let logFolder = URL.cachesDirectory.appending(path: "Shprah журнал")
    static let languages = [("ru", "Русский"), ("en", "English"), ("de", "Deutsch")]

    @Published var isRunning = false
    @Published var isStarting = false
    @Published var status = AudioPipeline.Status()
    @Published var original = ""
    @Published var translation = ""
    @Published var message: String?
    @Published var needsKey = false

    @Published var apiKey = Keychain.load() { didSet { Keychain.save(apiKey.trimmingCharacters(in: .whitespacesAndNewlines)) } }
    @AppStorage("model") var model = TranslatorModel.models[0]
    @AppStorage("accent") var accent = Accent.electric
    @AppStorage("language") var language = "ru"
    @AppStorage("includesPhone") var includesPhone = true
    @AppStorage("ducksOriginal") var ducksOriginal = true
    /// Пусто — голос подражает говорящему.
    @AppStorage("voiceName") var voiceName = ""
    @AppStorage("keepsLog") var keepsLog = false
    @AppStorage("fastVoice") var fastVoice = false
    @AppStorage("budget") var budget = 1.0
    @AppStorage("minLevelDb") var minLevelDb = -60.0 { didSet { pushLevels() } }
    @AppStorage("volume") var volume = 1.0 { didSet { pushLevels() } }

    var modelName: String { Self.name(of: model) }

    private var pipeline: AudioPipeline?

    func toggle() async {
        if isRunning || isStarting { stop(); return }
        message = nil
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { needsKey = true; return }
        let canUseMicrophone = await AVAudioApplication.requestRecordPermission()
        guard !isRunning, !isStarting else { return }
        await start(key: key, canUseMicrophone: canUseMicrophone)
    }

    func stop(reason: String? = nil) {
        pipeline?.stop()
        pipeline = nil
        isRunning = false
        isStarting = false
        status.isSpeech = false
        if let reason { message = reason }
    }

    private func start(key: String, canUseMicrophone: Bool) async {
        let pipeline = AudioPipeline(settings: .init(
            apiKey: key, model: model, targetLanguage: language,
            minLevelDb: Float(minLevelDb), volume: Float(volume),
            canUseMicrophone: canUseMicrophone, includesPhone: includesPhone, ducksOriginal: ducksOriginal,
            fastVoice: fastVoice, voice: VoiceChoice(name: voiceName), logFolder: keepsLog ? Self.logFolder : nil
        ))
        pipeline.onStatus = { [weak self, weak pipeline] status in
            Task { @MainActor in
                guard let self, let pipeline, self.pipeline === pipeline else { return }
                self.status = status
                if status.cost.dollars >= self.budget { self.stop(reason: "Достигнут лимит расходов.") }
            }
        }
        pipeline.onOriginal = { [weak self] text in
            Task { @MainActor in if let self { self.original = Self.recent(self.original + text) } }
        }
        pipeline.onTranslation = { [weak self] text in
            Task { @MainActor in if let self { self.translation = Self.recent(self.translation + text) } }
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
        isStarting = true
        do {
            try await pipeline.start()
            guard self.pipeline === pipeline else { return }
            isStarting = false
            isRunning = true
        } catch {
            guard self.pipeline === pipeline else { return }
            // Человек сам закрыл окно разрешения: ругаться не на что.
            stop(reason: error is CancellationError ? nil : error.localizedDescription)
        }
    }

    /// Храним последние минуты разговора и не начинаем с обрубка слова.
    private static func recent(_ text: String) -> String {
        guard text.count > 3000 else { return text }
        let tail = text.suffix(2400)
        return String(tail[(tail.firstIndex(of: " ") ?? tail.startIndex)...].drop { $0 == " " })
    }

    #if DEBUG
    /// Данные для скриншота в симуляторе: там нет ни наушников, ни улицы.
    func showDemo() {
        isRunning = true
        status.sources = [.around, .phone]
        status.isSpeech = true
        status.levelDb = -32
        status.cost.listened(140)
        status.cost.sent(38)
        status.cost.received(31)
        status.latency.speechStarted(at: 0)
        status.latency.audioArrived(at: 1.9)
        original = "გამარჯობა, რა ღირს ეს პური?"
        translation = "Здравствуйте, сколько стоит этот хлеб?"
        if CommandLine.arguments.contains("-long") {
            translation = String(repeating: "Сегодня мы гуляли по старому городу, заходили во дворы и слушали уличных музыкантов. ", count: 7) + "А потом пошли ужинать."
        }
    }
    #endif

    private func pushLevels() {
        pipeline?.update(minLevelDb: Float(minLevelDb), volume: Float(volume))
    }
}
