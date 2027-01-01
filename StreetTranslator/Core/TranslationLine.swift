import AVFoundation

/// Одна линия перевода: речь из одного источника → свой сеанс Gemini → свой голос.
/// Линии независимы, поэтому видео не заглушает человека, который к тебе обратился.
final class TranslationLine {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: GeminiProtocol.inputRate, channels: 1, interleaved: false)!
    static let voiceFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: GeminiProtocol.outputRate, channels: 1, interleaved: false)!
    private static let chunkSize = 1600 // 100 мс при 16 кГц

    let source: SoundSource
    var onUpdate: (() -> Void)?
    var onTiming: ((LatencyMeter, DeliveryMeter) -> Void)?
    var onOriginal: ((String) -> Void)?
    var onTranslation: ((String) -> Void)?
    var onFatal: ((String) -> Void)?

    // Читать и менять только на `queue`.
    private(set) var levelDb = PCM.silenceDb
    private(set) var cost = CostMeter()
    var isSpeech: Bool { gate.isOpen }
    var volume: Float = 1
    var minLevelDb: Float {
        get { gate.minLevelDb }
        set { gate.minLevelDb = newValue }
    }

    private let queue: DispatchQueue
    private let client: GeminiClient
    private let detector: SpeechDetecting
    /// Голос iPhone вместо голоса Gemini: звучит сразу, как пришёл текст.
    private let systemVoice: SystemVoice?
    private var player = AVAudioPlayerNode()
    private var timePitch = AVAudioUnitTimePitch() // ускоряет речь, не меняя высоту голоса
    private var gate = SpeechGate()
    private var loudness = LoudnessTracker()
    private var latency = LatencyMeter()
    private var delivery = DeliveryMeter()
    private var trimmer = PauseTrimmer()
    private var cutter = PhraseCutter()
    private var textVersion = 0
    private var samples: [Float] = []
    private var confidence = 0.0
    private var backlog: TimeInterval = 0
    private var generation = 0 // очередь старого движка не должна влиять на новую
    private var lastVoice: TimeInterval = -.infinity

    init(source: SoundSource, client: GeminiClient, queue: DispatchQueue,
         detector: SpeechDetecting? = nil, systemVoice: SystemVoice? = nil) throws {
        self.source = source
        self.client = client
        self.queue = queue
        self.detector = try detector ?? SpeechDetector(format: Self.format)
        self.systemVoice = systemVoice

        self.detector.onConfidence = { [weak self] value in
            guard let self else { return }
            self.queue.async { self.confidence = value }
        }
        client.onSent = { [weak self] bytes in
            guard let self else { return }
            self.queue.async { self.cost.sent(Double(bytes / 2) / GeminiProtocol.inputRate) }
        }
        client.onFatal = { [weak self] reason in self?.onFatal?(reason) }
        client.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .ready: break
            case .original(let text): self.onOriginal?(text)
            case .translation(let text):
                self.onTranslation?(text)
                self.queue.async { self.handle(text: text) }
            case .audio(let pcm): self.queue.async { self.handle(audio: pcm) }
            }
        }
        systemVoice?.onSamples = { [weak self] samples in
            guard let self else { return }
            self.queue.async { self.play(samples) }
        }
    }

    /// Подключает линию к движку. Узлы каждый раз новые: при смене наушников движок пересоздаётся.
    func attach(to engine: AVAudioEngine) {
        player = AVAudioPlayerNode()
        timePitch = AVAudioUnitTimePitch()
        generation += 1
        backlog = 0
        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: Self.voiceFormat)
        engine.connect(timePitch, to: engine.mainMixerNode, format: Self.voiceFormat)
    }

    /// После запуска движка.
    func resume() { player.play() }

    func connect() { client.connect() }

    func stop() {
        client.stop()
        systemVoice?.stop()
        generation += 1
        player.stop()
    }

    // MARK: - Речь

    /// Принимает звук в `format` с любого потока.
    func receive(_ buffer: AVAudioPCMBuffer) {
        queue.async { self.handle(buffer) }
    }

    private func handle(_ buffer: AVAudioPCMBuffer) {
        detector.analyze(buffer)
        guard let channel = buffer.floatChannelData?[0] else { return }
        samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))

        while samples.count >= Self.chunkSize {
            let chunk = Array(samples.prefix(Self.chunkSize))
            samples.removeFirst(Self.chunkSize)
            handle(chunk: chunk)
        }
    }

    private func handle(chunk: [Float]) {
        let now = ProcessInfo.processInfo.systemUptime
        let wasOpen = gate.isOpen
        levelDb = PCM.levelDb(chunk)
        let toSend = gate.process(PCM.encodeInt16(chunk), confidence: confidence, levelDb: levelDb,
                                  isTranslating: backlog > 0.1 || now - lastVoice < 1.5)
        if gate.isOpen, confidence >= gate.keepConfidence { loudness.add(levelDb: levelDb, at: now) }
        if !wasOpen, gate.isOpen { latency.speechStarted(at: now) }
        if !toSend.isEmpty { client.send(toSend) }
        cost.listened(0.1)
        onUpdate?()
    }

    // MARK: - Перевод

    private func handle(text: String) {
        let now = ProcessInfo.processInfo.systemUptime
        delivery.textArrived(at: now)
        lastVoice = now
        guard let systemVoice else { return }
        cutter.add(text).forEach(systemVoice.speak)
        // Фраза кончилась без точки: произносим остаток, не дожидаясь следующей.
        textVersion += 1
        let version = textVersion
        queue.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.textVersion == version, let rest = self.cutter.flush() else { return }
            systemVoice.speak(rest)
        }
    }

    private func handle(audio pcm: Data) {
        let voice = PCM.decodeInt16(pcm)
        cost.received(Double(voice.count) / GeminiProtocol.outputRate)
        // Gemini продолжает говорить, даже если мы слушаем голос iPhone.
        if PCM.levelDb(voice) > -50 { lastVoice = ProcessInfo.processInfo.systemUptime }
        if systemVoice == nil { play(voice) }
    }

    private func play(_ samples: [Float]) {
        guard player.engine?.isRunning == true else { return }
        let trimmed = trimmer.process(samples, isIdle: backlog < 0.02)
        guard !trimmed.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: Self.voiceFormat, frameCapacity: AVAudioFrameCount(trimmed.count)),
              let channel = buffer.floatChannelData?[0] else { return }

        let now = ProcessInfo.processInfo.systemUptime
        latency.audioArrived(at: now)
        delivery.voiceArrived(at: now, queued: backlog)
        onTiming?(latency, delivery)

        // Людей рядом переводим так же громко, как они говорят; видео — чуть громче оригинала.
        // Громкость вшиваем в сам фрагмент: у разных фраз в очереди она разная.
        let gain = (source == .around ? loudness.gain(at: now) : 1.4) * volume
        for (i, sample) in PCM.amplify(trimmed, by: gain).enumerated() { channel[i] = sample }
        buffer.frameLength = AVAudioFrameCount(trimmed.count)

        let duration = Double(trimmed.count) / GeminiProtocol.outputRate
        let current = generation
        backlog += duration
        timePitch.rate = PlaybackPacer.rate(backlog: backlog)
        player.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.queue.async {
                guard self.generation == current else { return }
                self.backlog = max(0, self.backlog - duration)
                self.timePitch.rate = PlaybackPacer.rate(backlog: self.backlog)
            }
        }
    }
}
