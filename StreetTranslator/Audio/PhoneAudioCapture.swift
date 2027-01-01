import AVFoundation

enum CaptureError: LocalizedError {
    case unavailable

    var errorDescription: String? { "Захват звука телефона здесь не работает. Нужен iPhone с iOS 27." }
}

// В симуляторе ScreenCaptureKit нет, поэтому там вместо захвата — честная ошибка.
#if canImport(ScreenCaptureKit)
import ScreenCaptureKit

/// Звук других приложений: YouTube, подкасты, игры.
/// iOS отдаёт его только вместе с экраном и после разрешения в системном окне.
/// Кадры экрана мы сразу выбрасываем.
final class PhoneAudioCapture: NSObject {
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onStopped: (() -> Void)?

    private let queue = DispatchQueue(label: "phone.audio")
    private var stream: SCStream?
    private var choice: CheckedContinuation<SCContentFilter, Error>?
    private var filter: SCContentFilter?
    private var isStopped = false

    /// Системное окно с вопросом. Отказ — CancellationError.
    @MainActor
    func choose() async throws {
        let picker = SCContentSharingPicker.shared
        var options = SCContentSharingPickerConfiguration()
        options.showsMicrophoneControl = false
        picker.defaultConfiguration = options
        picker.add(self)
        picker.isActive = true
        defer {
            picker.isActive = false
            picker.remove(self)
        }

        filter = try await withCheckedThrowingContinuation { continuation in
            choice = continuation
            picker.present()
        }
    }

    @MainActor
    func start() async throws {
        guard let filter else { throw CancellationError() }
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        // Иначе переводчик слышал бы сам себя.
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        // Картинка не нужна: просим крошечную, чтобы не греть телефон.
        configuration.width = 128
        configuration.height = 278

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try await stream.startCapture()
        guard !isStopped else {
            try? await stream.stopCapture()
            throw CancellationError()
        }
        self.stream = stream
    }

    @MainActor
    func stop() {
        isStopped = true
        answer(.failure(CancellationError()))
        let current = stream
        stream = nil
        Task { try? await current?.stopCapture() }
    }

    private func answer(_ result: Result<SCContentFilter, Error>) {
        DispatchQueue.main.async {
            self.choice?.resume(with: result)
            self.choice = nil
        }
    }
}

extension PhoneAudioCapture: SCContentSharingPickerObserver {
    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        answer(.success(filter))
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        answer(.failure(CancellationError()))
    }

    func contentSharingPickerStartDidFailWithError(_ error: any Error) {
        answer(.failure(error))
    }
}

extension PhoneAudioCapture: SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, let buffer = sampleBuffer.pcmBuffer() else { return }
        onBuffer?(buffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onStopped?()
    }
}

private extension CMSampleBuffer {
    func pcmBuffer() -> AVAudioPCMBuffer? {
        guard var description = formatDescription?.audioStreamBasicDescription,
              let format = AVAudioFormat(streamDescription: &description),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(numSamples)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(numSamples)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            self, at: 0, frameCount: Int32(numSamples), into: buffer.mutableAudioBufferList
        )
        return status == noErr ? buffer : nil
    }
}
#else
final class PhoneAudioCapture {
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    var onStopped: (() -> Void)?

    @MainActor func choose() async throws { throw CaptureError.unavailable }
    @MainActor func start() async throws { throw CaptureError.unavailable }
    @MainActor func stop() {}
}
#endif
