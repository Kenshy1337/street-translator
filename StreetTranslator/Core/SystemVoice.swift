import AVFoundation

/// Голос самого iPhone. Проще, чем у Gemini, зато готов говорить, как только появился текст.
final class SystemVoice {
    /// Звук в формате перевода: 24 кГц, моно.
    var onSamples: (([Float]) -> Void)?
    /// Во сколько раз быстрее обычного говорить следующую фразу. Спрашиваем на главном потоке.
    var tempo: () -> Float = { 1.08 }

    private let synthesizer = AVSpeechSynthesizer()
    private let voice: AVSpeechSynthesisVoice
    private var waiting: [String] = []
    private var isSpeaking = false
    private var lastBuffer: TimeInterval = 0

    init?(language: String) {
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(language) }
        guard let best = voices.max(by: { $0.quality.rawValue < $1.quality.rawValue }) else { return nil }
        voice = best
    }

    func speak(_ text: String) {
        DispatchQueue.main.async {
            self.waiting.append(text)
            // Если синтезатор замолчал, не сообщив о конце, не ждём его вечно.
            if self.isSpeaking, ProcessInfo.processInfo.systemUptime - self.lastBuffer > 3 { self.isSpeaking = false }
            self.next()
        }
    }

    func stop() {
        DispatchQueue.main.async {
            self.waiting.removeAll()
            self.synthesizer.stopSpeaking(at: .immediate)
            self.onSamples = nil
        }
    }

    private func next() {
        guard !isSpeaking, !waiting.isEmpty else { return }
        isSpeaking = true
        lastBuffer = ProcessInfo.processInfo.systemUptime
        let utterance = AVSpeechUtterance(string: waiting.removeFirst())
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * tempo()
        var converter: AVAudioConverter?
        synthesizer.write(utterance) { [weak self] buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            let isLast = pcm.frameLength == 0
            if !isLast {
                if converter == nil { converter = AVAudioConverter(from: pcm.format, to: TranslationLine.voiceFormat) }
                if let converter, let output = converter.convertWhole(pcm), let data = output.floatChannelData?[0] {
                    self?.onSamples?(Array(UnsafeBufferPointer(start: data, count: Int(output.frameLength))))
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.lastBuffer = ProcessInfo.processInfo.systemUptime
                if isLast { self.isSpeaking = false; self.next() }
            }
        }
    }
}

extension AVAudioConverter {
    /// Переводит один буфер целиком в формат выхода.
    func convertWhole(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }
}
