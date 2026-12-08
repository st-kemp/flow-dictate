import UIKit

/// Flow keyboard. Keyboard extensions cannot record audio, so Dictate opens the app
/// (flowdictate://dictate) and the result comes back through the App Group or the clipboard.
final class KeyboardViewController: UIInputViewController {
    private let store = HandoffStore()
    private let statusLabel = UILabel()
    private let insertButton = UIButton(type: .system)
    private let micButton = UIButton(type: .system)
    private let globeButton = UIButton(type: .system)
    private var observers: [DarwinObserver] = []
    private var pollTimer: Timer?
    private var deleteTimer: Timer?
    private var shownRecordingState: Bool?

    private static let consumedKey = "fd.consumedID"
    private static let freshWindow: TimeInterval = 180

    override func viewDidLoad() {
        super.viewDidLoad()
        buildLayout()
        observers = [
            DarwinObserver(name: DarwinName.dictationFinished) { [weak self] in self?.dictationFinished() },
            DarwinObserver(name: DarwinName.stateChanged) { [weak self] in self?.refreshState() },
        ]
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshState()
        insertFreshDictation()
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(timeInterval: 1, target: self, selector: #selector(refreshState), userInfo: nil, repeats: true)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pollTimer?.invalidate()
        pollTimer = nil
        stopDeleteRepeat()
    }

    override func viewWillLayoutSubviews() {
        globeButton.isHidden = !needsInputModeSwitchKey
        super.viewWillLayoutSubviews()
    }

    // MARK: - Dictation handoff

    @objc private func micTapped() {
        if store.isRecording {
            DarwinNotifier.post(DarwinName.stopRequested)
            statusLabel.text = "Finishing…"
            return
        }
        guard let url = URL(string: AppConfig.urlScheme + "://dictate") else { return }
        if !openURL(url) {
            statusLabel.text = "Open the Flow Dictate app to dictate"
        }
    }

    @objc private func insertTapped() {
        if let entry = store.latest() {
            insert(entry.text)
            markConsumed(entry)
            statusLabel.text = "Inserted last dictation"
        } else if hasFullAccess, let text = UIPasteboard.general.string, !text.isEmpty {
            insert(text)
            statusLabel.text = "Inserted from clipboard"
        } else {
            statusLabel.text = hasFullAccess ? "Nothing to insert yet" : "Turn on Full Access to insert from clipboard"
        }
    }

    /// Inserts a dictation only once, and only if it is recent.
    @discardableResult
    private func insertFreshDictation() -> Bool {
        guard let entry = store.latest(),
              entry.age < Self.freshWindow, entry.age > -5,
              UserDefaults.standard.string(forKey: Self.consumedKey) != entry.id else { return false }
        insert(entry.text)
        markConsumed(entry)
        statusLabel.text = "Inserted dictation"
        return true
    }

    private func dictationFinished() {
        refreshState()
        guard view.window != nil else { return } // not on screen: viewWillAppear handles it
        if insertFreshDictation() { return }
        // App Group unavailable (free signing): fall back to the clipboard the app just filled.
        if hasFullAccess, let text = UIPasteboard.general.string, !text.isEmpty {
            insert(text)
            statusLabel.text = "Inserted from clipboard"
        }
    }

    private func markConsumed(_ entry: HandoffEntry) {
        UserDefaults.standard.set(entry.id, forKey: Self.consumedKey)
    }

    private func insert(_ text: String) {
        if let before = textDocumentProxy.documentContextBeforeInput, let last = before.last,
           !last.isWhitespace, !text.hasPrefix(" ") {
            textDocumentProxy.insertText(" ")
        }
        textDocumentProxy.insertText(text)
    }

    @objc private func refreshState() {
        let recording = store.isRecording
        guard recording != shownRecordingState else { return }
        shownRecordingState = recording
        var config = micButton.configuration ?? .filled()
        config.title = recording ? "Stop & insert" : "Dictate"
        config.image = UIImage(systemName: recording ? "stop.fill" : "mic.fill")
        config.baseBackgroundColor = recording ? .systemRed : .systemBlue
        config.baseForegroundColor = .white
        micButton.configuration = config
        if recording {
            statusLabel.text = "Listening in Flow Dictate…"
        } else {
            statusLabel.text = hasFullAccess ? "Flow" : "Flow · Full Access off (no clipboard fallback)"
        }
    }

    /// Third-party keyboards open their containing app by walking the responder chain to the
    /// UIApplication instance (UIApplication.shared is unavailable in extensions). The call is made
    /// dynamically so it compiles with APPLICATION_EXTENSION_API_ONLY and works on iOS 17 and 18+.
    private func openURL(_ url: URL) -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                let selector = NSSelectorFromString("openURL:options:completionHandler:")
                guard application.responds(to: selector), let imp = application.method(for: selector) else { return false }
                typealias OpenURLFunction = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                let open = unsafeBitCast(imp, to: OpenURLFunction.self)
                open(application, selector, url as NSURL, NSDictionary(), nil)
                return true
            }
            responder = current.next
        }
        return false
    }

    // MARK: - Keys

    @objc private func spaceTapped() { textDocumentProxy.insertText(" ") }
    @objc private func returnTapped() { textDocumentProxy.insertText("\n") }

    @objc private func deleteDown() {
        textDocumentProxy.deleteBackward()
        deleteTimer?.invalidate()
        deleteTimer = Timer.scheduledTimer(timeInterval: 0.45, target: self, selector: #selector(startDeleteRepeat), userInfo: nil, repeats: false)
    }

    @objc private func startDeleteRepeat() {
        deleteTimer = Timer.scheduledTimer(timeInterval: 0.08, target: self, selector: #selector(deleteRepeatTick), userInfo: nil, repeats: true)
    }

    @objc private func deleteRepeatTick() { textDocumentProxy.deleteBackward() }
    @objc private func deleteUp() { stopDeleteRepeat() }

    private func stopDeleteRepeat() {
        deleteTimer?.invalidate()
        deleteTimer = nil
    }

    // MARK: - Layout

    private func buildLayout() {
        let height = view.heightAnchor.constraint(equalToConstant: 216)
        height.priority = UILayoutPriority(999)
        height.isActive = true

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel
        statusLabel.adjustsFontSizeToFitWidth = true
        statusLabel.minimumScaleFactor = 0.7

        style(insertButton, title: "Insert last", symbol: "text.insert", action: #selector(insertTapped))
        insertButton.setContentHuggingPriority(.required, for: .horizontal)
        insertButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        style(micButton, title: "Dictate", symbol: "mic.fill", action: #selector(micTapped))

        style(globeButton, title: nil, symbol: "globe", action: nil)
        globeButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)

        let space = UIButton(type: .system)
        style(space, title: "space", symbol: nil, action: #selector(spaceTapped))
        let ret = UIButton(type: .system)
        style(ret, title: "return", symbol: nil, action: #selector(returnTapped))
        let delete = UIButton(type: .system)
        style(delete, title: nil, symbol: "delete.left", action: nil)
        delete.addTarget(self, action: #selector(deleteDown), for: .touchDown)
        delete.addTarget(self, action: #selector(deleteUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        let top = UIStackView(arrangedSubviews: [statusLabel, insertButton])
        top.spacing = 8
        top.alignment = .center

        let bottom = UIStackView(arrangedSubviews: [globeButton, space, delete, ret])
        bottom.spacing = 6
        bottom.distribution = .fill

        let stack = UIStackView(arrangedSubviews: [top, micButton, bottom])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),
            top.heightAnchor.constraint(equalToConstant: 34),
            bottom.heightAnchor.constraint(equalToConstant: 46),
            globeButton.widthAnchor.constraint(equalToConstant: 48),
            delete.widthAnchor.constraint(equalToConstant: 56),
            ret.widthAnchor.constraint(equalToConstant: 84),
        ])
    }

    private func style(_ button: UIButton, title: String?, symbol: String?, action: Selector?) {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(white: 0.36, alpha: 1) : .white
        }
        config.baseForegroundColor = .label
        config.title = title
        if let symbol {
            config.image = UIImage(systemName: symbol)
            config.imagePadding = 6
        }
        config.cornerStyle = .medium
        button.configuration = config
        if let action { button.addTarget(self, action: action, for: .touchUpInside) }
    }
}
