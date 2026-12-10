import SwiftUI
import FlowCleanup

/// Type or paste a transcript (or use the last dictation) and see the rules-only result and the
/// Apple Intelligence result one under the other.
struct CleanupLabView: View {
    let initialRaw: String
    @AppStorage(Prefs.spokenPunctuation) private var spokenPunctuation = true
    @State private var raw = ""
    @State private var rules = ""
    @State private var ai = ""
    @State private var aiStatus = ""
    @State private var running = false

    static let samples = [
        "um so book a table for four no wait five people at seven thirty",
        "the price is 49 dollars no wait 59 dollars",
        "thanks for the update i'll review it tomorrow scratch that",
        "things to pack for the trip bullet point passport and boarding pass bullet point phone charger bullet point snacks for the flight",
        "for the launch we need three things first finalize the pricing page second get legal to approve the terms and third schedule the announcement email for monday morning also don't forget to tell support",
        "hey mike um just wanted to follow up on the invoice from last month i sent it over on the third and i haven't heard anything back no wait actually i think i sent it to the old address so let me resend it today thanks so much talk soon stephen",
        "so the main thing from today's meeting is that we're moving the launch from march to april because the design team needs more time on the marketing side we don't need to change much but we will have to push back the press release by a month i talked to jessica and she's fine with that",
    ]

    var body: some View {
        Form {
            Section("Raw transcript") {
                TextEditor(text: $raw)
                    .frame(minHeight: 120)
                Menu("Load a sample") {
                    ForEach(Self.samples, id: \.self) { sample in
                        Button(String(sample.prefix(48)) + "…") { raw = sample }
                    }
                }
            }
            Section {
                Button {
                    Task { await run() }
                } label: {
                    Label(running ? "Cleaning…" : "Run cleanup", systemImage: "wand.and.stars")
                }
                .disabled(running || raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Section("Rules only") {
                Text(rules.isEmpty ? "—" : rules)
                    .textSelection(.enabled)
            }
            Section("Apple Intelligence") {
                Text(ai.isEmpty ? "—" : ai)
                    .textSelection(.enabled)
                if !aiStatus.isEmpty {
                    Text(aiStatus)
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
            }
        }
        .navigationTitle("Test cleanup")
        .onAppear {
            if raw.isEmpty { raw = initialRaw.isEmpty ? Self.samples[0] : initialRaw }
        }
    }

    private func run() async {
        running = true
        rules = TextPipeline.rules(raw, spokenPunctuation: spokenPunctuation)
        ai = ""
        aiStatus = "Running the on-device model…"
        let result = await LLMPolisher.polish(raw: raw, spokenCommands: spokenPunctuation,
                                              instructions: PromptChoice.current.instructions)
        ai = result.text ?? ""
        aiStatus = result.status
        running = false
    }
}

struct CompareBlock: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.bold())
                .foregroundStyle(Color.secondary)
            Text(text.isEmpty ? "—" : text)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
