import AVFoundation
import Translation

/// Звук → распознавание → перевод → голос. Всё внутри iPhone: ни сервера, ни ключа, ни лимитов.
@MainActor
final class FreePipeline {
    enum Failure: LocalizedError {
        case noHeadphones, noMicrophone, noVoice

        var errorDescription: String? {
            switch self {
            case .noHeadphones: "Разреши захват экрана, чтобы переводить видео, или надень наушники, чтобы переводить людей рядом."
            case .noMicrophone: "Не удалось открыть микрофон. Проверь разрешение в настройках iPhone."
            case .noVoice: "На iPhone нет голоса для этого языка."
            }
        }
    }

    var onPhrase: ((_ original: String, _ translation: String) -> Void)?
    /// Сколько секунд прошло от готовой фразы до голоса.
    var onDelay: ((TimeInterval) -> Void)?
    var onLevel: ((Float) -> Void)?
    var onSpeech: (() -> Void)?
    var onStopped: ((String) -> Void)?
    private(set) var source = SoundSource.phone

    private let from: String
    private let to: String
    private let strategy: TranslationSession.Strategy
    private let capture = PhoneAudioCapture()
    private let queue = DispatchQueue(label: "free.audio")
    private let output: VoiceOutput
    private let voice: SystemVoice
    private let ear = Ear()
    private var engine = AVAudioEngine()
    private var usesMicrophone = false
    private var isStopped = false
    private var observers: [NSObjectProtocol] = []
    private var tasks: [Task<Void, Never>] = []
    private var feeder = PhraseFeeder()
    private let phrases: AsyncStream<String>
    private let phraseInput: AsyncStream<String>.Continuation

    init(from: String, to: String, strategy: TranslationSession.Strategy) throws {
        guard let voice = SystemVoice(language: to) else { throw Failure.noVoice }
        self.from = from
        self.to = to
        self.strategy = strategy
        self.voice = voice
        output = VoiceOutput(queue: queue)
        (phrases, phraseInput) = AsyncStream.makeStream(of: String.self)
    }

    /// Языки к этому моменту уже скачаны.
    func start(_ recognizer: Recognizer) async throws {
        // Отказ от захвата — не ошибка: тогда слушаем людей рядом.
        if (try? await capture.choose()) == nil {
            source = .around
            guard !isStopped else { throw CancellationError() }
            guard await AVAudioApplication.requestRecordPermission() else { throw Failure.noMicrophone }
        }
        guard !isStopped else { throw CancellationError() }

        ear.onLevel = { [weak self] level in DispatchQueue.main.async { self?.onLevel?(level) } }
        ear.listen(with: recognizer)
        connectVoice()
        try rebuild()
        observeSystem()
        if source == .phone {
            let ear = ear
            capture.onBuffer = { ear.hear($0) }
            capture.onStopped = { [weak self] in
                DispatchQueue.main.async { self?.fail("Захват звука остановлен.") }
            }
            try await capture.start()
        }
        guard !isStopped else { throw CancellationError() }

        tasks = [
            Task { await self.recognize(first: recognizer) },
            Task { await self.translate() },
            Task {
                // Слова «созревают» и в тишине.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(150))
                    self.give(self.feeder.take(at: Self.now))
                }
            },
        ]
    }

    func stop() {
        isStopped = true
        tasks.forEach { $0.cancel() }
        phraseInput.finish()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        capture.stop()
        ear.stop()
        if usesMicrophone { engine.inputNode.removeTap(onBus: 0) }
        voice.stop()
        queue.sync { output.stop() }
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func fail(_ reason: String) {
        guard !isStopped else { return }
        onStopped?(reason)
    }

    // MARK: - Текст

    /// Распознавание может упасть посреди долгой лекции: тогда поднимаем новое и слушаем дальше.
    private func recognize(first: Recognizer) async {
        var recognizer = first
        var failures = 0
        while !Task.isCancelled, !isStopped {
            let started = Self.now
            var reason = "Распознавание речи остановилось."
            do {
                try await recognizer.run { [weak self] text, isFinal in
                    guard let self, !self.isStopped else { return }
                    self.onSpeech?()
                    self.give(self.feeder.update(text, isFinal: isFinal, at: Self.now))
                }
            } catch {
                reason = "Распознавание речи: \(error.localizedDescription)"
            }
            guard !Task.isCancelled, !isStopped else { return }
            failures = Self.now - started > 60 ? 1 : failures + 1
            guard failures < 4 else { return fail(reason) }
            feeder = PhraseFeeder()
            recognizer.cancel()
            try? await Task.sleep(for: .seconds(1))
            do {
                recognizer = try await Recognizer.prepare(language: from) { _ in }
                guard !isStopped else { return recognizer.cancel() }
                ear.listen(with: recognizer)
            } catch {
                return fail(error.localizedDescription)
            }
        }
    }

    private func give(_ ready: [String]) {
        ready.forEach { phraseInput.yield($0) }
    }

    private func translate() async {
        func makeSession() -> TranslationSession {
            TranslationSession(installedSource: .init(identifier: from), target: .init(identifier: to), preferredStrategy: strategy)
        }
        var session = makeSession()
        var failures = 0
        for await phrase in phrases {
            let started = Self.now
            var result: String?
            var reason = ""
            for _ in 0..<2 where result == nil {
                do {
                    result = try await session.translate(phrase).targetText
                } catch {
                    guard !isStopped else { return }
                    reason = error.localizedDescription
                    session = makeSession()
                }
            }
            guard !isStopped else { return }
            guard let result else {
                failures += 1
                if failures >= 5 { return fail("Перевод не отвечает: \(reason)") }
                continue
            }
            failures = 0
            onPhrase?(phrase, result)
            waitingForVoice = waitingForVoice ?? started
            voice.speak(result)
        }
    }

    // MARK: - Голос

    private var waitingForVoice: TimeInterval?

    private func connectVoice() {
        output.gain = { 1.2 }
        let output = output, queue = queue
        // Русский длиннее английского. Если голос отстал от лектора, говорим быстрее.
        voice.tempo = {
            let behind = queue.sync { output.backlog }
            return behind > 8 ? 1.3 : behind > 4 ? 1.18 : 1.08
        }
        voice.onSamples = { [weak self] samples in
            queue.async {
                let behind = output.backlog
                guard output.play(samples) else { return }
                DispatchQueue.main.async {
                    guard let self, let since = self.waitingForVoice else { return }
                    self.waitingForVoice = nil
                    self.onDelay?(Self.now - since + behind)
                }
            }
        }
    }

    // MARK: - Звук

    private func rebuild() throws {
        if usesMicrophone { engine.inputNode.removeTap(onBus: 0) }
        usesMicrophone = false
        engine.stop()
        engine = AVAudioEngine()

        let session = AVAudioSession.sharedInstance()
        // Видео продолжает играть, но тише, чтобы перевод было слышно.
        try session.setCategory(.playback, mode: .default, options: source == .phone ? .duckOthers : .mixWithOthers)
        try session.setActive(true)
        if source == .around {
            // Без наушников микрофон услышал бы сам перевод.
            guard Self.hasHeadphones else { throw Failure.noHeadphones }
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.allowBluetoothA2DP, .mixWithOthers])
            try session.setActive(true)
            if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try? session.setPreferredInput(builtIn)
            }
        }
        queue.sync { output.attach(to: engine) }
        if source == .around {
            let format = engine.inputNode.outputFormat(forBus: 0), ear = ear
            guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure.noMicrophone }
            engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in ear.hear(buffer) }
            usesMicrophone = true
        }
        engine.prepare()
        try engine.start()
        queue.sync { output.resume() }
    }

    private static var hasHeadphones: Bool {
        let ports: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothLE, .headphones, .usbAudio]
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { ports.contains($0.portType) }
    }

    private func observeSystem() {
        func observe(_ name: Notification.Name, _ action: @escaping @MainActor (FreePipeline, Notification) -> Void) {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, !self.isStopped else { return }
                    action(self, note)
                }
            })
        }
        observe(AVAudioSession.interruptionNotification) { pipeline, note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw == AVAudioSession.InterruptionType.began.rawValue { pipeline.fail("Звук забрало другое приложение или звонок.") }
        }
        observe(AVAudioSession.routeChangeNotification) { pipeline, _ in
            if pipeline.source == .around, !Self.hasHeadphones { pipeline.fail("Наушники отключились.") }
        }
        observe(.AVAudioEngineConfigurationChange) { pipeline, note in
            guard note.object as? AVAudioEngine === pipeline.engine, !pipeline.engine.isRunning else { return }
            do { try pipeline.rebuild() } catch { pipeline.fail("Сменилось аудиоустройство. Запусти перевод ещё раз.") }
        }
    }
}

/// Принимает звук с любого потока, приводит к формату распознавания и передаёт дальше.
private final class Ear: @unchecked Sendable {
    var onLevel: ((Float) -> Void)?

    private let queue = DispatchQueue(label: "free.ear")
    private var recognizer: Recognizer?
    private var converter: AVAudioConverter?
    private var lastLevel: TimeInterval = 0

    func listen(with recognizer: Recognizer) {
        queue.async {
            self.recognizer = recognizer
            self.converter = nil
        }
    }

    func hear(_ buffer: AVAudioPCMBuffer) {
        queue.async {
            guard let recognizer = self.recognizer else { return }
            if self.converter?.inputFormat != buffer.format {
                self.converter = AVAudioConverter(from: buffer.format, to: recognizer.format)
                self.converter?.downmix = true
            }
            guard let sound = self.converter?.convertWhole(buffer) else { return }
            recognizer.feed(sound)
            let now = ProcessInfo.processInfo.systemUptime
            guard now - self.lastLevel > 0.1 else { return }
            self.lastLevel = now
            self.onLevel?(Self.level(sound))
        }
    }

    func stop() {
        queue.sync {
            recognizer?.cancel()
            recognizer = nil
        }
    }

    private static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        let count = Int(buffer.frameLength)
        if let data = buffer.int16ChannelData?[0] { return PCM.levelDb((0..<count).map { Float(data[$0]) / 32768 }) }
        if let data = buffer.floatChannelData?[0] { return PCM.levelDb(Array(UnsafeBufferPointer(start: data, count: count))) }
        return PCM.silenceDb
    }
}
