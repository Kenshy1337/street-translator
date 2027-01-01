import AVFoundation

/// Откуда идёт речь.
enum SoundSource {
    case around // люди рядом, через микрофон
    case phone  // видео и подкасты внутри телефона
}

/// Одна линия перевода: речь из одного источника → свой сеанс Gemini → свой голос.
/// Линии независимы, поэтому видео не заглушает человека, который к тебе обратился.
final class SpeechChannel {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: GeminiProtocol.inputRate, channels: 1, interleaved: false)!
    private static let voiceFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: GeminiProtocol.outputRate, channels: 1, interleaved: false)!
    private static let chunkSize = 1600 // 100 мс при 16 кГц

    let source: SoundSource
    var onUpdate: (() -> Void)?
    var onLatency: ((LatencyMeter) -> Void)?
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
    private let detector: SpeechDetector
    private let player = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch() // ускоряет речь, не меняя высоту голоса
    private var gate = SpeechGate()
    private var loudness = LoudnessTracker()
    private var latency = LatencyMeter()
    private var samples: [Float] = []
    private var confidence = 0.0
    private var backlog: TimeInterval = 0
    private var lastVoice: TimeInterval = -.infinity

    init(source: SoundSource, client: GeminiClient, queue: DispatchQueue) throws {
        self.source = source
        self.client = client
        self.queue = queue
        detector = try SpeechDetector(format: Self.format)

        detector.onConfidence = { [weak self] value in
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
            case .translation(let text): self.onTranslation?(text)
            case .audio(let pcm): self.queue.async { self.play(pcm) }
            }
        }
    }

    func attach(to engine: AVAudioEngine) {
        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: Self.voiceFormat)
        engine.connect(timePitch, to: engine.mainMixerNode, format: Self.voiceFormat)
    }

    /// После запуска или перезапуска движка.
    func resume() { player.play() }

    func connect() { client.connect() }

    func stop() {
        client.stop()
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

    private func play(_ pcm: Data) {
        var voice = PCM.decodeInt16(pcm)
        guard !voice.isEmpty, player.engine?.isRunning == true,
              let buffer = AVAudioPCMBuffer(pcmFormat: Self.voiceFormat, frameCapacity: AVAudioFrameCount(voice.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let duration = Double(voice.count) / GeminiProtocol.outputRate
        cost.received(duration)

        // Вместе с речью модель присылает и паузы.
        if PCM.levelDb(voice) > -50 {
            lastVoice = now
            latency.audioArrived(at: now)
            onLatency?(latency)
        } else if backlog > 0.3 {
            return // отстаём: паузу можно не проигрывать
        }

        // Людей рядом переводим так же громко, как они говорят; видео — ровно.
        // Громкость вшиваем в сам фрагмент: у разных фраз в очереди она разная.
        let gain = (source == .around ? loudness.gain(at: now) : 1) * volume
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
}
