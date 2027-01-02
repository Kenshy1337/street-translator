import AVFoundation

/// Собирает всё вместе: микрофон и звук телефона → линии перевода → наушники.
final class AudioPipeline {
    struct Settings {
        var apiKey: String
        var model: String
        var targetLanguage: String
        var minLevelDb: Float
        var volume: Float
        var canUseMicrophone: Bool
        var includesPhone: Bool
        /// Приглушать видео, пока работает перевод.
        var ducksOriginal: Bool
        /// Голос iPhone вместо голоса Gemini.
        var fastVoice: Bool
        /// Имя голоса Gemini. Пусто — подражать говорящему.
        var voiceName: String
        /// Папка для журнала. nil — журнал выключен.
        var logFolder: URL?
    }

    struct Status {
        var sources: Set<SoundSource> = []
        var levelDb: Float = PCM.silenceDb
        var isSpeech = false
        var cost = CostMeter()
        var latency = LatencyMeter()
        var delivery = DeliveryMeter()
    }

    enum PipelineError: LocalizedError {
        case noHeadphones, noMicrophone, nothingToHear

        var errorDescription: String? {
            switch self {
            case .noHeadphones: return "Чтобы переводить людей рядом, надень наушники. Для видео разреши захват экрана при запуске."
            case .noMicrophone: return "Не удалось открыть микрофон."
            case .nothingToHear: return "Нечего слушать: разреши микрофон в настройках iPhone или захват экрана при запуске."
            }
        }
    }

    // Все колбэки приходят не на главном потоке.
    var onStatus: ((Status) -> Void)?
    var onOriginal: ((String) -> Void)?
    var onTranslation: ((String) -> Void)?
    var onStopped: ((String) -> Void)?

    #if DEBUG
    /// Стресс-тест в симуляторе: там нет ни наушников, ни захвата экрана.
    @MainActor static var simulated: (headphones: Bool, phone: Bool)?
    @MainActor func simulateRouteChange() { checkRoute() }
    @MainActor var isHealthy: Bool { !isStopped && engine.isRunning }
    var activeSources: Set<SoundSource> { queue.sync { Set(channels.keys) } }
    #endif

    private let settings: Settings
    private let log: SessionLog?
    private var engine = AVAudioEngine()
    private let capture = PhoneAudioCapture()
    private let queue = DispatchQueue(label: "audio.pipeline")
    private var observers: [NSObjectProtocol] = []
    private var isStopped = false
    private var usesMicrophone = false
    private var hasPhone = false
    private var routeCheck: DispatchWorkItem?

    // Меняются только на `queue`.
    private var channels: [SoundSource: TranslationLine] = [:]
    private var status = Status()

    init(settings: Settings) {
        self.settings = settings
        log = settings.logFolder.flatMap { try? SessionLog(folder: $0) }
    }

    @MainActor
    func start() async throws {
        // Окно захвата показываем первым: от ответа зависит, как настроить звук.
        // Отказ — не ошибка, тогда слушаем только людей рядом.
        var usesCapture = settings.includesPhone
        #if DEBUG
        if let simulated = Self.simulated {
            hasPhone = simulated.phone
            usesCapture = false
        }
        #endif
        if usesCapture {
            hasPhone = (try? await capture.choose()) != nil
        }
        guard !isStopped else { throw CancellationError() }

        try rebuild()
        observeSystem()

        // Движок уже играет тишину: благодаря этому iOS не усыпит нас, когда откроется другое приложение.
        if hasPhone, usesCapture {
            listenToPhone()
            do {
                try await capture.start()
            } catch {
                guard usesMicrophone, !isStopped else { throw error }
                hasPhone = false
                try rebuild()
            }
        }
        guard !isStopped else { throw CancellationError() }
        queue.sync { Array(channels.values) }.forEach { $0.connect() }
    }

    @MainActor
    func stop() {
        isStopped = true
        routeCheck?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        capture.stop()
        if usesMicrophone { engine.inputNode.removeTap(onBus: 0) }
        queue.sync { Array(channels.values) }.forEach { $0.stop() }
        engine.stop()
        log?.event(nil, "стоп")
        log?.close()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func update(minLevelDb: Float, volume: Float) {
        queue.async {
            self.channels[.around]?.minLevelDb = minLevelDb
            self.channels.values.forEach { $0.volume = volume }
        }
    }

    // MARK: - Настройка звука

    /// Собирает движок под то, что подключено прямо сейчас. Вызывается при запуске
    /// и каждый раз, когда человек снял или надел наушники либо iOS остановила звук.
    @MainActor
    private func rebuild() throws {
        if usesMicrophone { engine.inputNode.removeTap(onBus: 0) }
        engine.stop()
        engine = AVAudioEngine()
        usesMicrophone = false

        let sources = try configureSession()
        let session = AVAudioSession.sharedInstance()
        log?.event(nil, "слушаю: \(sources.map(\.label).joined(separator: ", ")); вход \(session.currentRoute.inputs.map(\.portName)), выход \(session.currentRoute.outputs.map(\.portName)), \(Int(session.sampleRate)) Гц")
        for source in [SoundSource.around, .phone] {
            let exists = queue.sync { channels[source] != nil }
            if sources.contains(source), !exists { try add(source) }
            if !sources.contains(source), exists { remove(source) }
        }
        queue.sync { channels.values.forEach { $0.attach(to: engine) } }
        if sources.contains(.around) {
            try installMicrophone()
            usesMicrophone = true
        }
        engine.prepare()
        try engine.start()
        queue.sync { channels.values.forEach { $0.resume() } }
    }

    @MainActor
    private func configureSession() throws -> Set<SoundSource> {
        let session = AVAudioSession.sharedInstance()
        // mixWithOthers: музыка и видео из других приложений продолжают играть.
        // duckOthers: то же самое, но тише, чтобы перевод был громче оригинала.
        let others: AVAudioSession.CategoryOptions = hasPhone && settings.ducksOriginal ? .duckOthers : .mixWithOthers

        // Сначала только воспроизведение: так iOS честно показывает, подключены ли наушники.
        try session.setCategory(.playback, mode: .default, options: others)
        try session.setActive(true)
        let sources = plan(headphones: Self.hasHeadphones(session))
        guard !sources.isEmpty else { throw settings.canUseMicrophone ? PipelineError.noHeadphones : PipelineError.nothingToHear }
        guard sources.contains(.around) else { return sources }

        // Только A2DP: звук в AirPods остаётся качественным, а слушает микрофон iPhone.
        // Режим measurement отключает автоусиление, иначе тихие и громкие голоса сравнялись бы.
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.allowBluetoothA2DP, others])
        try session.setActive(true)
        if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try? session.setPreferredInput(builtIn)
        }
        return sources
    }

    private func plan(headphones: Bool) -> Set<SoundSource> {
        SourcePlan.sources(headphones: headphones, microphone: settings.canUseMicrophone, phone: hasPhone)
    }

    private func add(_ source: SoundSource) throws {
        let client = GeminiClient(apiKey: settings.apiKey, model: settings.model, targetLanguage: settings.targetLanguage,
                                  voice: settings.voiceName.isEmpty ? nil : settings.voiceName)
        let voice = settings.fastVoice ? SystemVoice(language: settings.targetLanguage) : nil
        let channel = try TranslationLine(source: source, client: client, queue: queue, systemVoice: voice, log: log)
        channel.onUpdate = { [weak self] in self?.publish() }
        channel.onTiming = { [weak self] in
            self?.status.latency = $0
            self?.status.delivery = $1
        }
        channel.onOriginal = { [weak self] in self?.onOriginal?($0) }
        channel.onTranslation = { [weak self] in self?.onTranslation?($0) }
        channel.onFatal = { [weak self] in self?.onStopped?("Gemini: \($0)") }
        queue.sync {
            channel.volume = settings.volume
            // Порог «далёких голосов» имеет смысл только для людей вокруг.
            channel.minLevelDb = source == .around ? settings.minLevelDb : -75
            channels[source] = channel
            status.sources.insert(source)
        }
    }

    private func remove(_ source: SoundSource) {
        let channel = queue.sync {
            status.sources.remove(source)
            return channels.removeValue(forKey: source)
        }
        channel?.stop()
    }

    private func installMicrophone() throws {
        let inputFormat = engine.inputNode.outputFormat(forBus: 0)
        guard let channel = queue.sync(execute: { channels[.around] }),
              inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let converter = AVAudioConverter(from: inputFormat, to: TranslationLine.format) else {
            throw PipelineError.noMicrophone
        }
        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { buffer, _ in
            if let converted = converter.convertWhole(buffer) { channel.receive(converted) }
        }
    }

    @MainActor
    private func listenToPhone() {
        guard let channel = queue.sync(execute: { channels[.phone] }) else { return }
        var converter: AVAudioConverter? // живёт на очереди захвата
        capture.onBuffer = { buffer in
            if converter?.inputFormat != buffer.format {
                converter = AVAudioConverter(from: buffer.format, to: TranslationLine.format)
                converter?.downmix = true
            }
            if let converted = converter?.convertWhole(buffer) { channel.receive(converted) }
        }
        // Человек остановил захват через системный значок: продолжаем слушать людей, если можем.
        capture.onStopped = { [weak self] in
            self?.onMain {
                $0.hasPhone = false
                $0.adapt(otherwise: "Захват звука остановлен.")
            }
        }
    }

    private func publish() {
        status.levelDb = channels.values.map(\.levelDb).max() ?? PCM.silenceDb
        status.isSpeech = channels.values.contains(where: \.isSpeech)
        status.cost = channels.values.reduce(into: CostMeter()) { $0.add($1.cost) }
        onStatus?(status)
    }

    // MARK: - Система

    private func observeSystem() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            self?.onStopped?("Звук забрало другое приложение или звонок.")
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.onMain { $0.checkRoute() }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] note in
            // Другое приложение сменило настройки звука (например, открылся YouTube), и iOS остановила движок.
            self?.onMain {
                guard note.object as? AVAudioEngine === $0.engine, !$0.engine.isRunning else { return }
                $0.adapt(otherwise: "Сменилось аудиоустройство. Запусти перевод ещё раз.")
            }
        })
    }

    /// Человек снял или надел наушники. iOS шлёт несколько событий подряд, ждём, пока всё уляжется.
    @MainActor
    private func checkRoute() {
        routeCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isStopped else { return }
                let current = self.queue.sync { Set(self.channels.keys) }
                if self.plan(headphones: Self.hasHeadphones(AVAudioSession.sharedInstance())) != current {
                    self.adapt(otherwise: "Наушники отключились.")
                }
            }
        }
        routeCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: check)
    }

    /// Продолжаем с тем, что осталось. Если слушать больше нечего, останавливаемся с объяснением.
    @MainActor
    private func adapt(otherwise reason: String) {
        guard !isStopped else { return }
        do {
            try rebuild()
            queue.sync { Array(channels.values) }.forEach { $0.connect() }
        } catch {
            onStopped?(reason)
        }
    }

    private func onMain(_ action: @escaping @MainActor (AudioPipeline) -> Void) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isStopped else { return }
                action(self)
            }
        }
    }

    @MainActor
    private static func hasHeadphones(_ session: AVAudioSession) -> Bool {
        #if DEBUG
        if let simulated { return simulated.headphones }
        #endif
        let headphones: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothLE, .headphones, .usbAudio]
        return session.currentRoute.outputs.contains { headphones.contains($0.portType) }
    }
}
