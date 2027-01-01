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
    }

    struct Status {
        var sources: Set<SoundSource> = []
        var levelDb: Float = PCM.silenceDb
        var isSpeech = false
        var cost = CostMeter()
        var latency = LatencyMeter()
    }

    enum PipelineError: LocalizedError {
        case noHeadphones, noMicrophone, nothingToHear

        var errorDescription: String? {
            switch self {
            case .noHeadphones: return "Надень наушники: через динамик телефон услышит собственный перевод."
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

    private let settings: Settings
    private let engine = AVAudioEngine()
    private let capture = PhoneAudioCapture()
    private let queue = DispatchQueue(label: "audio.pipeline")
    private var observers: [NSObjectProtocol] = []
    private var isStopped = false
    private var usesMicrophone = false

    // Меняются только на `queue`.
    private var channels: [SoundSource: SpeechChannel] = [:]
    private var status = Status()

    init(settings: Settings) { self.settings = settings }

    @MainActor
    func start() async throws {
        // Окно захвата показываем первым: от ответа зависит, как настроить звук.
        // Отказ — не ошибка, тогда слушаем только людей рядом.
        var hasPhone = false
        if settings.includesPhone {
            hasPhone = (try? await capture.choose()) != nil
        }
        guard !isStopped else { throw CancellationError() }

        try configureSession(hasPhone: hasPhone)
        if usesMicrophone { try add(.around) }
        if hasPhone { try add(.phone) }
        if usesMicrophone { try installMicrophone() }

        engine.prepare()
        try engine.start()
        let active = queue.sync { Array(channels.values) }
        active.forEach { $0.resume() }
        observeSystem()

        // Движок уже играет тишину: благодаря этому iOS не усыпит нас, когда откроется другое приложение.
        if hasPhone {
            listenToPhone()
            do {
                try await capture.start()
            } catch {
                guard usesMicrophone, !isStopped else { throw error }
                remove(.phone)
            }
        }
        guard !isStopped else { throw CancellationError() }
        active.forEach { $0.connect() }
    }

    @MainActor
    func stop() {
        isStopped = true
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        capture.stop()
        if usesMicrophone { engine.inputNode.removeTap(onBus: 0) }
        queue.sync { Array(channels.values) }.forEach { $0.stop() }
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func update(minLevelDb: Float, volume: Float) {
        queue.async {
            self.channels[.around]?.minLevelDb = minLevelDb
            self.channels.values.forEach { $0.volume = volume }
        }
    }

    // MARK: - Настройка звука

    private func configureSession(hasPhone: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        // mixWithOthers: музыка и видео из других приложений продолжают играть.
        // duckOthers: то же самое, но тише.
        let others: AVAudioSession.CategoryOptions = hasPhone && settings.ducksOriginal ? .duckOthers : .mixWithOthers

        if settings.canUseMicrophone {
            // Только A2DP: звук в AirPods остаётся качественным, а слушает микрофон iPhone.
            // Режим measurement отключает автоусиление, иначе тихие и громкие голоса сравнялись бы.
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.allowBluetoothA2DP, others])
            try session.setActive(true)
            if Self.hasHeadphones(session) {
                if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                    try session.setPreferredInput(builtIn)
                }
                usesMicrophone = true
                return
            }
        }
        // Без наушников микрофон слышал бы динамик, поэтому остаётся только звук телефона.
        guard hasPhone else { throw settings.canUseMicrophone ? PipelineError.noHeadphones : PipelineError.nothingToHear }
        try session.setCategory(.playback, mode: .default, options: others)
        try session.setActive(true)
    }

    private func add(_ source: SoundSource) throws {
        let client = GeminiClient(apiKey: settings.apiKey, model: settings.model, targetLanguage: settings.targetLanguage)
        let channel = try SpeechChannel(source: source, client: client, queue: queue)
        channel.onUpdate = { [weak self] in self?.publish() }
        channel.onLatency = { [weak self] in self?.status.latency = $0 }
        channel.onOriginal = { [weak self] in self?.onOriginal?($0) }
        channel.onTranslation = { [weak self] in self?.onTranslation?($0) }
        channel.onFatal = { [weak self] in self?.onStopped?("Gemini: \($0)") }
        channel.attach(to: engine)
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
              let converter = AVAudioConverter(from: inputFormat, to: SpeechChannel.format) else {
            throw PipelineError.noMicrophone
        }
        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { buffer, _ in
            if let converted = Self.convert(buffer, with: converter) { channel.receive(converted) }
        }
    }

    private func listenToPhone() {
        guard let channel = queue.sync(execute: { channels[.phone] }) else { return }
        var converter: AVAudioConverter? // живёт на очереди захвата
        capture.onBuffer = { buffer in
            if converter?.inputFormat != buffer.format {
                converter = AVAudioConverter(from: buffer.format, to: SpeechChannel.format)
                converter?.downmix = true
            }
            if let converter, let converted = Self.convert(buffer, with: converter) { channel.receive(converted) }
        }
        // Человек остановил захват через системный значок: продолжаем слушать людей, если можем.
        capture.onStopped = { [weak self] in
            DispatchQueue.main.async {
                guard let self, !self.isStopped else { return }
                if self.usesMicrophone { self.remove(.phone) } else { self.onStopped?("Захват звука остановлен.") }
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
            guard let self, self.usesMicrophone, !Self.hasHeadphones(AVAudioSession.sharedInstance()) else { return }
            self.onStopped?("Наушники отключились.")
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.recover()
        })
    }

    /// Другое приложение сменило настройки звука (например, открылся YouTube), и iOS остановила движок.
    private func recover() {
        guard !isStopped, !engine.isRunning else { return }
        do {
            if usesMicrophone {
                engine.inputNode.removeTap(onBus: 0)
                try installMicrophone()
            }
            engine.prepare()
            try engine.start()
            queue.sync { Array(channels.values) }.forEach { $0.resume() }
        } catch {
            onStopped?("Сменилось аудиоустройство. Запусти перевод ещё раз.")
        }
    }

    private static func hasHeadphones(_ session: AVAudioSession) -> Bool {
        let headphones: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothLE, .headphones, .usbAudio]
        return session.currentRoute.outputs.contains { headphones.contains($0.portType) }
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let ratio = SpeechChannel.format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: SpeechChannel.format, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }
}
