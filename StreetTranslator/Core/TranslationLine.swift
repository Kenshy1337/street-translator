import AVFoundation

/// Одна линия перевода: речь из одного источника → сеансы Gemini → голоса.
/// Линии независимы, поэтому видео не заглушает человека, который к тебе обратился.
///
/// Сеанс один или два. Два — отдельно для женщин и мужчин: Gemini подражает тому, кого услышал
/// первым, и не меняет голос, а ещё не знает, в каком роде переводить «я».
final class TranslationLine {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: GeminiProtocol.inputRate, channels: 1, interleaved: false)!
    static let voiceFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: GeminiProtocol.outputRate, channels: 1, interleaved: false)!
    private static let chunkSize = 1600 // 100 мс при 16 кГц

    /// Сеанс Gemini и всё, что он сказал.
    private final class Voice {
        let client: GeminiClient
        let output: VoiceOutput
        let track: SessionLog.Track
        var lastVoice: TimeInterval = -.infinity
        var turnEnd: TimeInterval = -.infinity
        /// Сколько тихих кусочков послали после того, как заговорил другой. nil — досылать нечего.
        var tail: Int?
        // Ждёт, пока договорит другой голос.
        var waiting: [[Float]] = []
        var waitingText = ""
        var waitingSince: TimeInterval?

        init(client: GeminiClient, output: VoiceOutput, track: SessionLog.Track) {
            self.client = client
            self.output = output
            self.track = track
        }

        func isTranslating(at now: TimeInterval) -> Bool { output.backlog > 0.1 || now - lastVoice < 1.5 }
    }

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
    private let voices: [Voice]
    private let detector: SpeechDetecting
    /// Голос iPhone вместо голоса Gemini: звучит сразу, как пришёл текст.
    private let systemVoice: SystemVoice?
    private let log: SessionLog?
    private var gate = SpeechGate()
    private var router = SpeakerRouter()
    private var loudness = LoudnessTracker()
    private var latency = LatencyMeter()
    private var delivery = DeliveryMeter()
    private var cutter = PhraseCutter()
    private var textVersion = 0
    private var chunkCount = 0
    private var language = ""
    private var samples: [Float] = []
    private var confidence = 0.0
    private var listening = 0      // чей сеанс сейчас получает речь
    private var floor = 0          // чей голос сейчас звучит
    private var originalFrom: Int?
    private var translationFrom: Int?

    /// Один клиент — один голос на всех. Два — первый для женщин, второй для мужчин.
    init(source: SoundSource, clients: [GeminiClient], queue: DispatchQueue,
         detector: SpeechDetecting? = nil, systemVoice: SystemVoice? = nil, log: SessionLog? = nil) throws {
        precondition(clients.count == 1 || clients.count == 2)
        self.source = source
        self.queue = queue
        self.detector = try detector ?? SpeechDetector(format: Self.format)
        self.systemVoice = systemVoice
        self.log = log
        voices = clients.enumerated().map { index, client in
            Voice(client: client, output: VoiceOutput(queue: queue),
                  track: clients.count == 1 ? .gemini : index == 0 ? .geminiWoman : .geminiMan)
        }

        self.detector.onConfidence = { [weak self] value in
            guard let self else { return }
            self.queue.async { self.confidence = value }
        }
        for (index, voice) in voices.enumerated() { listen(to: voice, index) }
        systemVoice?.onSamples = { [weak self] samples in
            guard let self else { return }
            self.queue.async { self.play(samples, self.voices[0]) }
        }
    }

    private func listen(to voice: Voice, _ index: Int) {
        voice.output.gain = { [weak self] in
            guard let self else { return 1 }
            // Людей рядом переводим так же громко, как они говорят; видео — чуть громче оригинала.
            return (self.source == .around ? self.loudness.gain(at: ProcessInfo.processInfo.systemUptime) : 1.2) * self.volume
        }
        voice.output.onPlayed = { [weak self] in
            guard let self else { return }
            self.log?.audio(self.source, .played, $0)
        }
        voice.client.onSent = { [weak self] bytes in
            guard let self else { return }
            self.queue.async { self.cost.sent(Double(bytes / 2) / GeminiProtocol.inputRate) }
        }
        voice.client.onLog = { [weak self] in self?.note($0, index) }
        voice.client.onFatal = { [weak self] reason in self?.onFatal?(reason) }
        voice.client.onEvent = { [weak self] event in
            guard let self else { return }
            self.queue.async { self.handle(event, index) }
        }
    }

    /// Подключает линию к движку.
    func attach(to engine: AVAudioEngine) {
        note("движок собран")
        voices.forEach { $0.output.attach(to: engine) }
    }

    /// После запуска движка.
    func resume() { voices.forEach { $0.output.resume() } }

    func connect() { voices.forEach { $0.client.connect() } }

    func stop() {
        voices.forEach { $0.client.stop() }
        systemVoice?.stop()
        voices.forEach { $0.output.stop() }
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
                                  isTranslating: voices[listening].isTranslating(at: now))
        if gate.isOpen, confidence >= gate.keepConfidence { loudness.add(levelDb: levelDb, at: now) }
        if !wasOpen, gate.isOpen { latency.speechStarted(at: now) }
        if let log {
            log.audio(source, .input, chunk)
            chunkCount += 1
            if wasOpen != gate.isOpen { note(gate.isOpen ? "речь началась" : "речь закончилась") }
            if chunkCount % 10 == 0 { note(String(format: "вход %.0f дБ, похоже на речь %.0f%%", levelDb, confidence * 100)) }
        }
        send(toSend, wasOpen: wasOpen, at: now)
        sendTails(at: now)
        passFloor(at: now)
        cost.listened(0.1)
        onUpdate?()
    }

    private func send(_ chunks: [Data], wasOpen: Bool, at now: TimeInterval) {
        guard voices.count == 2 else {
            if !chunks.isEmpty { voices[0].client.send(chunks) }
            return
        }
        if gate.isOpen {
            router.route(chunks).forEach { send($0.chunks, to: $0.speaker.rawValue, at: now) }
        } else {
            if wasOpen { router.finish().forEach { send($0.chunks, to: $0.speaker.rawValue, at: now) } }
            if !chunks.isEmpty { voices[listening].client.send(chunks) }
        }
    }

    private func send(_ chunks: [Data], to index: Int, at now: TimeInterval) {
        if index != listening {
            voices[listening].turnEnd = now
            voices[listening].tail = 0
            listening = index
            note("говорит \(index == 0 ? "женщина" : "мужчина")")
        }
        voices[index].tail = nil
        voices[index].client.send(chunks)
    }

    /// Заговорил другой человек, а прошлый перевод ещё не дозвучал: Gemini нужен звук, чтобы его закончить.
    private func sendTails(at now: TimeInterval) {
        for (index, voice) in voices.enumerated() where index != listening {
            guard let sent = voice.tail else { continue }
            if (sent >= gate.minTailChunks && !voice.isTranslating(at: now)) || sent >= gate.maxTailChunks {
                voice.tail = nil
            } else {
                voice.tail = sent + 1
                voice.client.send([SpeechGate.hush(bytes: Self.chunkSize * 2)])
            }
        }
    }

    // MARK: - Перевод

    private func handle(_ event: GeminiProtocol.ServerEvent, _ index: Int) {
        switch event {
        case .ready: note("Gemini готов", index)
        case .language(let code):
            guard code != language else { return }
            language = code
            note("язык речи: \(code)", index)
        case .original(let text):
            note("ОРИГИНАЛ: \(text)", index)
            onOriginal?(Self.join(text, from: index, after: &originalFrom))
        case .translation(let text):
            note("ПЕРЕВОД: \(text)", index)
            handle(text: text, index)
        case .audio(let pcm): handle(audio: pcm, index)
        }
    }

    /// Реплика другого человека начинается с новой строки.
    private static func join(_ text: String, from index: Int, after last: inout Int?) -> String {
        defer { last = index }
        return last == nil || last == index ? text : "\n" + text.drop { $0 == " " }
    }

    private func handle(text: String, _ index: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        delivery.textArrived(at: now)
        let voice = voices[index]
        voice.lastVoice = now
        guard index == floor else {
            voice.waitingText += text
            voice.waitingSince = voice.waitingSince ?? now
            passFloor(at: now)
            return
        }
        show(text, index)
    }

    private func show(_ text: String, _ index: Int) {
        guard !text.isEmpty else { return }
        onTranslation?(Self.join(text, from: index, after: &translationFrom))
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
        let samples = PCM.decodeInt16(pcm), voice = voices[index]
        cost.received(Double(samples.count) / GeminiProtocol.outputRate)
        // Gemini продолжает говорить, даже если мы слушаем голос iPhone.
        let level = PCM.levelDb(samples)
        if level > -50 { voice.lastVoice = now }
        if let log {
            log.audio(source, voice.track, samples)
            if level > -50 { note(String(format: "звук Gemini %d мс, %.0f дБ, в очереди %.2f с", samples.count / 24, level, voice.output.backlog), index) }
        }
        guard systemVoice == nil else { return }
        if index == floor {
            play(samples, voice)
        } else if level > -50 || !voice.waiting.isEmpty {
            voice.waiting.append(samples)
            voice.waitingSince = voice.waitingSince ?? now
            passFloor(at: now)
        }
    }

    /// Голоса не перебивают друг друга: второй ждёт, пока первый закончит свою реплику.
    private func passFloor(at now: TimeInterval) {
        guard voices.count == 2 else { return }
        let next = voices[1 - floor], speaking = voices[floor]
        guard let since = next.waitingSince else { return }
        let silence = speaking.output.backlog > 0.05 ? 0 : now - speaking.lastVoice
        let isDone = silence > 1.2 || (silence > 0.5 && now - speaking.turnEnd > 2)
        guard isDone || now - since > 5 else { return }

        floor = 1 - floor
        show(next.waitingText, floor)
        let samples = next.waiting.flatMap { $0 }
        next.waiting = []
        next.waitingText = ""
        next.waitingSince = nil
        if !samples.isEmpty { play(samples, next) }
    }

    private func play(_ samples: [Float], _ voice: Voice) {
        let now = ProcessInfo.processInfo.systemUptime
        let queued = voice.output.backlog > 0.005 ? voice.output.backlog : voice.output.reserve
        let before = voice.output.underruns
        guard voice.output.play(samples) else { return }
        if voice.output.underruns > before { note(String(format: "ОБРЫВ звука, запас теперь %.2f с", voice.output.reserve)) }
        latency.audioArrived(at: now)
        delivery.voiceArrived(at: now, queued: queued)
        onTiming?(latency, delivery)
    }

    private func note(_ text: String, _ index: Int? = nil) {
        let who = voices.count == 2 ? index.flatMap(Speaker.init).map { "[\($0.label)] " } ?? "" : ""
        log?.event(source, who + text)
    }
}
