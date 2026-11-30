import SwiftUI

struct HelpView: View {
    @State private var expandedSection: String? = "getting-started"

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {

                // MARK: - Header
                VStack(spacing: 12) {
                    Image(systemName: "questionmark.circle.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(.white)
                        .frame(width: 90, height: 90)
                        .background(
                            LinearGradient(
                                colors: [.clNavy, .clSky],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 20))
                        .shadow(color: .clSky.opacity(0.3), radius: 10, y: 4)

                    Text("Help & Support")
                        .font(.title.bold())
                        .foregroundStyle(.clNavy)

                    Text("Everything you need to get the most from ContractLens.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                .padding(.top, 8)

                // MARK: - Sections
                VStack(spacing: 12) {
                    helpSection(
                        id: "getting-started",
                        icon: "arrow.right.circle.fill",
                        color: .clSky,
                        title: "Getting Started",
                        items: gettingStartedItems
                    )

                    helpSection(
                        id: "analysis",
                        icon: "sparkles",
                        color: Color(red: 0.6, green: 0.3, blue: 0.9),
                        title: "Running an Analysis",
                        items: analysisItems
                    )

                    helpSection(
                        id: "results",
                        icon: "chart.bar.doc.horizontal.fill",
                        color: .clNavy,
                        title: "Understanding Your Results",
                        items: resultsItems
                    )

                    helpSection(
                        id: "managing",
                        icon: "folder.fill",
                        color: Color(red: 0.9, green: 0.55, blue: 0.1),
                        title: "Managing Documents",
                        items: managingItems
                    )

                    helpSection(
                        id: "requirements",
                        icon: "iphone.gen3",
                        color: Color(red: 0.85, green: 0.65, blue: 0.1),
                        title: "Requirements & Purchase",
                        items: requirementItems
                    )

                    helpSection(
                        id: "privacy",
                        icon: "lock.shield.fill",
                        color: .clRiskLow,
                        title: "Privacy & Security",
                        items: privacyItems
                    )
                }
                .padding(.horizontal, 16)

                // MARK: - Contact Support
                contactCard
                    .padding(.horizontal, 16)

                Spacer(minLength: 32)
            }
        }
        .background(Color.clBackground)
        .navigationTitle("Help & Support")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Section Builder

    private func helpSection(
        id: String,
        icon: String,
        color: Color,
        title: String,
        items: [HelpItem]
    ) -> some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    expandedSection = expandedSection == id ? nil : id
                }
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(color, in: RoundedRectangle(cornerRadius: 10))

                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.clNavy)

                    Spacer()

                    Image(systemName: "chevron.down")
                        .font(.caption.bold())
                        .foregroundStyle(.clSlate)
                        .rotationEffect(.degrees(expandedSection == id ? 180 : 0))
                        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: expandedSection)
                }
                .padding(16)
            }
            .buttonStyle(.plain)

            if expandedSection == id {
                Divider()
                    .padding(.horizontal, 16)

                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                        HelpItemRow(item: item)
                        if index < items.count - 1 {
                            Divider()
                                .padding(.leading, 56)
                        }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(Color.clCardBackground, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
    }

    // MARK: - Contact Card

    private var contactCard: some View {
        VStack(spacing: 16) {
            HStack(spacing: 14) {
                Image(systemName: "envelope.circle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(
                        LinearGradient(colors: [.clNavy, .clSky], startPoint: .topLeading, endPoint: .bottomTrailing)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text("Still need help?")
                        .font(.headline)
                        .foregroundStyle(.clNavy)
                    Text("We usually reply within 24 hours.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }

            Link(destination: URL(string: "mailto:alexandratitus768@gmail.com?subject=ContractLens%20Support")!) {
                Text("Email Support")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        LinearGradient(colors: [.clNavy, .clSky], startPoint: .leading, endPoint: .trailing),
                        in: RoundedRectangle(cornerRadius: 12)
                    )
            }
        }
        .padding(16)
        .background(Color.clCardBackground, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
    }

    // MARK: - Help Content

    private var gettingStartedItems: [HelpItem] {[
        HelpItem(
            icon: "doc.fill",
            iconColor: .clNavy,
            title: "Import a PDF",
            body: "Tap + in the top right, then \"Import PDF\", and pick a contract from the Files app. Typed PDFs are read instantly; scanned PDFs are read page by page with on-device text recognition."
        ),
        HelpItem(
            icon: "square.and.arrow.down.fill",
            iconColor: .clSky,
            title: "Open From Mail, Files, or Safari",
            body: "Got a lease or offer letter as an email attachment? Open it, tap Share, then ContractLens. It opens in ContractLens and the analysis starts right away. Works for PDFs and photos."
        ),
        HelpItem(
            icon: "camera.fill",
            iconColor: .clSky,
            title: "Scan a Paper Document",
            body: "Tap + and choose \"Scan Document\". Scan each page with your camera; all pages become one document."
        ),
        HelpItem(
            icon: "photo.fill",
            iconColor: Color(red: 0.2, green: 0.7, blue: 0.3),
            title: "Import From Photos",
            body: "Tap + and choose \"Import from Photos\". You can pick several photos at once — pick them in page order and they become one document."
        ),
        HelpItem(
            icon: "lightbulb.fill",
            iconColor: Color(red: 0.9, green: 0.7, blue: 0.1),
            title: "Tips for Best Results",
            body: "Use the original PDF when you have it. For scans and photos, use good light and keep pages flat. Check the Text tab after importing: if the text looks wrong there, the analysis will be too."
        )
    ]}

    private var analysisItems: [HelpItem] {[
        HelpItem(
            icon: "sparkles",
            iconColor: Color(red: 0.6, green: 0.3, blue: 0.9),
            title: "How Analysis Works",
            body: "After you import a document, ContractLens starts reading it right away. Apple Intelligence reads the contract section by section — every page, not just the first few — and picks out the clauses that matter, rating each one. ContractLens then shows each clause in the contract's own words and scores the whole contract from those ratings. You can also tap \"Analyze Document\" on any document that hasn't been analyzed."
        ),
        HelpItem(
            icon: "checkmark.shield.fill",
            iconColor: .clRiskLow,
            title: "Checked Against Your Contract",
            body: "Before you see the results, ContractLens checks them against the contract. Every clause must be found in the contract's own words, which is what you see; a clause it can't find there (for example an automatic renewal the contract never mentions) is left out, and so are dates whose numbers the contract doesn't state. The AI doesn't rewrite your contract in its own words, because small on-device AI too often mixed up who must do what. Risk colors are the AI's rating, so read the words for anything important."
        ),
        HelpItem(
            icon: "clock.fill",
            iconColor: .clSky,
            title: "How Long Does It Take?",
            body: "Most contracts of a few pages take 20 to 90 seconds. A long one, like 9 pages of software terms, takes about 3 minutes, and very long terms of service can take longer. The progress screen shows which section is being read and how many clauses have been found. Keep ContractLens open while it works. You can cancel at any time."
        ),
        HelpItem(
            icon: "doc.on.doc.fill",
            iconColor: .clSlate,
            title: "Long Documents",
            body: "ContractLens works best on everyday contracts of a few pages. On very long documents, like a phone carrier's terms of service, it can miss terms, and it lists only the most important clauses. The risk score is a rough guide, not a verdict. Always read the whole contract yourself."
        ),
        HelpItem(
            icon: "exclamationmark.bubble.fill",
            iconColor: .clRiskMedium,
            title: "If Analysis Doesn't Finish",
            body: "You'll see a message saying why, with a Try Again button. If ContractLens says part of a document couldn't be read, try the original PDF or a clearer scan. Apple Intelligence currently reads English documents best."
        ),
        HelpItem(
            icon: "arrow.clockwise.circle.fill",
            iconColor: .clSlate,
            title: "Re-Analyzing a Document",
            body: "Open the document, tap ··· in the top right, and choose Re-Analyze. The new results replace the old ones."
        )
    ]}

    private var resultsItems: [HelpItem] {[
        HelpItem(
            icon: "person.fill.checkmark",
            iconColor: .clSky,
            title: "Whose Side the Review Is For",
            body: "ContractLens works out which side you're probably on, such as the Tenant, the Employee, or the Designer, and judges every clause from that side. It shows \"Reviewed for…\" at the top of the results. If you're on the other side, tap Change and pick it: the contract is read again for that side."
        ),
        HelpItem(
            icon: "doc.text.fill",
            iconColor: .clNavy,
            title: "Summary Tab",
            body: "The overall risk score (0–100) and what's behind it, and \"Look at These First\": the riskiest clauses in the contract's own words. Tap one to see what to check. ContractLens never marks a clause as safe; a low rating only means the AI found less to worry about there."
        ),
        HelpItem(
            icon: "questionmark.bubble.fill",
            iconColor: .clSky,
            title: "Questions to Ask Before Signing",
            body: "On the Summary tab, ContractLens suggests questions to ask the landlord, employer, or other side before you sign, based on the kinds of clauses it marked as risky. Tap Copy to paste them into an email or text."
        ),
        HelpItem(
            icon: "list.bullet.clipboard.fill",
            iconColor: .clSky,
            title: "Clauses Tab",
            body: "Every important clause with its risk rating and its words from the contract. Tap Sort by Risk to see the riskiest first, and tap any clause for the full wording and what to check. Use the flag button to mark clauses you want to discuss."
        ),
        HelpItem(
            icon: "highlighter",
            iconColor: Color(red: 0.9, green: 0.75, blue: 0.1),
            title: "Highlighted Contract Words",
            body: "In each clause, amounts, percentages, dates, and time limits are highlighted in yellow. Words that say who has to act, like \"shall\", \"must\", and \"may\", are bold: \"may\" is a choice, \"must\" and \"shall\" are duties. Words that often cost people, like \"waive\", \"non-refundable\", and \"sole discretion\", are orange."
        ),
        HelpItem(
            icon: "checklist",
            iconColor: .clSky,
            title: "What to Check",
            body: "Under each clause's words, ContractLens lists what to look for in that kind of clause, such as the cancel deadline in an automatic renewal or the cap in a liability clause. When the clause uses words like \"waive\" or \"non-refundable\", it points them out. These notes are the same for every contract of that kind, so read the clause's own words to see what yours says."
        ),
        HelpItem(
            icon: "eye.slash",
            iconColor: .orange,
            title: "Parts the AI Would Not Read",
            body: "Apple Intelligence sometimes refuses a part of a contract, often one about injury, claims, or legal defense. ContractLens still shows that part in the contract's own words and files it by its wording, with a note that the AI did not read it. Read those clauses closely. Separately, wording that is one-sided, like \"sole discretion\" or \"whether or not\", always shows as high risk."
        ),
        HelpItem(
            icon: "person.2.fill",
            iconColor: Color(red: 0.6, green: 0.3, blue: 0.9),
            title: "Parties Tab",
            body: "Everyone named in the contract and their role (for example Landlord, Tenant, Employer)."
        ),
        HelpItem(
            icon: "calendar",
            iconColor: Color(red: 0.9, green: 0.55, blue: 0.1),
            title: "Dates Tab",
            body: "Start and end dates, notice periods, renewal windows, and payment due dates. Deadlines — things you must do by a certain time — are marked."
        ),
        HelpItem(
            icon: "text.alignleft",
            iconColor: .clSlate,
            title: "Text Tab",
            body: "The full text ContractLens read from your document. Search for any word or phrase; matches are highlighted."
        ),
        HelpItem(
            icon: "exclamationmark.triangle.fill",
            iconColor: .clRiskHigh,
            title: "Understanding Risk Levels",
            body: "Green = low risk (standard, fair terms). Yellow = medium (read carefully). Red = high (unusual, one-sided, or costly). The overall score (0–100) comes from the risk rating of every clause found: under 40 is low, 40–59 medium, 60 and up high. Always talk to a lawyer before important decisions."
        ),
        HelpItem(
            icon: "square.and.arrow.up.fill",
            iconColor: .clSky,
            title: "Share a PDF Report",
            body: "Open an analyzed document, tap ··· in the top right, and choose \"Share PDF Report\". The report includes the score, summary, concerns, questions to ask, dates, and every clause — handy to send to a lawyer or a roommate."
        )
    ]}

    private var managingItems: [HelpItem] {[
        HelpItem(
            icon: "hand.tap.fill",
            iconColor: .clSky,
            title: "Open a Document",
            body: "Tap any document card in the main list to open it and view (or start) its analysis."
        ),
        HelpItem(
            icon: "pencil",
            iconColor: .clNavy,
            title: "Rename, Favorite, or Delete",
            body: "Long-press a document card for Rename, Favorite, and Delete. You can also rename from the ··· menu inside a document. Analyzed documents get a descriptive name automatically if you haven't named them."
        ),
        HelpItem(
            icon: "magnifyingglass",
            iconColor: Color(red: 0.6, green: 0.3, blue: 0.9),
            title: "Search Your Documents",
            body: "Pull down on the main screen to show the search bar. Search looks through titles, document types, and the full text of every document."
        ),
        HelpItem(
            icon: "line.3.horizontal.decrease.circle.fill",
            iconColor: Color(red: 0.9, green: 0.55, blue: 0.1),
            title: "Sort & Filter",
            body: "Tap the filter icon in the top right to sort by date or name, or show only one type: leases, employment agreements, NDAs, freelance and service contracts."
        ),
        HelpItem(
            icon: "icloud.fill",
            iconColor: .clSky,
            title: "iCloud Sync",
            body: "Turn on iCloud Sync in Settings to keep documents on all your iPhones and iPads. Close and reopen ContractLens after switching it on or off; your existing documents come with you."
        ),
        HelpItem(
            icon: "faceid",
            iconColor: .clNavy,
            title: "App Lock",
            body: "Turn on App Lock in Settings to require Face ID, Touch ID, or your passcode each time ContractLens opens."
        ),
        HelpItem(
            icon: "trash.fill",
            iconColor: .clRiskHigh,
            title: "Delete Everything",
            body: "Settings → Data → Delete All Documents removes every document and analysis (on all devices, if iCloud Sync is on). This can't be undone."
        )
    ]}

    private var requirementItems: [HelpItem] {[
        HelpItem(
            icon: "apple.intelligence",
            iconColor: Color(red: 0.6, green: 0.3, blue: 0.9),
            title: "Which Devices Work?",
            body: "Analysis uses Apple Intelligence, so it needs an iPhone 15 Pro, iPhone 15 Pro Max, any iPhone 16 or newer, or an iPad or Mac with an M1 chip or later, with Apple Intelligence turned on in Settings → Apple Intelligence & Siri. On other devices you can still import and read documents, but not analyze them."
        ),
        HelpItem(
            icon: "arrow.down.circle.fill",
            iconColor: .clSky,
            title: "\"Apple Intelligence Is Getting Ready\"",
            body: "Right after you turn on Apple Intelligence, your device downloads its model in the background. Keep it on Wi-Fi and charging; ContractLens is ready as soon as the download finishes."
        ),
        HelpItem(
            icon: "checkmark.seal.fill",
            iconColor: .clRiskLow,
            title: "Everything Is Included",
            body: "ContractLens is a one-time purchase from the App Store. There are no subscriptions, no in-app purchases, and no limits: analyze as many contracts as you like, see every clause, share reports, and use iCloud Sync."
        ),
        HelpItem(
            icon: "wifi.slash",
            iconColor: .clSlate,
            title: "Works Offline",
            body: "Analysis runs on your device, so it works without an internet connection once Apple Intelligence is set up."
        )
    ]}

    private var privacyItems: [HelpItem] {[
        HelpItem(
            icon: "iphone.and.arrow.forward",
            iconColor: .clNavy,
            title: "100% On-Device AI",
            body: "All analysis is done by Apple's on-device Foundation Models running locally on your iPhone or iPad. Your documents are never sent to any server — not ours, not Apple's, not anyone's."
        ),
        HelpItem(
            icon: "lock.fill",
            iconColor: .clRiskLow,
            title: "No Account Required",
            body: "ContractLens doesn't require you to create an account or log in. Your documents are stored only on your device (and optionally in your personal iCloud, if you enable sync)."
        ),
        HelpItem(
            icon: "externaldrive.fill",
            iconColor: .clSky,
            title: "Where Your Data Lives",
            body: "Documents and analyses are stored in your device's private SwiftData store. With iCloud Sync turned on, data is stored in your personal iCloud container — only you can access it."
        ),
        HelpItem(
            icon: "exclamationmark.shield.fill",
            iconColor: .clRiskMedium,
            title: "Legal Disclaimer",
            body: "ContractLens provides AI-generated analysis for informational purposes only. It is not legal advice. Always consult a qualified lawyer before making decisions based on any contract analysis."
        )
    ]}
}

// MARK: - Help Item Model

struct HelpItem {
    let icon: String
    let iconColor: Color
    let title: String
    let body: String
}

// MARK: - Help Item Row

private struct HelpItemRow: View {
    let item: HelpItem
    @State private var isExpanded = false

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                isExpanded.toggle()
            }
        } label: {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Image(systemName: item.icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(item.iconColor)
                        .frame(width: 28, height: 28)
                        .background(item.iconColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

                    Text(item.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.clNavy)

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.caption2.bold())
                        .foregroundStyle(.clSlate.opacity(0.5))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: isExpanded)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                if isExpanded {
                    Text(item.body)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Preview

#Preview {
    NavigationStack {
        HelpView()
    }
}
