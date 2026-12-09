import UIKit

/// Opens the containing app (flowdictate://dictate) from the keyboard.
///
/// UIApplication.shared is unavailable in extensions, so this walks the responder chain to the UIApplication
/// instance and calls the non-deprecated open(_:options:completionHandler:) dynamically (it compiles with
/// APPLICATION_EXTENSION_API_ONLY). iOS 18 made the old openURL: selector always fail; iOS 26 only lets a keyboard
/// open URLs when Allow Full Access is on. The completion handler reports whether it really opened, and the
/// window scene and NSExtensionContext are tried as fallbacks.
enum AppOpener {
    /// from=keyboard makes the app show the short "Recording started" screen and switch back; host= is the app being
    /// typed in, when the keyboard can read it (not on iOS 26.4+, where the app finds it another way).
    static func dictateURL(from controller: UIInputViewController? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = AppConfig.urlScheme
        components.host = "dictate"
        var items = [
            URLQueryItem(name: "from", value: "keyboard"),
            URLQueryItem(name: "style", value: StyleStore.current.rawValue),
        ]
        if let controller, let host = hostBundleID(from: controller) { items.append(URLQueryItem(name: "host", value: host)) }
        components.queryItems = items
        return components.url
    }

    /// The host app's bundle id from the remote view controller, if this iOS version still exposes it. Checked with
    /// responds(to:) first: key-value coding on a missing key would raise an exception that can't be caught.
    static func hostBundleID(from controller: UIInputViewController) -> String? {
        let selector = NSSelectorFromString("_hostBundleID")
        guard let parent = controller.parent, parent.responds(to: selector),
              let value = parent.perform(selector)?.takeUnretainedValue() as? String,
              !value.isEmpty, value != "<null>", value != Bundle.main.bundleIdentifier else { return nil }
        return value
    }

    typealias OpenFunction = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, (@convention(block) (Bool) -> Void)?) -> Void
    typealias SceneOpenFunction = @convention(c) (AnyObject, Selector, NSURL, AnyObject?, (@convention(block) (Bool) -> Void)?) -> Void

    static func open(_ url: URL, from controller: UIInputViewController, completion: @escaping (Bool) -> Void) {
        var done = false
        let finish: (Bool) -> Void = { ok in
            DispatchQueue.main.async {
                guard !done else { return }
                done = true
                completion(ok)
            }
        }
        // Some iOS versions never call back when they refuse: report failure after 2 s so the user sees why.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { finish(false) }
        openWithApplication(url, from: controller) { ok in
            if ok { return finish(true) }
            openWithScene(url, from: controller) { ok in
                if ok { return finish(true) }
                guard let context = controller.extensionContext else { return finish(false) }
                context.open(url) { ok in finish(ok) }
            }
        }
    }

    private static let selector = NSSelectorFromString("openURL:options:completionHandler:")

    private static func application(from responder: UIResponder) -> UIResponder? {
        var current: UIResponder? = responder
        while let candidate = current {
            if candidate.isKind(of: UIApplication.self) { return candidate }
            current = candidate.next
        }
        return nil
    }

    private static func openWithApplication(_ url: URL, from controller: UIInputViewController, completion: @escaping (Bool) -> Void) {
        guard let app = application(from: controller) ?? controller.view.window.flatMap({ application(from: $0) }),
              app.responds(to: selector) else { return completion(false) }
        let open = unsafeBitCast(app.method(for: selector), to: OpenFunction.self)
        var called = false
        let block: @convention(block) (Bool) -> Void = { ok in
            guard !called else { return }
            called = true
            completion(ok)
        }
        open(app, selector, url as NSURL, NSDictionary(), block)
    }

    private static func openWithScene(_ url: URL, from controller: UIInputViewController, completion: @escaping (Bool) -> Void) {
        guard let scene = controller.view.window?.windowScene, scene.responds(to: selector) else { return completion(false) }
        let open = unsafeBitCast(scene.method(for: selector), to: SceneOpenFunction.self)
        let block: @convention(block) (Bool) -> Void = { ok in completion(ok) }
        open(scene, selector, url as NSURL, nil, block)
    }
}
