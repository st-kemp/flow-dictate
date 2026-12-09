import Foundation

/// One row of the diagnostics report (app screen, keyboard panel, exported text).
struct DiagLine: Identifiable {
    enum Status { case ok, warn, bad, info }
    let id = UUID()
    let label: String
    let value: String
    var status: Status = .info
}

/// Facts about how the app and the keyboard share data in this install, for debugging sideloaded builds.
/// Both processes run the same code: each writes a small probe file in the shared container and looks for the other's.
enum Diagnostics {
    static var role: String { (Bundle.main.bundleIdentifier ?? "").hasSuffix(".keyboard") ? "keyboard" : "app" }
    static var peerRole: String { role == "app" ? "keyboard" : "app" }

    /// Writes this process's probe and reads it back. True when the shared container really works for this process.
    @discardableResult
    static func writeOwnProbe() -> Bool {
        let token = UUID().uuidString
        let wrote = SharedFiles.write("probe-" + role + ".json", [
            "time": Date().timeIntervalSince1970,
            "bundle": Bundle.main.bundleIdentifier ?? "",
            "group": SharedContainer.resolved.groupID ?? "",
            "token": token,
        ])
        return wrote && (SharedFiles.read("probe-" + role + ".json")?["token"] as? String) == token
    }

    static func peerProbe() -> (age: TimeInterval, bundle: String, group: String)? {
        guard let d = SharedFiles.read("probe-" + peerRole + ".json"), let t = d["time"] as? Double else { return nil }
        return (Date().timeIntervalSince1970 - t, d["bundle"] as? String ?? "?", d["group"] as? String ?? "")
    }

    /// Identity and App Group lines, the same in app and keyboard.
    static func baseLines() -> [DiagLine] {
        let c = SharedContainer.resolved
        var lines: [DiagLine] = []
        lines.append(DiagLine(label: "This process", value: role + " (" + (Bundle.main.bundleIdentifier ?? "?") + ")"))
        lines.append(DiagLine(label: "App Group configured", value: AppConfig.appGroupID))
        lines.append(DiagLine(label: "Groups in provisioning profile",
                              value: c.embeddedGroups.isEmpty ? "none (no profile, or no App Groups entitlement)" : c.embeddedGroups.joined(separator: ", "),
                              status: c.embeddedGroups.isEmpty ? .warn : .info))
        lines.append(DiagLine(label: "App Group in use", value: c.groupID ?? "none reachable",
                              status: c.isShared ? .ok : .bad))
        let selfOK = c.isShared ? writeOwnProbe() : false
        lines.append(DiagLine(label: "Shared write/read from " + role,
                              value: selfOK ? "works" : (c.isShared ? "container found but write/read failed" : "no shared container"),
                              status: selfOK ? .ok : .bad))
        if let peer = peerProbe() {
            let same = peer.group == (c.groupID ?? "")
            lines.append(DiagLine(label: "Seen from " + peerRole,
                                  value: "wrote " + format(peer.age) + " ago (" + peer.bundle + ", group " + (peer.group.isEmpty ? "none" : peer.group) + ")",
                                  status: same ? .ok : .bad))
        } else {
            lines.append(DiagLine(label: "Seen from " + peerRole,
                                  value: c.isShared ? "nothing yet: open the " + peerRole + " once, or the groups differ" : "can't tell without a shared container",
                                  status: c.isShared ? .warn : .bad))
        }
        let store = HandoffStore()
        if c.isShared {
            lines.append(DiagLine(label: "Session state (shared file)", value: store.state.rawValue,
                                  status: store.state == .none ? .warn : .ok))
            lines.append(DiagLine(label: "App heartbeat age", value: store.heartbeatAge.map { format($0) } ?? "never written",
                                  status: (store.heartbeatAge ?? 99) < HandoffStore.staleAfter ? .ok : .warn))
        }
        lines.append(DiagLine(label: "iOS", value: ProcessInfo.processInfo.operatingSystemVersionString))
        return lines
    }

    static func format(_ seconds: TimeInterval) -> String {
        seconds < 120 ? String(format: "%.1f s", seconds) : String(format: "%.0f min", seconds / 60)
    }

    /// Plain text for Copy / Export.
    static func text(_ lines: [DiagLine], title: String) -> String {
        var out = "Flow Dictate diagnostics (" + title + ") " + ISO8601DateFormatter().string(from: Date()) + "\n"
        for l in lines {
            let mark: String
            switch l.status { case .ok: mark = "[ok]"; case .warn: mark = "[?]"; case .bad: mark = "[!!]"; case .info: mark = "    " }
            out += mark + " " + l.label + ": " + l.value + "\n"
        }
        return out
    }
}
