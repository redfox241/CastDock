import CoreVideo
import Foundation
import Vision

/// Local OCR provider for ad detection. Returns every recognized text line
/// with its normalized bounding box (origin top-left).
public protocol AdTextRecognizing: Sendable {
    func recognizeText(in pixelBuffer: CVPixelBuffer) -> [AdRecognizedText]
}

/// On-device Apple Vision OCR tuned for short Chinese UI labels and countdown
/// digits. No frame data leaves the Mac.
public struct VisionAdTextRecognizer: AdTextRecognizing {
    public init() {}

    public func recognizeText(in pixelBuffer: CVPixelBuffer) -> [AdRecognizedText] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.008

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        let results = request.results ?? []
        return results.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            return AdRecognizedText(
                text: candidate.string,
                x: Double(box.minX),
                y: Double(1.0 - box.maxY),
                width: Double(box.width),
                height: Double(box.height),
                confidence: candidate.confidence
            )
        }
    }
}
