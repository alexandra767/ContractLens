import Foundation
import PDFKit
import UIKit

@MainActor
final class PDFService {

    enum PDFError: LocalizedError {
        case failedToLoadDocument
        case noTextExtracted
        case noPages
        case locked

        var errorDescription: String? {
            switch self {
            case .failedToLoadDocument: return "Failed to open the PDF."
            case .noTextExtracted: return "No text could be read from this PDF."
            case .noPages: return "The PDF has no pages."
            case .locked: return "This PDF is password-protected. Open it in Files, remove the password, then import it again."
            }
        }
    }

    private let ocrService = OCRService()
    /// Scanned PDFs: read at most this many pages with OCR.
    static let maxOCRPages = 60

    /// Extracts text from a PDF. Uses the embedded text when it exists; falls back to OCR for scanned pages.
    func extractText(from url: URL) async throws -> (text: String, pageCount: Int) {
        guard let document = PDFDocument(url: url) else { throw PDFError.failedToLoadDocument }
        if document.isLocked { throw PDFError.locked }

        let pageCount = document.pageCount
        guard pageCount > 0 else { throw PDFError.noPages }

        var pages: [String] = []
        var emptyPages: [Int] = []
        for index in 0..<pageCount {
            let text = document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if text.count > 40 { pages.append(text) } else { pages.append(""); emptyPages.append(index) }
        }

        // OCR only the pages without embedded text (mixed PDFs: typed pages + a scanned signature page).
        for index in emptyPages.prefix(Self.maxOCRPages) {
            guard let page = document.page(at: index), let image = render(page) else { continue }
            if let text = try? await ocrService.recognizeText(in: OCRService.PageImage(cgImage: image)) {
                pages[index] = text
            }
        }

        let joined = pages.filter { !$0.isEmpty }.joined(separator: "\n\n")
        guard !joined.isEmpty else { throw PDFError.noTextExtracted }
        return (joined, pageCount)
    }

    func generateThumbnail(from url: URL, size: CGSize = CGSize(width: 200, height: 260)) -> UIImage? {
        guard let document = PDFDocument(url: url), let page = document.page(at: 0) else { return nil }
        return page.thumbnail(of: size, for: .mediaBox)
    }

    /// Renders a page at 2x so small print is sharp enough for OCR (1.0 rendered at 1x).
    private func render(_ page: PDFPage) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        let image = renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: bounds.size))
            context.cgContext.translateBy(x: 0, y: bounds.height)
            context.cgContext.scaleBy(x: 1, y: -1)
            page.draw(with: .mediaBox, to: context.cgContext)
        }
        return image.cgImage
    }
}
