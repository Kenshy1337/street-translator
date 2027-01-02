import AVFoundation
import Logic
import Translation

/// Проверка на настоящей речи: `probe файл.wav en`. Подаёт звук с обычной скоростью и печатает фразы.
@MainActor
func probe() async throws {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[1]))
    let language = CommandLine.arguments[2]
    print("языки:", await Recognizer.languages().joined(separator: " "))
    for strategy in [TranslationSession.Strategy.lowLatency, .highFidelity] {
        let status = await LanguageAvailability(preferredStrategy: strategy).status(from: .init(identifier: language), to: .init(identifier: "ru"))
        print("перевод на русский:", strategy == .lowLatency ? "быстрый" : "точный", status)
    }
    let recognizer = try await Recognizer.prepare(language: language) { _ in print("скачиваю модель") }
    print("формат:", recognizer.format)

    let whole = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: whole)
    let converter = AVAudioConverter(from: file.processingFormat, to: recognizer.format)!
    var feeder = PhraseFeeder()
    let start = ProcessInfo.processInfo.systemUptime
    func now() -> Double { ProcessInfo.processInfo.systemUptime - start }
    func show(_ phrases: [String]) { for phrase in phrases { print(String(format: "[%5.1f] %@", now(), phrase)) } }

    let running = Task {
        try await recognizer.run { text, isFinal in
            if isFinal { print(String(format: "        чистовик %.1f: %@", now(), text)) }
            show(feeder.update(text, isFinal: isFinal, at: now()))
        }
    }
    let step = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
    var position: AVAudioFrameCount = 0
    while position < whole.frameLength {
        let count = min(step, whole.frameLength - position)
        let piece = AVAudioPCMBuffer(pcmFormat: whole.format, frameCapacity: count)!
        piece.frameLength = count
        memcpy(piece.floatChannelData![0], whole.floatChannelData![0] + Int(position), Int(count) * 4)
        let output = AVAudioPCMBuffer(pcmFormat: recognizer.format, frameCapacity: step)!
        var used = false
        converter.convert(to: output, error: nil) { _, status in
            defer { used = true }
            status.pointee = used ? .noDataNow : .haveData
            return used ? nil : piece
        }
        if output.frameLength > 0 { recognizer.feed(output) }
        position += count
        try await Task.sleep(for: .milliseconds(100))
        show(feeder.take(at: now()))
    }
    print(String(format: "звук кончился %.1f", now()))
    try await recognizer.finish()
    try await running.value
    show(feeder.take(at: now() + 9))
}

try await probe()
