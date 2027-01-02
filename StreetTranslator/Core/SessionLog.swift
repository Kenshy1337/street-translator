import AVFoundation

/// Журнал одного запуска: события и звук на трёх участках, чтобы понять, где испортилось.
/// Хранит только последние минуты и никуда не отправляет сам.
final class SessionLog {
    enum Track: String, CaseIterable {
        case input = "1-вход"      // что услышал телефон
        case gemini = "2-gemini"   // что ответил Gemini
        case geminiWoman = "2-gemini-ж"
        case geminiMan = "2-gemini-м"
        case played = "3-наушники" // что услышал человек
    }

    static let minutes = 10

    let folder: URL
    private let queue = DispatchQueue(label: "session.log", qos: .utility)
    private let start = ProcessInfo.processInfo.systemUptime
    private var handle: FileHandle?
    private var files: [String: (minute: Int, file: AVAudioFile)] = [:]

    init(folder: URL) throws {
        self.folder = folder
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "events.txt")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
    }

    func event(_ source: SoundSource?, _ text: String) {
        let time = ProcessInfo.processInfo.systemUptime - start
        queue.async {
            let line = String(format: "%8.2f  %@  %@\n", time, source?.label ?? "приложение", text.replacingOccurrences(of: "\n", with: " "))
            try? self.handle?.write(contentsOf: Data(line.utf8))
        }
    }

    func audio(_ source: SoundSource, _ track: Track, _ samples: [Float]) {
        guard !samples.isEmpty else { return }
        let minute = Int((ProcessInfo.processInfo.systemUptime - start) / 60)
        queue.async { self.write(samples, source: source, track: track, minute: minute) }
    }

    /// Дописывает всё и закрывает файлы.
    func close() {
        queue.sync {
            files.removeAll()
            try? handle?.close()
            handle = nil
        }
    }

    private func write(_ samples: [Float], source: SoundSource, track: Track, minute: Int) {
        guard handle != nil else { return }
        let key = "\(source.label)-\(track.rawValue)"
        let format = track == .input ? TranslationLine.format : TranslationLine.voiceFormat
        if files[key]?.minute != minute {
            files[key] = nil
            try? FileManager.default.removeItem(at: url(key, minute - Self.minutes))
            guard let file = try? AVAudioFile(forWriting: url(key, minute), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: track == .input ? 48_000 : 64_000,
            ], commonFormat: .pcmFormatFloat32, interleaved: false) else { return }
            files[key] = (minute, file)
        }
        guard let file = files[key]?.file,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try? file.write(from: buffer)
    }

    private func url(_ key: String, _ minute: Int) -> URL {
        folder.appending(path: String(format: "%@-мин%02d.m4a", key, max(0, minute)))
    }
}

extension SoundSource {
    var label: String { self == .around ? "рядом" : "телефон" }
}
