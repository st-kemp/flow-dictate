import UIKit

/// Learns which app the keyboard was used in, so Flow Dictate can switch back to it once recording has started.
///
/// Since iOS 26.4 the keyboard extension can no longer read its host's bundle id. UIKit in this app still receives the
/// remote keyboard's source bundle in _UIRemoteKeyboards.currentState about a second after the keyboard opens the app;
/// it is observed from launch, because the value is cleared once processed. This is a UIKit implementation detail, not
/// API (fine for a sideloaded app); every step is checked at runtime and the observer stays inert if one is missing.
final class HostAppObserver: NSObject {
    static let shared = HostAppObserver()

    private(set) var isAvailable = false
    private(set) var lastBundle: String?
    private(set) var lastObservedAt: Date?
    private var remoteKeyboards: NSObject?
    private var waiters: [UUID: (since: Date, done: (String?) -> Void)] = [:]

    func start() {
        guard remoteKeyboards == nil else { return }
        guard let cls = NSClassFromString("_UIRemoteKeyboards") as AnyObject? else { return }
        let sharedSelector = NSSelectorFromString("sharedRemoteKeyboards")
        guard cls.responds(to: sharedSelector),
              let shared = cls.perform(sharedSelector)?.takeUnretainedValue() as? NSObject,
              shared.responds(to: NSSelectorFromString("currentState")) else { return }
        remoteKeyboards = shared
        shared.addObserver(self, forKeyPath: "currentState", options: [.new, .initial], context: nil)
        isAvailable = true
    }

    func waitForHost(since: Date, timeout: TimeInterval, completion: @escaping (String?) -> Void) {
        if let bundle = lastBundle, let at = lastObservedAt, at >= since { return completion(bundle) }
        guard isAvailable else { return completion(nil) }
        let id = UUID()
        waiters[id] = (since, completion)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.waiters.removeValue(forKey: id)?.done(nil)
        }
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?,
                               context: UnsafeMutableRawPointer?) {
        let state = change?[.newKey] as? NSObject
        let selector = NSSelectorFromString("sourceBundleIdentifier")
        let bundle = state?.responds(to: selector) == true ? state?.perform(selector)?.takeUnretainedValue() as? String : nil
        DispatchQueue.main.async { self.record(bundle) }
    }

    private func record(_ raw: String?) {
        guard let bundle = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !bundle.isEmpty,
              bundle != Bundle.main.bundleIdentifier, !bundle.hasPrefix(Bundle.main.bundleIdentifier ?? "~") else { return }
        let now = Date()
        lastBundle = bundle
        lastObservedAt = now
        for (id, waiter) in waiters where now >= waiter.since {
            waiters.removeValue(forKey: id)
            waiter.done(bundle)
        }
    }
}

/// Switches back to the app the user was typing in. Order of attempts, each checked at runtime so none can crash:
///  1. LSApplicationWorkspace openApplicationWithBundleID: (private LaunchServices API; may be refused by the sandbox)
///  2. the app's own URL scheme (a small table of common apps), through the normal UIApplication.open
///  3. otherwise the screen tells the user to swipe back.
@MainActor
enum HostReturn {
    struct Report {
        var bundle: String?
        var source: String
        var steps: [String]
        var returned: Bool

        var summary: String {
            (returned ? "Switched back" : "Couldn't switch back") + " (" + (bundle ?? "host app unknown") + "; " + source + "): " + steps.joined(separator: ", ")
        }
    }

    static let schemes: [String: String] = [
        "com.apple.MobileSMS": "sms:", "com.apple.mobilenotes": "mobilenotes://", "com.apple.mobilemail": "message://",
        "com.apple.reminders": "x-apple-reminderkit://", "com.apple.mobilecal": "calshow://",
        "net.whatsapp.WhatsApp": "whatsapp://", "com.tinyspeck.chatlyio": "slack://", "ph.telegra.Telegraph": "tg://",
        "com.google.Gmail": "googlegmail://", "com.microsoft.Office.Outlook": "ms-outlook://",
        "com.hammerandchisel.discord": "discord://", "notion.id": "notion://", "com.openai.chat": "chatgpt://",
        "com.facebook.Messenger": "fb-messenger://", "com.atebits.Tweetie2": "twitter://", "com.burbn.instagram": "instagram://",
        "com.google.chrome.ios": "googlechrome://", "com.microsoft.Office.Word": "ms-word://",
        "md.obsidian": "obsidian://", "com.culturedcode.ThingsiPhone": "things://", "com.linkedin.LinkedIn": "linkedin://",
    ]

    static func attempt(hostHint: String?, startedAt: Date) async -> Report {
        var steps: [String] = []
        var bundle = hostHint?.trimmingCharacters(in: .whitespaces)
        var source = "keyboard hint"
        if bundle == nil || bundle?.isEmpty == true || bundle == "<null>" {
            bundle = nil
            source = "UIKit remote keyboard state"
            bundle = await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
                HostAppObserver.shared.waitForHost(since: startedAt.addingTimeInterval(-3), timeout: 1.5) { c.resume(returning: $0) }
            }
            if !HostAppObserver.shared.isAvailable { steps.append("remote-keyboard observer unavailable") }
        }
        guard let bundle else {
            steps.append("no host bundle id")
            return Report(bundle: nil, source: source, steps: steps, returned: false)
        }

        if openViaWorkspace(bundle) {
            steps.append("LaunchServices open accepted")
            return Report(bundle: bundle, source: source, steps: steps, returned: true)
        }
        steps.append("LaunchServices open refused")

        if let scheme = schemes[bundle], let url = URL(string: scheme) {
            let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                UIApplication.shared.open(url, options: [:]) { c.resume(returning: $0) }
            }
            steps.append(ok ? "opened \(scheme)" : "\(scheme) refused")
            if ok { return Report(bundle: bundle, source: source, steps: steps, returned: true) }
        } else {
            steps.append("no URL scheme known for this app")
        }
        return Report(bundle: bundle, source: source, steps: steps, returned: false)
    }

    private static func openViaWorkspace(_ bundle: String) -> Bool {
        guard let cls = NSClassFromString("LSApplicationWorkspace") as AnyObject?,
              cls.responds(to: NSSelectorFromString("defaultWorkspace")),
              let workspace = cls.perform(NSSelectorFromString("defaultWorkspace"))?.takeUnretainedValue() as? NSObject else { return false }
        let selector = NSSelectorFromString("openApplicationWithBundleID:")
        guard workspace.responds(to: selector) else { return false }
        typealias Function = @convention(c) (AnyObject, Selector, NSString) -> Bool
        return unsafeBitCast(workspace.method(for: selector), to: Function.self)(workspace, selector, bundle as NSString)
    }
}
