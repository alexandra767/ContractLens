import SwiftUI

struct OnboardingView: View {
    @Binding var hasSeenOnboarding: Bool
    @State private var currentPage: Int = {
        #if DEBUG
        return Int(ProcessInfo.processInfo.environment["CL_ONBOARD_PAGE"] ?? "") ?? 0
        #else
        return 0
        #endif
    }()

    var body: some View {
        TabView(selection: $currentPage) {
            OnboardingPage(
                icon: "doc.text.magnifyingglass",
                title: "Understand Any Contract Before You Sign",
                description: "Apple Intelligence reads every page and flags the risky clauses. See each one in the contract's own words, with amounts and deadlines highlighted and what to check.",
                color: .clSky
            )
            .tag(0)

            OnboardingPage(
                icon: "lock.shield.fill",
                title: "Your Privacy, Protected",
                description: "Analysis runs entirely on your device with Apple Intelligence. Your contracts are never sent to any server. No account, no tracking, no data collection.",
                color: .clNavy
            )
            .tag(1)

            OnboardingReadyPage(hasSeenOnboarding: $hasSeenOnboarding)
            .tag(2)
        }
        .tabViewStyle(.page(indexDisplayMode: .always))
        .indexViewStyle(.page(backgroundDisplayMode: .always))
    }
}

struct OnboardingPage: View {
    let icon: String
    let title: String
    let description: String
    let color: Color

    var body: some View {
        VStack(spacing: 32) {
            Spacer()

            Image(systemName: icon)
                .font(.system(size: 80))
                .foregroundStyle(color)

            Text(title)
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Text(description)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)

            Spacer()
            Spacer()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title). \(description)")
    }
}

/// Last page: checks Apple Intelligence before the person relies on it.
struct OnboardingReadyPage: View {
    @Binding var hasSeenOnboarding: Bool
    @Environment(AIAvailabilityService.self) private var aiAvailability
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 28) {
            Spacer()

            Image(systemName: aiAvailability.isAvailable ? "checkmark.circle.fill" : aiAvailability.systemImage)
                .font(.system(size: 80))
                .foregroundStyle(aiAvailability.isAvailable ? .green : .orange)

            Text(aiAvailability.isAvailable ? "You're All Set" : aiAvailability.title)
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Text(aiAvailability.isAvailable
                 ? "Scan or import a contract and ContractLens will explain it, flag the risky parts, and list the dates that matter."
                 : aiAvailability.message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)

            if aiAvailability.canOpenSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") { openURL(url) }
            }

            Button {
                withAnimation {
                    hasSeenOnboarding = true
                }
            } label: {
                Text(aiAvailability.isAvailable ? "Start Analyzing" : "Continue")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(.clSky, in: RoundedRectangle(cornerRadius: 16))
            }
            .padding(.horizontal, 40)

            Spacer()
        }
        .onAppear { aiAvailability.refresh() }
    }
}
