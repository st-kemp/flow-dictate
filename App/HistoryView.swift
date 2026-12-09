import SwiftUI
import UIKit

struct HistoryView: View {
    @EnvironmentObject private var dictation: DictationController
    @State private var entries: [HistoryEntry] = []
    @State private var query = ""
    @State private var confirmClear = false
    @State private var copiedID: String?

    private var filtered: [HistoryEntry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return entries }
        return entries.filter { $0.text.localizedCaseInsensitiveContains(q) || $0.raw.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        List {
            if filtered.isEmpty {
                Text(entries.isEmpty ? "Your dictations will show up here." : "No matches.")
                    .foregroundStyle(Color.secondary)
            }
            ForEach(filtered) { entry in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(entry.date, format: .dateTime.month().day().hour().minute())
                        Text("· " + (WritingStyle(rawValue: entry.style)?.title ?? entry.style))
                        if entry.usedAI { Image(systemName: "sparkles") }
                        Spacer()
                    }
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                    Text(entry.text).textSelection(.enabled)
                    DisclosureGroup("Raw transcript") {
                        Text(entry.raw).font(.callout).foregroundStyle(Color.secondary).textSelection(.enabled)
                    }
                    .font(.caption)
                    HStack(spacing: 16) {
                        Button {
                            UIPasteboard.general.string = entry.text
                            copiedID = entry.id
                        } label: {
                            Label(copiedID == entry.id ? "Copied" : "Copy", systemImage: "doc.on.doc")
                        }
                        ShareLink(item: entry.text) { Label("Share", systemImage: "square.and.arrow.up") }
                    }
                    .buttonStyle(.borderless)
                    .font(.callout)
                }
                .padding(.vertical, 4)
            }
        }
        .searchable(text: $query)
        .navigationTitle("History")
        .toolbar {
            Button("Clear all", role: .destructive) { confirmClear = true }
                .disabled(entries.isEmpty)
        }
        .confirmationDialog("Delete all history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) {
                HistoryStore.clear()
                entries = []
            }
        }
        .onAppear { entries = HistoryStore.load() }
        .onChange(of: dictation.resultCounter) { _, _ in entries = HistoryStore.load() }
    }
}
