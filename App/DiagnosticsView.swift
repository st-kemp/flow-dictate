import SwiftUI
import UIKit

/// App Group, session and handoff checks, with an export for sharing when something doesn't work (see
/// docs/app-groups-sideloading.md).
struct DiagnosticsView: View {
    @EnvironmentObject private var dictation: DictationController
    @State private var copied = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let lines = dictation.diagnosticLines
            let report = Diagnostics.text(lines, title: "app")
            List {
                Section {
                    ForEach(lines) { line in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.label).font(.caption).foregroundStyle(Color.secondary)
                            Text(mark(line.status) + line.value).font(.callout.monospaced())
                        }
                    }
                } footer: {
                    Text("Keep the Flow keyboard open in another app and press Ping keyboard to test the Darwin round trip. Keyboard lines appear after the keyboard has been used once (long-press its status line to see its own panel).")
                }
                Section {
                    Button("Ping keyboard") { dictation.pingKeyboard() }
                    Button(copied ? "Copied" : "Copy report") {
                        UIPasteboard.general.string = report
                        copied = true
                    }
                    ShareLink(item: report) { Label("Export report", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .navigationTitle("Diagnostics")
        .accessibilityIdentifier("diagnosticsView")
    }

    private func mark(_ s: DiagLine.Status) -> String {
        switch s { case .ok: return "✅ "; case .warn: return "⚠️ "; case .bad: return "❌ "; case .info: return "" }
    }
}
