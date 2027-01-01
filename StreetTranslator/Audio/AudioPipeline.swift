import AVFoundation

/// Микрофон iPhone → детектор речи → Gemini → перевод в AirPods с громкостью оригинала.
final class AudioPipeline {
    struct Settings {
        var apiKey: String
        var model: String
        var targetLanguage: String
        var minLevelDb: Float
        var volume: Float
    }

    struct Status {
        var levelDb: Float = PCM.silenceDb
        var isSpeech = false
        var cost = CostMeter()
        var latency = LatencyMeter()
    }

    enum PipelineError: LocalizedError {
        case noHeadphones, noMicrophone

        var errorDescription: String? {
            switch self {
            case .noHeadphones: return "Подключи наушники: через динамик телефон услышит собственный перевод."
            case .noMicrophone: return "Не удалось открыть микрофон."
            }
        }
    }

    // Все колбэки приходят не на главном потоке.
    var onStatus: ((Status) -> Void)?
    var onOriginal: ((String) -> Void)?
    var onTranslation: ((String) -> Void)?
    var onStopped: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch() // ускоряет речь, не меняя высоту голоса
    private let queue = DispatchQueue(label: "audio.pipeline")
    private let client: GeminiClient
    private let chunkSize = 1600 // 100 мс при 16 кГц
    private let micFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: GeminiProtocol.inputRate, channels: 1, interleaved: false)!
    private let voiceFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: GeminiProtocol.outputRate, channels: 1, interleaved: false)!

    // Меняются только на `queue`.
    private var detector: SpeechDetector?
    private var gate = SpeechGate()
    private var loudness = LoudnessTracker()
    private var status = Status()
    private var samples: [Float] = []
    private var confidence = 0.0
    private var volume: Float
    private var backlog: TimeInterval = 0
    private var observers: [NSObjectProtocol] = []

    init(settings: Settings) {
        client = GeminiClient(apiKey: settings.apiKey, model: settings.model, targetLanguage: settings.targetLanguage)
        gate.minLevelDb = settings.minLevelDb
        volume = settings.volume
    }

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        // Только A2DP: звук в AirPods остаётся качественным, а слушает микрофон iPhone.
        // mixWithOthers: музыка из других приложений продолжает играть.
        // Режим measurement отключает автоусиление, иначе тихие и громкие голоса сравнялись бы.
        try session.setCategory(.playAndRecord, mode: .measurement, options: [.allowBluetoothA2DP, .mixWithOthers])
        try session.setActive(true)
        if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try session.setPreferredInput(builtIn)
        }
        guard Self.hasHeadphones(session) else { throw PipelineError.noHeadphones }

        let inputFormat = engine.inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let converter = AVAudioConverter(from: inputFormat, to: micFormat) else {
            throw PipelineError.noMicrophone
        }

        let detector = try SpeechDetector(format: micFormat)
        detector.onConfidence = { [weak self] value in
            guard let self else { return }
            self.queue.async { self.confidence = value }
        }
        queue.sync { self.detector = detector }

        connectClient()

        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: voiceFormat)
        engine.connect(timePitch, to: engine.mainMixerNode, format: voiceFormat)
        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] buffer, _ in
            guard let self, let converted = Self.convert(buffer, with: converter, to: self.micFormat) else { return }
            self.queue.async { self.handle(converted) }
        }
        engine.prepare()
        try engine.start()
        player.play()
        client.connect()
        observeSystem()
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        client.stop()
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func update(minLevelDb: Float, volume: Float) {
        queue.async {
            self.gate.minLevelDb = minLevelDb
            self.volume = volume
        }
    }

    // MARK: - Микрофон

    private func handle(_ buffer: AVAudioPCMBuffer) {
        detector?.analyze(buffer)
        guard let channel = buffer.floatChannelData?[0] else { return }
        samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))

        while samples.count >= chunkSize {
            let chunk = Array(samples.prefix(chunkSize))
            samples.removeFirst(chunkSize)
            handle(chunk: chunk)
        }
    }

    private func handle(chunk: [Float]) {
        let level = PCM.levelDb(chunk)
        let wasOpen = gate.isOpen
        let toSend = gate.process(PCM.encodeInt16(chunk), confidence: confidence, levelDb: level)
        if gate.isOpen, confidence >= gate.keepConfidence {
            loudness.add(levelDb: level, at: ProcessInfo.processInfo.systemUptime)
        }
        if !wasOpen, gate.isOpen { status.latency.speechStarted(at: ProcessInfo.processInfo.systemUptime) }
        if !toSend.isEmpty { client.send(toSend) }

        status.cost.listened(0.1)
        status.levelDb = level
        status.isSpeech = gate.isOpen
        onStatus?(status)
    }

    // MARK: - Перевод

    private func connectClient() {
        client.onSent = { [weak self] bytes in
            guard let self else { return }
            self.queue.async { self.status.cost.sent(Double(bytes / 2) / GeminiProtocol.inputRate) }
        }
        client.onFatal = { [weak self] reason in self?.onStopped?("Gemini: \(reason)") }
        client.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .ready: break
            case .original(let text): self.onOriginal?(text)
            case .translation(let text): self.onTranslation?(text)
            case .audio(let pcm): self.queue.async { self.play(pcm) }
            }
        }
    }

    private func play(_ pcm: Data) {
        var voice = PCM.decodeInt16(pcm)
        guard !voice.isEmpty, engine.isRunning,
              let buffer = AVAudioPCMBuffer(pcmFormat: voiceFormat, frameCapacity: AVAudioFrameCount(voice.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        let duration = Double(voice.count) / GeminiProtocol.outputRate
        status.cost.received(duration)
        status.latency.audioArrived(at: ProcessInfo.processInfo.systemUptime)

        // Громкость вшиваем в сам фрагмент: у разных фраз в очереди она разная.
        let gain = loudness.gain(at: ProcessInfo.processInfo.systemUptime) * volume
        for i in voice.indices { voice[i] = max(-1, min(1, voice[i] * gain)) }
        for i in voice.indices { channel[i] = voice[i] }
        buffer.frameLength = AVAudioFrameCount(voice.count)
        backlog += duration
        timePitch.rate = PlaybackPacer.rate(backlog: backlog)
        player.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.queue.async {
                self.backlog = max(0, self.backlog - duration)
                self.timePitch.rate = PlaybackPacer.rate(backlog: self.backlog)
            }
        }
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
            if !Self.hasHeadphones(AVAudioSession.sharedInstance()) { self?.onStopped?("Наушники отключились.") }
        })
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            guard let self, !self.engine.isRunning else { return }
            self.onStopped?("Сменилось аудиоустройство. Нажми «Старт» ещё раз.")
        })
    }

    private static func hasHeadphones(_ session: AVAudioSession) -> Bool {
        let headphones: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothLE, .headphones, .usbAudio]
        return session.currentRoute.outputs.contains { headphones.contains($0.portType) }
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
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
