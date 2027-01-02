import AVFoundation
import Speech

/// Распознаёт речь на самом устройстве: бесплатно, без сети и без ограничений по времени.
public final class Recognizer {
    public enum Failure: LocalizedError {
        case unavailable, unsupported

        public var errorDescription: String? {
            switch self {
            case .unavailable: "На этом устройстве нет распознавания речи без сети."
            case .unsupported: "Этот язык распознавание не поддерживает."
            }
        }
    }

    public let format: AVAudioFormat
    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let stream: AsyncStream<AnalyzerInput>

    /// Какие языки можно слушать. Китайский и японский пока не берём: там нет пробелов, а фразы режем по словам.
    public static func languages() async -> [String] {
        let codes = await SpeechTranscriber.supportedLocales.compactMap { $0.language.languageCode?.identifier }
        return Set(codes).subtracting(["zh", "yue", "ja"]).sorted()
    }

    /// Скачивает модель языка, если её ещё нет.
    public static func prepare(language: String, onDownload: (Progress) -> Void) async throws -> Recognizer {
        guard SpeechTranscriber.isAvailable else { throw Failure.unavailable }
        let preferred = Locale(identifier: language == "en" ? "en-US" : language)
        var locale = await SpeechTranscriber.supportedLocale(equivalentTo: preferred)
        if locale == nil {
            locale = await SpeechTranscriber.supportedLocales.first { $0.language.languageCode?.identifier == language }
        }
        guard let locale else { throw Failure.unsupported }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                            reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            onDownload(request.progress)
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw Failure.unsupported }
        return Recognizer(transcriber: transcriber, format: format)
    }

    private init(transcriber: SpeechTranscriber, format: AVAudioFormat) {
        self.transcriber = transcriber
        self.format = format
        analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .lingering))
        (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
    }

    /// Звук в `format`, с любого потока.
    public func feed(_ buffer: AVAudioPCMBuffer) { input.yield(AnalyzerInput(buffer: buffer)) }

    /// Работает, пока не отменят задачу или не кончится звук.
    public func run(onResult: @escaping @MainActor (_ text: String, _ isFinal: Bool) -> Void) async throws {
        try await analyzer.prepareToAnalyze(in: format)
        try await analyzer.start(inputSequence: stream)
        for try await result in transcriber.results {
            await onResult(String(result.text.characters), result.isFinal)
        }
    }

    public func finish() async throws {
        input.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
    }

    public func cancel() {
        input.finish()
        let analyzer = analyzer
        Task { await analyzer.cancelAndFinishNow() }
    }
}
