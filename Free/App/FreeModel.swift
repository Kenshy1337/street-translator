import SwiftUI
import Translation

@MainActor
final class FreeModel: ObservableObject {
    static let targets = ["ru", "en", "de"]

    enum Stage: Equatable { case off, starting(String), running }

    struct Line: Identifiable {
        let id: Int
        var original: String
        var translation: String
    }

    @Published var stage = Stage.off
    @Published var lines: [Line] = []
    @Published var message: String?
    @Published var loudness = 0.0
    @Published var isSpeech = false
    @Published var delay: TimeInterval?
    @Published var languages = ["en", "de", "es", "fr", "it"]
    /// Пока не nil, iOS показывает окно скачивания языков.
    @Published var download: TranslationSession.Configuration?

    @AppStorage("from") var from = "en"
    @AppStorage("to") var to = "ru"
    @AppStorage("precise") var precise = false

    private var pipeline: FreePipeline?
    private var starting: Task<Void, Never>?
    private var downloaded: CheckedContinuation<Void, Never>?
    private var quiet: Task<Void, Never>?
    private var count = 0

    var isBusy: Bool { stage != .off }
    private var strategy: TranslationSession.Strategy { precise ? .highFidelity : .lowLatency }

    static func name(_ code: String) -> String {
        Locale(identifier: "ru").localizedString(forLanguageCode: code) ?? code
    }

    func loadLanguages() async {
        let supported = await Recognizer.languages()
        if !supported.isEmpty { languages = supported.sorted { Self.name($0) < Self.name($1) } }
    }

    func toggle() {
        if isBusy { stop(); return }
        message = nil
        guard from != to else { message = "Выбери два разных языка."; return }
        stage = .starting("Включаюсь")
        starting = Task {
            do {
                try await start()
            } catch {
                guard !Task.isCancelled else { return }
                stop(reason: error is CancellationError ? nil : error.localizedDescription)
            }
        }
    }

    func stop(reason: String? = nil) {
        starting?.cancel()
        starting = nil
        finishDownload()
        pipeline?.stop()
        pipeline = nil
        quiet?.cancel()
        isSpeech = false
        loudness = 0
        stage = .off
        if let reason { message = reason }
    }

    private func start() async throws {
        let recognizer = try await Recognizer.prepare(language: from) { _ in
            self.stage = .starting("Скачиваю язык речи")
        }
        do {
            try Task.checkCancellation()
            try await prepareTranslation()
            try Task.checkCancellation()
            stage = .starting("Разреши захват экрана")
            let pipeline = try FreePipeline(from: from, to: to, strategy: strategy)
            connect(pipeline)
            self.pipeline = pipeline
            try await pipeline.start(recognizer)
            try Task.checkCancellation()
        } catch {
            recognizer.cancel()
            throw error
        }
        lines = []
        delay = nil
        stage = .running
    }

    private func connect(_ pipeline: FreePipeline) {
        pipeline.onPhrase = { [weak self] original, translation in
            guard let self else { return }
            self.count += 1
            self.lines.append(Line(id: self.count, original: original, translation: translation))
            if self.lines.count > 60 { self.lines.removeFirst() }
        }
        pipeline.onDelay = { [weak self] in self?.delay = $0 }
        pipeline.onLevel = { [weak self] in self?.loudness = Double(max(0, min(1, ($0 + 60) / 40))) }
        pipeline.onSpeech = { [weak self] in
            guard let self else { return }
            self.isSpeech = true
            self.quiet?.cancel()
            self.quiet = Task {
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { self.isSpeech = false }
            }
        }
        pipeline.onStopped = { [weak self] in self?.stop(reason: $0) }
    }

    var source: SoundSource { pipeline?.source ?? .phone }

    // MARK: - Скачивание перевода

    private struct NoLanguages: LocalizedError {
        var errorDescription: String? { "Без скачанных языков перевод не заработает. Нужен интернет один раз." }
    }

    private struct NoPair: LocalizedError {
        var errorDescription: String? { "iPhone не умеет переводить эту пару языков." }
    }

    private func prepareTranslation() async throws {
        let source = Locale.Language(identifier: from), target = Locale.Language(identifier: to)
        let availability = LanguageAvailability(preferredStrategy: strategy)
        switch await availability.status(from: source, to: target) {
        case .installed: return
        case .unsupported: throw NoPair()
        default: break
        }
        stage = .starting("Скачай языки перевода")
        await withCheckedContinuation { continuation in
            downloaded = continuation
            download = .init(source: source, target: target, preferredStrategy: strategy)
        }
        // Окно можно закрыть раньше, чем закачка закончится.
        for _ in 0..<600 {
            try Task.checkCancellation()
            if await availability.status(from: source, to: target) == .installed { return }
            stage = .starting("Скачиваю перевод")
            try await Task.sleep(for: .seconds(1))
        }
        throw NoLanguages()
    }

    func install(_ session: TranslationSession) async {
        do {
            try await session.prepareTranslation()
            finishDownload()
        } catch {
            guard downloaded != nil else { return }
            stop(reason: NoLanguages().errorDescription)
        }
    }

    private func finishDownload() {
        downloaded?.resume()
        downloaded = nil
        download = nil
    }

    #if DEBUG
    func showDemo() {
        stage = .running
        isSpeech = true
        loudness = 0.7
        delay = 0.9
        lines = [
            Line(id: 1, original: "Today we're going to look at how cells make energy.", translation: "Сегодня мы рассмотрим, как клетки вырабатывают энергию."),
            Line(id: 2, original: "It all starts in the mitochondria.", translation: "Всё начинается в митохондриях."),
        ]
    }
    #endif
}
