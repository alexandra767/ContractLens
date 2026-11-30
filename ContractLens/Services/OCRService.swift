import Foundation
import Vision
import UIKit
import ImageIO

/// On-device text recognition. Runs Vision off the main thread (1.0 ran it on the main
/// thread, freezing the screen while multi-page scans were read).
struct OCRService: Sendable {

    enum OCRError: LocalizedError {
        case imageConversionFailed
        case recognitionFailed(Error)
        case noTextFound

        var errorDescription: String? {
            switch self {
            case .imageConversionFailed:
                return "Failed to prepare the image for text recognition."
            case .recognitionFailed(let error):
                return "Text recognition failed: \(error.localizedDescription)"
            case .noTextFound:
                return "No text was found in the image. Try again with better light and the page flat."
            }
        }
    }

    /// A CGImage plus its orientation, safe to hand to a background task.
    struct PageImage: @unchecked Sendable {
        let cgImage: CGImage
        let orientation: CGImagePropertyOrientation

        @MainActor
        init?(_ image: UIImage) {
            guard let cgImage = image.cgImage else { return nil }
            self.cgImage = cgImage
            // Photos from the library often carry rotation metadata; Vision needs it to read them.
            self.orientation = CGImagePropertyOrientation(image.imageOrientation)
        }

        init(cgImage: CGImage, orientation: CGImagePropertyOrientation = .up) {
            self.cgImage = cgImage
            self.orientation = orientation
        }
    }

    @MainActor
    func recognizeText(in image: UIImage) async throws -> String {
        guard let page = PageImage(image) else { throw OCRError.imageConversionFailed }
        return try await recognizeText(in: page)
    }

    func recognizeText(in page: PageImage) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            let handler = VNImageRequestHandler(cgImage: page.cgImage, orientation: page.orientation, options: [:])
            do {
                try handler.perform([request])
            } catch {
                throw OCRError.recognitionFailed(error)
            }
            let observations = request.results ?? []
            let text = Self.joinLines(observations)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw OCRError.noTextFound }
            return text
        }.value
    }

    /// Joins recognized lines, inserting a blank line where the vertical gap suggests a new paragraph
    /// (the analysis splits contracts at paragraphs).
    private static func joinLines(_ observations: [VNRecognizedTextObservation]) -> String {
        var result = ""
        var previousBox: CGRect?
        for observation in observations {
            guard let line = observation.topCandidates(1).first?.string else { continue }
            let box = observation.boundingBox
            if let previous = previousBox {
                let gap = previous.minY - box.maxY
                result += gap > previous.height * 0.9 ? "\n\n" : "\n"
            }
            result += line
            previousBox = box
        }
        return result
    }

    @MainActor
    func recognizeText(in images: [UIImage]) async throws -> String {
        var pages: [String] = []
        for image in images {
            if let text = try? await recognizeText(in: image) {
                pages.append(text)
            }
        }
        guard !pages.isEmpty else { throw OCRError.noTextFound }
        return pages.joined(separator: "\n\n")
    }
}

extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .upMirrored: self = .upMirrored
        case .down: self = .down
        case .downMirrored: self = .downMirrored
        case .left: self = .left
        case .leftMirrored: self = .leftMirrored
        case .right: self = .right
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
