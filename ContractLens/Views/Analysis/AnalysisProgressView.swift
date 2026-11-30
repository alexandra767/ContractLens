import SwiftUI

struct AnalysisProgressView: View {
    let viewModel: AnalysisViewModel

    var body: some View {
        let progress = viewModel.progress
        VStack(spacing: 28) {
            Spacer()

            ZStack {
                Circle()
                    .stroke(Color.clSky.opacity(0.2), lineWidth: 8)
                    .frame(width: 120, height: 120)

                Circle()
                    .trim(from: 0, to: progress.fraction)
                    .stroke(Color.clSky, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .frame(width: 120, height: 120)
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.5), value: progress.fraction)

                Text("\(Int(progress.fraction * 100))%")
                    .font(.title.bold())
                    .foregroundStyle(.clNavy)
                    .contentTransition(.numericText())
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Analysis progress")
            .accessibilityValue("\(Int(progress.fraction * 100)) percent")

            Text("Analyzing Document")
                .font(.title2.bold())

            VStack(spacing: 6) {
                Text(progress.message.isEmpty ? "Starting…" : progress.message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if progress.clausesFound > 0 {
                    Text("\(progress.clausesFound) clause\(progress.clausesFound == 1 ? "" : "s") found so far")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .contentTransition(.numericText())
                }
            }
            .animation(.easeInOut, value: progress.message)

            Button {
                viewModel.cancelAnalysis()
            } label: {
                Text("Cancel Analysis")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityHint("Stops the current document analysis")

            Spacer()

            Text("Keep ContractLens open while it reads. Everything runs on this device and your document never leaves it.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 40)

            Spacer()
        }
    }
}
