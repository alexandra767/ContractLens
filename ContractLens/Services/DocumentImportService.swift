import Foundation
import SwiftData
import UIKit
import UniformTypeIdentifiers

@MainActor
final class DocumentImportService {

    enum ImportError: LocalizedError {
        case noTextExtracted
        case unsupportedFileType
        case photoConversionFailed
        case fileUnreadable

        var errorDescription: String? {
            switch self {
            case .noTextExtracted: return "No text could be read from this document."
            case .unsupportedFileType: return "ContractLens can open PDFs and photos of documents."
            case .photoConversionFailed: return "Failed to load the selected photo."
            case .fileUnreadable: return "ContractLens couldn't open that file."
            }
        }
    }

    private let pdfService = PDFService()
    private let ocrService = OCRService()

    // MARK: - PDF

    func importPDF(from url: URL, title: String, context: ModelContext) async throws -> LegalDocument {
        let result = try await pdfService.extractText(from: url)
        let thumbnail = pdfService.generateThumbnail(from: url)
        return try save(
            title: title, text: result.text, source: .pdf, pageCount: result.pageCount,
            thumbnail: thumbnail?.jpegData(compressionQuality: 0.7), context: context
        )
    }

    // MARK: - Images (camera pages or photos)

    func importImages(_ images: [UIImage], title: String, source: SourceType, context: ModelContext) async throws -> LegalDocument {
        guard !images.isEmpty else { throw ImportError.photoConversionFailed }
        let text = try await ocrService.recognizeText(in: images)
        return try save(
            title: title, text: text, source: source, pageCount: images.count,
            thumbnail: images.first?.preparingThumbnail(of: CGSize(width: 400, height: 520))?.jpegData(compressionQuality: 0.7),
            context: context
        )
    }

    // MARK: - Files opened from other apps (Files, Mail, Safari share sheet)

    func importFile(at url: URL, context: ModelContext) async throws -> LegalDocument {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }

        // Copy first: inbox files can disappear once the system cleans them up.
        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(url.pathExtension.isEmpty ? "pdf" : url.pathExtension)
        do {
            try FileManager.default.copyItem(at: url, to: copy)
        } catch {
            throw ImportError.fileUnreadable
        }
        defer { try? FileManager.default.removeItem(at: copy) }

        let type = UTType(filenameExtension: copy.pathExtension) ?? .data
        // "Offer_Letter-final" → "Offer Letter final"
        let title = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(separator: " ").joined(separator: " ")
        if type.conforms(to: .pdf) {
            return try await importPDF(from: copy, title: title.isEmpty ? "Shared Document" : title, context: context)
        }
        if type.conforms(to: .image) {
            guard let data = try? Data(contentsOf: copy), let image = UIImage(data: data) else {
                throw ImportError.photoConversionFailed
            }
            return try await importImages([image], title: "Shared Document", source: .photo, context: context)
        }
        throw ImportError.unsupportedFileType
    }

    // MARK: - Private

    private func save(title: String, text: String, source: SourceType, pageCount: Int, thumbnail: Data?, context: ModelContext) throws -> LegalDocument {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ImportError.noTextExtracted }
        let document = LegalDocument(
            title: title,
            documentType: .other,
            rawText: text,
            sourceType: source,
            pageCount: pageCount,
            thumbnailData: thumbnail
        )
        context.insert(document)
        try context.save()
        return document
    }
}
