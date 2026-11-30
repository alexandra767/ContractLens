import Foundation
import SwiftData
import SwiftUI
import UIKit

@Observable @MainActor
final class DocumentImportViewModel {

    var isProcessing = false
    var errorMessage: String?
    var showingCamera = false
    var showingFileImporter = false

    private let importService = DocumentImportService()

    func importCameraImages(_ images: [UIImage], context: ModelContext) async -> LegalDocument? {
        await run { try await self.importService.importImages(images, title: "Scanned Document", source: .camera, context: context) }
    }

    func importPhotos(_ images: [UIImage], context: ModelContext) async -> LegalDocument? {
        await run { try await self.importService.importImages(images, title: "Photo Document", source: .photo, context: context) }
    }

    func importPDF(from url: URL, context: ModelContext) async -> LegalDocument? {
        await run { try await self.importService.importFile(at: url, context: context) }
    }

    private func run(_ work: () async throws -> LegalDocument) async -> LegalDocument? {
        isProcessing = true
        errorMessage = nil
        defer { isProcessing = false }
        do {
            return try await work()
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}
