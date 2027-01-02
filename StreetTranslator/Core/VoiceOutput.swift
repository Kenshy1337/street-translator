import AVFoundation

/// Один голос в наушниках: убирает лишние паузы, догоняет, держит запас и ровную громкость.
/// Вызывать только на `queue`.
final class VoiceOutput {
    private(set) var backlog: TimeInterval = 0
    private(set) var underruns = 0
    /// Сколько ещё звучать. По часам: система сообщает о конце с опозданием.
    var remaining: TimeInterval { jitter.heldSince != nil ? jitter.target : max(0, min(backlog, playsUntil - ProcessInfo.processInfo.systemUptime)) }
    var reserve: TimeInterval { jitter.target }
    var gain: () -> Float = { 1 }
    var isHurrying = false
    var onPlayed: (([Float]) -> Void)?

    private let queue: DispatchQueue
    private var player = AVAudioPlayerNode()
    private var trimmer = PauseTrimmer()
    private var compressor = TimeCompressor()
    private var jitter = JitterBuffer()
    private var limiter = Limiter()
    private var generation = 0 // очередь старого движка не должна влиять на новую
    private var version = 0
    private var endsLoud = false
    /// Когда очередь доиграет по часам: система сообщает об этом с опозданием.
    private var playsUntil: TimeInterval = 0

    init(queue: DispatchQueue) { self.queue = queue }

    /// Узлы каждый раз новые: при смене наушников движок пересоздаётся.
    func attach(to engine: AVAudioEngine) {
        player = AVAudioPlayerNode()
        generation += 1
        backlog = 0
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: TranslationLine.voiceFormat)
    }

    func resume() { player.play() }

    func stop() {
        generation += 1
        player.stop()
    }

    /// Возвращает false, если в куске не было ничего, что стоит играть.
    @discardableResult
    func play(_ samples: [Float]) -> Bool {
        guard player.engine?.isRunning == true else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        let isPlaying = backlog > 0.005
        let trimmed = trimmer.process(samples, isIdle: !isPlaying && jitter.heldSince == nil)
        guard !trimmed.isEmpty else { return false }

        // Кусок по 250 мс — обычный ход, больше — накопилось, пока говорил другой.
        let incoming = max(0, Double(trimmed.count) / GeminiProtocol.outputRate - 0.3)
        let fitted = compressor.process(trimmed, rate: PlaybackPacer.rate(backlog: backlog + incoming, isHurrying: isHurrying))
        schedule(jitter.push(fitted, isPlaying: isPlaying, at: now), startsPhrase: !isPlaying)
        underruns = jitter.underruns
        version += 1
        if let since = jitter.heldSince {
            after(max(0, jitter.target - (now - since))) { output in
                guard output.jitter.heldSince == since else { return }
                output.schedule(output.jitter.release(), startsPhrase: output.backlog <= 0.005)
                output.finishWhenQuiet()
            }
        } else {
            finishWhenQuiet()
        }
        return true
    }

    /// Очередь почти доиграла, а продолжения нет: отдаём остаток и плавно замолкаем.
    private func finishWhenQuiet() {
        let current = version
        after(max(0.01, remaining - 0.08)) { output in
            guard output.version == current, output.jitter.heldSince == nil else { return }
            output.schedule(output.compressor.flush(), startsPhrase: false, endsPhrase: true)
        }
    }

    private func after(_ delay: TimeInterval, _ action: @escaping (VoiceOutput) -> Void) {
        let current = generation
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.generation == current else { return }
            action(self)
        }
    }

    private func schedule(_ samples: [Float], startsPhrase: Bool, endsPhrase: Bool = false) {
        guard player.engine?.isRunning == true else { return }
        let gain = gain()
        var voice = limiter.process(samples, gain: gain)
        if endsPhrase { voice += limiter.flush(gain: gain) }
        guard !voice.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: TranslationLine.voiceFormat, frameCapacity: AVAudioFrameCount(voice.count)) else { return }
        // Три миллисекунды плавного входа и выхода, чтобы не щёлкало.
        let fade = min(72, voice.count / 2)
        for i in 0..<fade {
            let level = Float(i) / Float(fade)
            if startsPhrase { voice[i] *= level }
            if endsPhrase { voice[voice.count - 1 - i] *= level }
        }
        voice.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: voice.count) }
        buffer.frameLength = AVAudioFrameCount(voice.count)
        endsLoud = !endsPhrase && PCM.levelDb(Array(voice.suffix(240))) > -40
        onPlayed?(voice)

        let duration = Double(voice.count) / GeminiProtocol.outputRate
        let current = generation
        backlog += duration
        playsUntil = max(playsUntil, ProcessInfo.processInfo.systemUptime) + duration
        player.scheduleBuffer(buffer, completionCallbackType: .dataRendered) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                guard self.generation == current else { return }
                self.backlog = max(0, self.backlog - duration)
                if self.backlog <= 0.005 { self.jitter.ranDry(at: ProcessInfo.processInfo.systemUptime, midWord: self.endsLoud) }
            }
        }
    }
}
