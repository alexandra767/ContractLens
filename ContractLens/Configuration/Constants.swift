import Foundation

enum AppConstants {
    static let appName = "ContractLens"
    static let appTagline = "Understand Before You Sign"

    // MARK: - Links
    static let supportURL = URL(string: "https://alexandra767.github.io/contractlens-support/")!

    /// Titles the app gives new documents; analysis replaces them with a descriptive one.
    static let placeholderTitles: Set<String> = ["Scanned Document", "Photo Document", "Shared Document"]

    // MARK: - UI
    static let animationDuration: Double = 0.3

    // MARK: - Legal
    static let legalDisclaimer = """
        ContractLens provides AI-generated analysis for informational purposes only. \
        It is not a substitute for legal advice from a licensed attorney. \
        Always consult a qualified legal professional before making decisions \
        based on contract analysis.
        """
}
