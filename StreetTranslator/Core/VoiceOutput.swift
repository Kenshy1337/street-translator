import AVFoundation

/// Один голос в наушниках: убирает лишние паузы, догоняет, держит запас и ровную громкость.
/// Вызывать только на `queue`.
final class VoiceOutput {
    private(set) var underruns = 0
    var reserve: TimeInterval { jitter.target }
    /// Сколько ещё звучать очереди. Считаем по часам: система сообщает о конце с опозданием.
    var remaining: TimeInterval { jitter.heldUntil != nil ? jitter.target : max(0, playsUntil - ProcessInfo.processInfo.systemUptime) }
    /// Сколько ещё звучать речи, без тишины после неё.
    var speaking: TimeInterval { jitter.heldUntil != nil ? jitter.target : max(0, speaksUntil - ProcessInfo.processInfo.systemUptime) }
    var gain: () -> Float = { 1 }
    var isHurrying = false
    var onPlayed: (([Float]) -> Void)?

    private let queue: DispatchQueue
    private var player = AVAudioPlayerNode()
    private var trimmer = PauseTrimmer()
    private var compressor = TimeCompressor()
    private var jitter = JitterBuffer()
    private var limiter = Limiter()
    private var generation = 0 // таймеры старого движка не должны влиять на новый
    private var version = 0
    private var endsLoud = false
    private var playsUntil: TimeInterval = 0
    private var speaksUntil: TimeInterval = 0

    init(queue: DispatchQueue) { self.queue = queue }

    /// Узлы каждый раз новые: при смене наушников движок пересоздаётся.
    func attach(to engine: AVAudioEngine) {
        player = AVAudioPlayerNode()
        generation += 1
        playsUntil = 0
        speaksUntil = 0
        _ = jitter.release()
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
        let isPlaying = playsUntil > now, backlog = max(0, playsUntil - now)
        let isIdle = !isPlaying && jitter.heldUntil == nil
        let trimmed = trimmer.process(samples, isIdle: isIdle, canShorten: backlog > jitter.target + 0.05)
        guard !trimmed.isEmpty else { return false }

        let lead = isIdle ? Double(samples.count - trimmed.count) / GeminiProtocol.outputRate : 0
        // Кусок по 250 мс — обычный ход, больше — накопилось, пока говорил другой.
        let incoming = max(0, Double(trimmed.count) / GeminiProtocol.outputRate - 0.3)
        let fitted = compressor.process(trimmed, rate: PlaybackPacer.rate(backlog: backlog + incoming, isHurrying: isHurrying))
        let wasHolding = jitter.heldUntil != nil
        schedule(jitter.push(fitted, playsUntil: playsUntil, endsLoud: endsLoud, lead: min(lead, 0.3), at: now), startsPhrase: !isPlaying)
        underruns = jitter.underruns
        version += 1
        if let until = jitter.heldUntil {
            guard !wasHolding else { return true }
            after(until - now) { output in
                guard output.jitter.heldUntil == until else { return }
                output.schedule(output.jitter.release(), startsPhrase: true)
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
            guard output.version == current, output.jitter.heldUntil == nil else { return }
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
        if !endsPhrase { endsLoud = PCM.levelDb(Array(voice.suffix(240))) > -40 }
        onPlayed?(voice)

        playsUntil = max(playsUntil, ProcessInfo.processInfo.systemUptime) + Double(voice.count) / GeminiProtocol.outputRate
        if PCM.levelDb(voice) > -50 { speaksUntil = playsUntil }
        player.scheduleBuffer(buffer)
    }
}
