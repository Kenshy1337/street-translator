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
    private let log: SessionLog?
    private var gate = SpeechGate()
    private var loudness = LoudnessTracker()
    private var latency = LatencyMeter()
    private var delivery = DeliveryMeter()
    private var trimmer = PauseTrimmer()
    private var cutter = PhraseCutter()
    private var textVersion = 0
    private var compressor = TimeCompressor()
    private var jitter = JitterBuffer()
    private var limiter = Limiter()
    private var audioVersion = 0
    private var chunkCount = 0
    private var language = ""
    private var samples: [Float] = []
    private var confidence = 0.0
    private var backlog: TimeInterval = 0
    private var generation = 0 // очередь старого движка не должна влиять на новую
    private var lastVoice: TimeInterval = -.infinity

    init(source: SoundSource, client: GeminiClient, queue: DispatchQueue,
         detector: SpeechDetecting? = nil, systemVoice: SystemVoice? = nil, log: SessionLog? = nil) throws {
        self.source = source
        self.client = client
        self.queue = queue
        self.detector = try detector ?? SpeechDetector(format: Self.format)
        self.systemVoice = systemVoice
        self.log = log

        self.detector.onConfidence = { [weak self] value in
            guard let self else { return }
            self.queue.async { self.confidence = value }
        }
        client.onSent = { [weak self] bytes in
            guard let self else { return }
            self.queue.async { self.cost.sent(Double(bytes / 2) / GeminiProtocol.inputRate) }
        }
        client.onLog = { [weak self] in self?.note($0) }
        client.onFatal = { [weak self] reason in self?.onFatal?(reason) }
        client.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .ready: self.note("Gemini готов")
            case .language(let code): self.queue.async {
                guard code != self.language else { return }
                self.language = code
                self.note("язык речи: \(code)")
            }
            case .original(let text):
                self.note("ОРИГИНАЛ: \(text)")
                self.onOriginal?(text)
            case .translation(let text):
                self.note("ПЕРЕВОД: \(text)")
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
        generation += 1
        backlog = 0
        note("движок собран")
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: Self.voiceFormat)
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
        if let log {
            log.audio(source, .input, chunk)
            chunkCount += 1
            if wasOpen != gate.isOpen { note(gate.isOpen ? "речь началась" : "речь закончилась") }
            if chunkCount % 10 == 0 { note(String(format: "вход %.0f дБ, похоже на речь %.0f%%", levelDb, confidence * 100)) }
        }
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
        let level = PCM.levelDb(voice)
        if level > -50 { lastVoice = ProcessInfo.processInfo.systemUptime }
        if let log {
            log.audio(source, .gemini, voice)
            if level > -50 { note(String(format: "звук Gemini %d мс, %.0f дБ, в очереди %.2f с", voice.count / 24, level, backlog)) }
        }
        if systemVoice == nil { play(voice) }
    }

    private func play(_ samples: [Float]) {
        guard player.engine?.isRunning == true else { return }
        let isPlaying = backlog > 0.005
        let trimmed = trimmer.process(samples, isIdle: !isPlaying)
        guard !trimmed.isEmpty else { return }

        let now = ProcessInfo.processInfo.systemUptime
        latency.audioArrived(at: now)
        delivery.voiceArrived(at: now, queued: isPlaying ? backlog : jitter.target)
        onTiming?(latency, delivery)

        let before = jitter.underruns
        let fitted = compressor.process(trimmed, rate: PlaybackPacer.rate(backlog: backlog))
        schedule(jitter.push(fitted, isPlaying: isPlaying, at: now), startsPhrase: !isPlaying)
        if jitter.underruns > before { note(String(format: "ОБРЫВ звука, запас теперь %.2f с", jitter.target)) }

        // Продолжения нет: доигрываем всё, что придержали.
        audioVersion += 1
        let version = audioVersion
        queue.asyncAfter(deadline: .now() + jitter.target + 0.06) { [weak self] in
            guard let self, self.audioVersion == version else { return }
            self.schedule(self.jitter.release() + self.compressor.flush(), startsPhrase: self.backlog <= 0.005, endsPhrase: true)
        }
    }

    private func schedule(_ samples: [Float], startsPhrase: Bool, endsPhrase: Bool = false) {
        guard player.engine?.isRunning == true else { return }
        // Людей рядом переводим так же громко, как они говорят; видео — чуть громче оригинала.
        let now = ProcessInfo.processInfo.systemUptime
        let gain = (source == .around ? loudness.gain(at: now) : 1.2) * volume
        var voice = limiter.process(samples, gain: gain)
        if endsPhrase { voice += limiter.flush(gain: gain) }
        guard !voice.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: Self.voiceFormat, frameCapacity: AVAudioFrameCount(voice.count)) else { return }
        // Три миллисекунды плавного входа и выхода, чтобы не щёлкало.
        let fade = min(72, voice.count / 2)
        for i in 0..<fade {
            let level = Float(i) / Float(fade)
            if startsPhrase { voice[i] *= level }
            if endsPhrase { voice[voice.count - 1 - i] *= level }
        }
        voice.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: voice.count) }
        buffer.frameLength = AVAudioFrameCount(voice.count)
        log?.audio(source, .played, voice)

        let duration = Double(voice.count) / GeminiProtocol.outputRate
        let current = generation
        backlog += duration
        player.scheduleBuffer(buffer, completionCallbackType: .dataRendered) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                guard self.generation == current else { return }
                self.backlog = max(0, self.backlog - duration)
                if self.backlog <= 0.005 { self.jitter.ranDry(at: ProcessInfo.processInfo.systemUptime) }
            }
        }
    }

    private func note(_ text: String) { log?.event(source, text) }
}
