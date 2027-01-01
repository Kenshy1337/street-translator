import AVFoundation
import SoundAnalysis

/// Отвечает, насколько последний звук похож на речь.
protocol SpeechDetecting: AnyObject {
    var onConfidence: ((Double) -> Void)? { get set }
    func analyze(_ buffer: AVAudioPCMBuffer)
}

/// Встроенный в iOS классификатор звуков: отличает речь от машин, музыки и ветра.
/// Работает на телефоне, бесплатно и без сети.
final class SpeechDetector: NSObject, SNResultsObserving, SpeechDetecting {
    var onConfidence: ((Double) -> Void)?

    private let analyzer: SNAudioStreamAnalyzer
    private var position: AVAudioFramePosition = 0

    init(format: AVAudioFormat) throws {
        analyzer = SNAudioStreamAnalyzer(format: format)
        super.init()
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: 0.5, preferredTimescale: 48_000)
        request.overlapFactor = 0.75
        try analyzer.add(request, withObserver: self)
    }

    func analyze(_ buffer: AVAudioPCMBuffer) {
        analyzer.analyze(buffer, atAudioFramePosition: position)
        position += AVAudioFramePosition(buffer.frameLength)
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        onConfidence?(result.classification(forIdentifier: "speech")?.confidence ?? 0)
    }
}
