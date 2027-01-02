import AVFoundation

/// Одна линия перевода: речь из одного источника → сеансы Gemini → голоса.
/// Линии независимы, поэтому видео не заглушает человека, который к тебе обратился.
///
/// Сеанс один или два. Два — чтобы женщины звучали женским голосом, а мужчины мужским: см. `Duet`.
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
    private let clients: [GeminiClient]
    private let output: VoiceOutput
    private let detector: SpeechDetecting
    /// Голос iPhone вместо голоса Gemini: звучит сразу, как пришёл текст.
    private let systemVoice: SystemVoice?
    private let log: SessionLog?
    private var gate = SpeechGate()
    /// Только когда сеансов два.
    private var duet: Duet?
    private var tracker = SpeakerTracker()
    private var guards: [LanguageGuard]
    private var dead: Set<Int> = []
    private var lastVoice: TimeInterval = -.infinity
    private var sentChunks = 0
    /// Заговорил другой: следующую фразу оригинала покажем с новой строки.
    private var breaksOriginal = false
    private var originalEnds = true
    private var loudness = LoudnessTracker()
    private var latency = LatencyMeter()
    private var delivery = DeliveryMeter()
    private var cutter = PhraseCutter()
    private var textVersion = 0
    private var chunkCount = 0
    private var language = ""
    private var samples: [Float] = []
    private var confidence = 0.0

    /// Один клиент — один голос на всех. Два — первый для женщин, второй для мужчин.
    init(source: SoundSource, clients: [GeminiClient], targetLanguage: String = "ru", queue: DispatchQueue,
         detector: SpeechDetecting? = nil, systemVoice: SystemVoice? = nil, log: SessionLog? = nil) throws {
        precondition(clients.count == 1 || clients.count == 2)
        self.source = source
        self.queue = queue
        self.detector = try detector ?? SpeechDetector(format: Self.format)
        self.systemVoice = systemVoice
        self.log = log
        self.clients = clients
        output = VoiceOutput(queue: queue)
        duet = clients.count == 2 ? Duet() : nil
        guards = clients.map { _ in LanguageGuard(target: targetLanguage) }

        self.detector.onConfidence = { [weak self] value in
            guard let self else { return }
            self.queue.async { self.confidence = value }
        }
        for (index, client) in clients.enumerated() { listen(to: client, index) }
        systemVoice?.onSamples = { [weak self] samples in
            guard let self else { return }
            self.queue.async { self.play(samples) }
        }
        output.gain = { [weak self] in
            guard let self else { return 1 }
            // Людей рядом переводим так же громко, как они говорят; видео — чуть громче оригинала.
            return (self.source == .around ? self.loudness.gain(at: ProcessInfo.processInfo.systemUptime) : 1.2) * self.volume
        }
        output.onPlayed = { [weak self] in
            guard let self else { return }
            self.log?.audio(self.source, .played, $0)
        }
    }

    private func listen(to client: GeminiClient, _ index: Int) {
        client.onSent = { [weak self] bytes in
            guard let self else { return }
            self.queue.async { self.cost.sent(Double(bytes / 2) / GeminiProtocol.inputRate) }
        }
        client.onLog = { [weak self] in self?.note($0, index) }
        client.onStart = { [weak self] chunk in
            guard let self, let speaker = Speaker(rawValue: index) else { return }
            self.queue.async { if let output = self.duet?.started(speaker, at: Double(chunk) * 0.1) { self.take(output) } }
        }
        client.onFatal = { [weak self] reason in
            guard let self else { return }
            self.queue.async { self.lost(index, reason) }
        }
        client.onEvent = { [weak self] event in
            guard let self else { return }
            self.queue.async { self.handle(event, index) }
        }
    }

    /// Подключает линию к движку.
    func attach(to engine: AVAudioEngine) {
        note("движок собран")
        output.attach(to: engine)
    }

    /// После запуска движка.
    func resume() { output.resume() }

    func connect() { clients.forEach { $0.connect() } }

    func stop() {
        clients.forEach { $0.stop() }
        systemVoice?.stop()
        output.stop()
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
                                  isTranslating: output.speaking > 0.1 || now - lastVoice < 1.5)
        if gate.isOpen, confidence >= gate.keepConfidence { loudness.add(levelDb: levelDb, at: now) }
        if !wasOpen, gate.isOpen { latency.speechStarted(at: now) }
        if let log {
            log.audio(source, .input, chunk)
            chunkCount += 1
            if wasOpen != gate.isOpen { note(gate.isOpen ? "речь началась" : "речь закончилась") }
            if chunkCount % 10 == 0 { note(String(format: "вход %.0f дБ, похоже на речь %.0f%%", levelDb, confidence * 100)) }
        }
        send(toSend)
        cost.listened(0.1)
        onUpdate?()
    }

    private func send(_ chunks: [Data]) {
        guard !chunks.isEmpty else { return }
        for chunk in chunks where duet != nil {
            if let turn = tracker.process(PCM.decodeInt16(chunk), at: Double(sentChunks) * 0.1) {
                note("говорит \(turn.speaker.label)")
                breaksOriginal = true
                if let output = duet?.turn(turn) { take(output) }
            }
            sentChunks += 1
        }
        clients.forEach { $0.send(chunks) }
    }

    /// Google не дал второй сеанс (на бесплатном ключе их мало): дальше переводим всё одним.
    private func lost(_ index: Int, _ reason: String) {
        dead.insert(index)
        note("сеанс недоступен: \(reason)", index)
        if dead.count == clients.count { onFatal?(reason) }
        if let speaker = Speaker(rawValue: index), let output = duet?.lost(speaker) { take(output) }
    }

    // MARK: - Перевод

    private func handle(_ event: GeminiProtocol.ServerEvent, _ index: Int) {
        let speaker = Speaker(rawValue: index) ?? .woman
        switch event {
        case .ready: note("Gemini готов", index)
        case .language(let code):
            guard code != language else { return }
            language = code
            note("язык речи: \(code)", index)
        case .original(let text):
            note("ОРИГИНАЛ: \(text)", index)
            duet?.original(text, speaker)
            // Слышат оба одно и то же, показываем одного.
            if index == (dead.contains(0) ? 1 : 0) { showOriginal(text) }
        case .translation(let text):
            note("ПЕРЕВОД: \(text)", index)
            lastVoice = ProcessInfo.processInfo.systemUptime
            if guards[index].isWrong(after: text) {
                note("перевод не на том языке", index)
                clients[index].restart()
            }
            if let output = duet?.translation(text, speaker) { take(output) } else { show(text) }
        case .audio(let pcm): handle(audio: pcm, index)
        }
    }

    private func showOriginal(_ text: String) {
        var text = text
        if breaksOriginal {
            // Новая строка — с начала фразы, а не посреди неё.
            if originalEnds {
                text = "\n" + text.drop { $0 == " " }
                breaksOriginal = false
            } else if let stop = text.firstIndex(where: { ".!?…。！？।".contains($0) }), text.index(after: stop) < text.endIndex {
                let next = text.index(after: stop)
                text = text[..<next] + "\n" + text[next...].drop { $0 == " " }
                breaksOriginal = false
            }
        }
        originalEnds = text.last.map { ".!?…。！？।".contains($0) } ?? originalEnds
        onOriginal?(text)
    }

    private func take(_ output: Duet.Output) {
        show(output.text)
        if !output.samples.isEmpty, systemVoice == nil { play(output.samples) }
    }

    private func show(_ text: String) {
        guard !text.isEmpty else { return }
        delivery.textArrived(at: ProcessInfo.processInfo.systemUptime)
        onTranslation?(text)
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

    private func handle(audio pcm: Data, _ index: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        let samples = PCM.decodeInt16(pcm), speaker = Speaker(rawValue: index) ?? .woman
        cost.received(Double(samples.count) / GeminiProtocol.outputRate)
        // Gemini продолжает говорить, даже если мы слушаем голос iPhone.
        let level = PCM.levelDb(samples)
        if level > -50 { lastVoice = now }
        if let log {
            log.audio(source, duet == nil ? .gemini : speaker == .woman ? .geminiWoman : .geminiMan, samples)
            if level > -50 { note(String(format: "звук Gemini %d мс, %.0f дБ, в очереди %.2f с", samples.count / 24, level, output.remaining), index) }
        }
        let before = duet?.onAir
        if let output = duet?.audio(samples, speaker) { take(output) } else if systemVoice == nil { play(samples) }
        if let after = duet?.onAir, after != before { note("звучит \(after.label)") }
    }

    private func play(_ samples: [Float]) {
        let now = ProcessInfo.processInfo.systemUptime
        let queued = max(output.remaining, output.reserve)
        let before = output.underruns
        guard output.play(samples) else { return }
        if output.underruns > before { note(String(format: "ОБРЫВ звука, запас теперь %.2f с", output.reserve)) }
        latency.audioArrived(at: now)
        delivery.voiceArrived(at: now, queued: queued)
        onTiming?(latency, delivery)
    }

    private func note(_ text: String, _ index: Int? = nil) {
        let who = clients.count == 2 ? index.flatMap(Speaker.init).map { "[\($0.label)] " } ?? "" : ""
        log?.event(source, who + text)
    }
}
