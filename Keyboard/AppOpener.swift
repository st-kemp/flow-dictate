import UIKit

/// Opens the containing app (flowdictate://dictate) from the keyboard.
///
/// UIApplication.shared is unavailable in extensions, so this walks the responder chain to the UIApplication
/// instance and calls the non-deprecated open(_:options:completionHandler:) dynamically (it compiles with
/// APPLICATION_EXTENSION_API_ONLY). iOS 18 made the old openURL: selector always fail; iOS 26 only lets a keyboard
/// open URLs when Allow Full Access is on. The completion handler reports whether it really opened, and the
/// window scene and NSExtensionContext are tried as fallbacks.
enum AppOpener {
    static func dictateURL() -> URL? {
        var components = URLComponents()
        components.scheme = AppConfig.urlScheme
        components.host = "dictate"
        components.queryItems = [URLQueryItem(name: "style", value: StyleStore.current.rawValue)]
        return components.url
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
