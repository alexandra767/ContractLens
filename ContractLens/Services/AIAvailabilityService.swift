import Foundation
import FoundationModels

/// Tells the UI whether Apple Intelligence can run on this device right now, and what to do if not.
/// The 1.0 app never checked this, so on iPhones without Apple Intelligence (or with it turned off)
/// "Analyze" silently did nothing.
@Observable @MainActor
final class AIAvailabilityService {

    enum Status: Equatable {
        case available
        case deviceNotEligible
        case appleIntelligenceOff
        case modelDownloading
        case unknown
    }

    private(set) var status: Status = .unknown

    init() { refresh() }

    func refresh() {
        #if DEBUG
        if let forced = ProcessInfo.processInfo.environment["CL_FORCE_AI_STATUS"] {
            switch forced {
            case "ineligible": status = .deviceNotEligible; return
            case "off": status = .appleIntelligenceOff; return
            case "downloading": status = .modelDownloading; return
            default: break
            }
        }
        #endif
        switch SystemLanguageModel.default.availability {
        case .available:
            status = .available
        case .unavailable(.deviceNotEligible):
            status = .deviceNotEligible
        case .unavailable(.appleIntelligenceNotEnabled):
            status = .appleIntelligenceOff
        case .unavailable(.modelNotReady):
            status = .modelDownloading
        case .unavailable:
            status = .unknown
        }
    }

    var isAvailable: Bool { status == .available }

    var title: String {
        switch status {
        case .available: return "Apple Intelligence is ready"
        case .deviceNotEligible: return "This device can't run Apple Intelligence"
        case .appleIntelligenceOff: return "Turn on Apple Intelligence"
        case .modelDownloading: return "Apple Intelligence is still getting ready"
        case .unknown: return "Apple Intelligence isn't available"
        }
    }

    var message: String {
        switch status {
        case .available:
            return "Contracts are analyzed privately on this device."
        case .deviceNotEligible:
            return "ContractLens uses Apple Intelligence, which needs iPhone 15 Pro or newer, or an iPad or Mac with an M1 chip or later. You can still import and read documents here."
        case .appleIntelligenceOff:
            return "Open Settings → Apple Intelligence & Siri and turn on Apple Intelligence. Then come back to analyze your contracts."
        case .modelDownloading:
            return "Apple Intelligence is downloading its model. Keep your device on Wi-Fi and charging, then try again in a few minutes."
        case .unknown:
            return "Apple Intelligence isn't available right now. Check Settings → Apple Intelligence & Siri, then try again."
        }
    }

    var systemImage: String {
        switch status {
        case .available: return "checkmark.seal.fill"
        case .deviceNotEligible: return "iphone.slash"
        case .appleIntelligenceOff: return "apple.intelligence"
        case .modelDownloading: return "arrow.down.circle"
        case .unknown: return "exclamationmark.triangle.fill"
        }
    }

    /// Only "turned off" is something the person can fix in Settings.
    var canOpenSettings: Bool { status == .appleIntelligenceOff || status == .unknown }
}
