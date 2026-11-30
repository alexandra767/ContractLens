import Foundation
import UIKit

struct ExportService {

    // MARK: - PDF Export

    /// Generates a PDF report for a document analysis.
    func generatePDFReport(for document: LegalDocument) -> Data {
        let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792) // US Letter
        let margin: CGFloat = 50
        let contentWidth = pageRect.width - margin * 2

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: document.title,
            kCGPDFContextCreator as String: "ContractLens"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)

        return renderer.pdfData { context in
            context.beginPage()
            var yPosition = margin

            /// Draws text and starts a new page first when it wouldn't fit (1.0 let long
            /// summaries and clause lists run off the bottom of the page).
            func write(_ text: String, font: UIFont, color: UIColor = .black, indent: CGFloat = 0, spacingAfter: CGFloat = 0) {
                let width = contentWidth - indent
                let height = textHeight(text, width: width, font: font)
                if yPosition + height > pageRect.height - margin - 30, yPosition > margin {
                    context.beginPage()
                    yPosition = margin
                }
                yPosition = drawText(text, in: context, at: CGPoint(x: margin + indent, y: yPosition), width: width, font: font, color: color) + spacingAfter
            }

            func header(_ title: String) {
                if yPosition > pageRect.height - margin - 80 {
                    context.beginPage()
                    yPosition = margin
                }
                yPosition = drawSectionHeader(title, in: context, at: CGPoint(x: margin, y: yPosition), width: contentWidth)
            }

            // Title
            write(document.title, font: .boldSystemFont(ofSize: 24), spacingAfter: 8)

            let analyzedDate = document.analysis?.dateAnalyzed ?? document.dateModified
            write("\(document.documentType.displayName) · Analyzed \(formattedDate(analyzedDate)) · ContractLens",
                  font: .systemFont(ofSize: 12), color: .gray, spacingAfter: 20)

            if let analysis = document.analysis {
                write("Overall Risk: \(analysis.overallRiskLevel.rawValue.capitalized) (\(analysis.riskScore)/100)",
                      font: .boldSystemFont(ofSize: 15), spacingAfter: 4)
                if !analysis.reviewedForText.isEmpty {
                    write("Reviewed for \(analysis.reviewedForText)", font: .systemFont(ofSize: 11), color: .gray, spacingAfter: 6)
                }
                if !analysis.riskExplanation.isEmpty {
                    write(analysis.riskExplanation, font: .systemFont(ofSize: 11), spacingAfter: 12)
                }

                header("About This Review")
                write(analysis.plainEnglishSummary, font: .systemFont(ofSize: 12), spacingAfter: 14)

                if !analysis.topConcerns.isEmpty {
                    header("Look at These First")
                    for concern in analysis.topConcerns { write("• \(concern)", font: .systemFont(ofSize: 11), indent: 10) }
                    yPosition += 12
                }

                if !analysis.positiveAspects.isEmpty {
                    header("Lower-Risk Terms")
                    for aspect in analysis.positiveAspects { write("• \(aspect)", font: .systemFont(ofSize: 11), indent: 10) }
                    yPosition += 12
                }

                if !analysis.questionsToAsk.isEmpty {
                    header("Questions to Ask Before Signing")
                    for (index, question) in analysis.questionsToAsk.enumerated() {
                        write("\(index + 1). \(question)", font: .systemFont(ofSize: 11), indent: 10)
                    }
                    yPosition += 12
                }

                let parties = analysis.parties
                if !parties.isEmpty {
                    header("Parties")
                    for party in parties {
                        write("\(party.name) — \(party.role)", font: .systemFont(ofSize: 11), indent: 10)
                    }
                    yPosition += 12
                }

                let dates = analysis.keyDates
                if !dates.isEmpty {
                    header("Key Dates")
                    for date in dates {
                        let prefix = date.isDeadline ? "[DEADLINE] " : ""
                        write("\(prefix)\(date.label): \(date.dateString)", font: .systemFont(ofSize: 11), indent: 10)
                    }
                    yPosition += 12
                }
            }

            // Clauses, highest risk first
            let sortedClauses = (document.clauses ?? []).sorted {
                ($0.riskRank, -$0.sortOrder) > ($1.riskRank, -$1.sortOrder)
            }
            if !sortedClauses.isEmpty {
                header("Clauses")
                for clause in sortedClauses {
                    let flag = clause.isFlagged ? " (flagged)" : ""
                    write("[\(clause.riskLevel.rawValue.uppercased())] \(clause.title)\(flag)", font: .boldSystemFont(ofSize: 12))
                    if clause.originalText.isEmpty {
                        write(clause.plainEnglishExplanation, font: .systemFont(ofSize: 11), indent: 10)
                    } else {
                        write("“\(clause.originalText)”", font: .systemFont(ofSize: 11), indent: 10)
                        write("What to check: " + clause.checkNotes.joined(separator: " "),
                              font: .italicSystemFont(ofSize: 10), color: .darkGray, indent: 10)
                    }
                    yPosition += 10
                }
            }

            // Disclaimer
            if yPosition > pageRect.height - 100 {
                context.beginPage()
                yPosition = margin
            }
            yPosition = pageRect.height - margin - 40
            _ = drawText(
                AppConstants.legalDisclaimer,
                in: context,
                at: CGPoint(x: margin, y: yPosition),
                width: contentWidth,
                font: .italicSystemFont(ofSize: 8),
                color: .gray
            )
        }
    }

    // MARK: - Text Export

    /// Generates a plain text report for a document analysis.
    func generateTextReport(for document: LegalDocument) -> String {
        var report = """
        \(document.title)
        \(String(repeating: "=", count: document.title.count))
        Type: \(document.documentType.displayName)
        Date: \(formattedDate(document.dateModified))

        """

        if let analysis = document.analysis {
            report += """
            ABOUT THIS REVIEW
            -----------------
            \(analysis.plainEnglishSummary)

            RISK ASSESSMENT
            ---------------
            Overall Risk: \(analysis.overallRiskLevel.rawValue.capitalized) (\(analysis.riskScore)/100)

            """

            let parties = analysis.parties
            if !parties.isEmpty {
                report += "PARTIES\n-------\n"
                for party in parties {
                    report += "- \(party.name) (\(party.role))\n"
                }
                report += "\n"
            }

            let dates = analysis.keyDates
            if !dates.isEmpty {
                report += "KEY DATES\n---------\n"
                for date in dates {
                    let prefix = date.isDeadline ? "[DEADLINE] " : ""
                    report += "- \(prefix)\(date.label): \(date.dateString)\n"
                }
                report += "\n"
            }
        }

        let sortedClauses = (document.clauses ?? []).sorted { $0.sortOrder < $1.sortOrder }
        if !sortedClauses.isEmpty {
            report += "CLAUSES\n-------\n"
            for clause in sortedClauses {
                let body = clause.originalText.isEmpty
                    ? clause.plainEnglishExplanation
                    : "“\(clause.originalText)”\n  What to check: \(clause.checkNotes.joined(separator: " "))"
                report += """
                [\(clause.riskLevel.rawValue.uppercased())] \(clause.title)
                  \(body)
                  Category: \(clause.category.displayName)

                """
            }
        }

        report += "\n---\n\(AppConstants.legalDisclaimer)\n"

        return report
    }

    // MARK: - Private Drawing Helpers

    @discardableResult
    private func drawText(
        _ text: String,
        in context: UIGraphicsPDFRendererContext,
        at point: CGPoint,
        width: CGFloat,
        font: UIFont,
        color: UIColor = .black
    ) -> CGFloat {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineBreakMode = .byWordWrapping

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraphStyle
        ]

        let attributedString = NSAttributedString(string: text, attributes: attributes)
        let boundingRect = attributedString.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )

        attributedString.draw(in: CGRect(x: point.x, y: point.y, width: width, height: boundingRect.height))

        return point.y + boundingRect.height + 4
    }

    @discardableResult
    private func drawSectionHeader(
        _ title: String,
        in context: UIGraphicsPDFRendererContext,
        at point: CGPoint,
        width: CGFloat
    ) -> CGFloat {
        let yAfterTitle = drawText(
            title,
            in: context,
            at: point,
            width: width,
            font: .boldSystemFont(ofSize: 16)
        )

        // Draw underline
        let lineY = yAfterTitle - 2
        context.cgContext.setStrokeColor(UIColor.darkGray.cgColor)
        context.cgContext.setLineWidth(0.5)
        context.cgContext.move(to: CGPoint(x: point.x, y: lineY))
        context.cgContext.addLine(to: CGPoint(x: point.x + width, y: lineY))
        context.cgContext.strokePath()

        return yAfterTitle + 4
    }

    private func textHeight(_ text: String, width: CGFloat, font: UIFont) -> CGFloat {
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        return attributed.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        ).height + 4
    }

    private func formattedDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }
}

extension ContractClause {
    var riskRank: Int {
        switch riskLevel {
        case .low: return 0
        case .medium: return 1
        case .high: return 2
        }
    }
}
