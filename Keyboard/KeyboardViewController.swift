import UIKit

/// Flow keyboard: a full QWERTY keyboard with a dictation button.
///
/// Keyboard extensions cannot record audio, so dictation runs in the containing app:
/// - No session yet: the waveform button opens the app (flowdictate://dictate), which starts a background audio
///   session and starts recording. The user goes back with the ◀︎ link in the status bar.
/// - Session active: the button starts / stops recording with Darwin notifications without leaving the current app.
/// - The app writes the cleaned text + an id to the App Group and posts dictationFinished; the keyboard inserts it
///   once (consumed ids are remembered). Without the App Group, the clipboard with a result marker is used.
final class KeyboardViewController: UIInputViewController {
    private enum Layer { case letters, numbers, symbols }
    private enum Shift { case off, once, locked }

    private let store = HandoffStore()
    private var observers: [DarwinObserver] = []
    private var pollTimer: Timer?
    private var deleteTimer: Timer?
    private var startFallbackTimer: Timer?

    private var layer: Layer = .letters
    private var shift: Shift = .once
    private var lastShiftTap = Date.distantPast
    private var shownState: SessionState?
    private var insertedUntil = Date.distantPast
    private var transientMessage: (text: String, until: Date)?

    private let topBar = UIView()
    private let menuButton = UIButton(type: .system)
    private let statusLabel = UILabel()
    private let micButton = UIButton(type: .custom)
    private let micCircle = UIView()
    private let micIcon = UIImageView()
    private let micSpinner = UIActivityIndicatorView(style: .medium)
    private let keysStack = UIStackView()
    private let menuPanel = UIStackView()
    private var letterButtons: [UIButton] = []
    private var shiftButton: UIButton?

    private static let consumedKey = "fd.consumedIDs"
    private static let freshWindow: TimeInterval = 180

    private static let keyColor = UIColor(white: 0.27, alpha: 1)
    private static let specialKeyColor = UIColor(white: 0.17, alpha: 1)
    private static let background = UIColor(white: 0.11, alpha: 1)

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = Self.background
        buildLayout()
        rebuildKeys()
        observers = [
            DarwinObserver(name: DarwinName.dictationFinished) { [weak self] in self?.dictationFinished() },
            DarwinObserver(name: DarwinName.stateChanged) { [weak self] in self?.refreshState() },
        ]
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshState(force: true)
        insertFreshDictation()
        updateAutoShift()
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.refreshState() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pollTimer?.invalidate()
        pollTimer = nil
        startFallbackTimer?.invalidate()
        stopDeleteRepeat()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        insertFreshDictation()
        updateAutoShift()
    }

    // MARK: - Dictation

    @objc private func micTapped() {
        hideMenu()
        switch store.state {
        case .recording:
            DarwinNotifier.post(DarwinName.stopRequested)
            showProcessing()
        case .processing:
            break
        case .ready:
            DarwinNotifier.post(DarwinName.startRequested)
            flash("Starting…", seconds: 2)
            // If the app doesn't pick it up (suspended), open it instead.
            startFallbackTimer?.invalidate()
            startFallbackTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
                guard let self, self.store.state != .recording else { return }
                self.openApp()
            }
        case .none:
            openApp()
        }
    }

    private func openApp() {
        guard let url = AppOpener.dictateURL() else { return }
        flash("Opening Flow Dictate…", seconds: 3)
        AppOpener.open(url, from: self) { [weak self] opened in
            guard let self, !opened, self.store.state != .recording else { return }
            self.flash(self.hasFullAccess
                ? "Couldn't open the app. Open Flow Dictate to dictate."
                : "Turn on Allow Full Access for Flow (iOS 26 needs it to open the app)", seconds: 6)
        }
    }

    private func dictationFinished() {
        refreshState(force: true)
        guard view.window != nil else { return } // not on screen: viewWillAppear handles it
        insertFreshDictation()
    }

    /// Inserts a fresh result once: from the App Group, else from the marked clipboard (needs Full Access).
    @discardableResult
    private func insertFreshDictation() -> Bool {
        var candidates: [HandoffEntry] = []
        if let entry = store.latest() { candidates.append(entry) }
        if hasFullAccess, let entry = PasteboardHandoff.read() { candidates.append(entry) }
        for entry in candidates where entry.age < Self.freshWindow && entry.age > -5 && !isConsumed(entry.id) {
            markConsumed(entry.id)
            insert(entry.text)
            insertedUntil = Date().addingTimeInterval(2.5)
            refreshState(force: true)
            return true
        }
        return false
    }

    private func insertLast() {
        if let entry = store.latest() ?? (hasFullAccess ? PasteboardHandoff.read() : nil) {
            insert(entry.text)
            markConsumed(entry.id)
            flash("Inserted last dictation", seconds: 2)
        } else if hasFullAccess, let text = UIPasteboard.general.string, !text.isEmpty {
            insert(text)
            flash("Inserted from clipboard", seconds: 2)
        } else {
            flash(hasFullAccess ? "Nothing to insert yet" : "Turn on Full Access to insert from the clipboard", seconds: 3)
        }
    }

    private func isConsumed(_ id: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: Self.consumedKey) ?? []).contains(id)
    }

    private func markConsumed(_ id: String) {
        var ids = UserDefaults.standard.stringArray(forKey: Self.consumedKey) ?? []
        guard !ids.contains(id) else { return }
        ids.append(id)
        UserDefaults.standard.set(Array(ids.suffix(50)), forKey: Self.consumedKey)
    }

    private func insert(_ text: String) {
        if let before = textDocumentProxy.documentContextBeforeInput, let last = before.last,
           !last.isWhitespace, !text.hasPrefix(" ") {
            textDocumentProxy.insertText(" ")
        }
        textDocumentProxy.insertText(text)
    }

    // MARK: - State display

    private func flash(_ text: String, seconds: TimeInterval) {
        transientMessage = (text, Date().addingTimeInterval(seconds))
        refreshState(force: true)
    }

    private func showProcessing() {
        transientMessage = nil
        applyState(.processing)
    }

    private func refreshState() { refreshState(force: false) }

    private func refreshState(force: Bool) {
        let state = store.state
        if state == .recording { startFallbackTimer?.invalidate() }
        if !force && state == shownState && transientMessage == nil && Date() > insertedUntil { return }
        applyState(state)
    }

    private func applyState(_ state: SessionState) {
        shownState = state
        micCircle.layer.removeAnimation(forKey: "pulse")
        micSpinner.stopAnimating()
        micIcon.isHidden = false
        micCircle.backgroundColor = .white
        micIcon.tintColor = .black
        micIcon.image = UIImage(systemName: "waveform")
        var text: String
        switch state {
        case .none:
            text = hasFullAccess ? "Tap the waveform to dictate" : "Flow · turn on Full Access to dictate"
            micButton.accessibilityLabel = "Dictate"
        case .ready:
            text = "Session active · tap to record"
            micButton.accessibilityLabel = "Dictate"
        case .recording:
            text = "Listening… tap to stop"
            micCircle.backgroundColor = .systemRed
            micIcon.tintColor = .white
            micButton.accessibilityLabel = "Stop and insert"
            let pulse = CABasicAnimation(keyPath: "transform.scale")
            pulse.fromValue = 1.0
            pulse.toValue = 1.15
            pulse.duration = 0.6
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            micCircle.layer.add(pulse, forKey: "pulse")
        case .processing:
            text = "Cleaning up…"
            micIcon.isHidden = true
            micSpinner.color = .black
            micSpinner.startAnimating()
            micButton.accessibilityLabel = "Processing"
        }
        if Date() < insertedUntil {
            text = "Inserted ✓"
            if state != .recording && state != .processing { micIcon.image = UIImage(systemName: "checkmark") }
        }
        if let message = transientMessage {
            if Date() < message.until { text = message.text } else { transientMessage = nil }
        }
        statusLabel.text = text
    }

    // MARK: - Menu (writing style and extras)

    @objc private func menuTapped() {
        if menuPanel.isHidden { showMenu() } else { hideMenu() }
    }

    private func showMenu() {
        menuPanel.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let title = UILabel()
        title.text = "Writing style for AI cleanup"
        title.font = .preferredFont(forTextStyle: .footnote)
        title.textColor = .secondaryLabel
        menuPanel.addArrangedSubview(title)
        let current = StyleStore.current
        let styles = UIStackView()
        styles.axis = .horizontal
        styles.distribution = .fillEqually
        styles.spacing = 6
        for style in WritingStyle.allCases {
            let b = makeKey(title: style.title, color: style == current ? .white : Self.keyColor, font: .systemFont(ofSize: 14, weight: .semibold))
            if style == current { b.configuration?.baseForegroundColor = .black }
            b.accessibilityLabel = style.title + (style == current ? ", selected" : "")
            b.addAction(UIAction { [weak self] _ in
                StyleStore.current = style
                self?.hideMenu()
                self?.flash("Style: \(style.title)", seconds: 2)
            }, for: .touchUpInside)
            b.heightAnchor.constraint(equalToConstant: 44).isActive = true
            styles.addArrangedSubview(b)
        }
        menuPanel.addArrangedSubview(styles)
        let extras = UIStackView()
        extras.axis = .horizontal
        extras.distribution = .fillEqually
        extras.spacing = 6
        let insert = makeKey(title: "Insert last", color: Self.specialKeyColor, font: .systemFont(ofSize: 14))
        insert.addAction(UIAction { [weak self] _ in self?.hideMenu(); self?.insertLast() }, for: .touchUpInside)
        extras.addArrangedSubview(insert)
        if store.state == .ready {
            let end = makeKey(title: "End session", color: Self.specialKeyColor, font: .systemFont(ofSize: 14))
            end.addAction(UIAction { [weak self] _ in
                DarwinNotifier.post(DarwinName.endSessionRequested)
                self?.hideMenu()
            }, for: .touchUpInside)
            extras.addArrangedSubview(end)
        }
        let open = makeKey(title: "Open app", color: Self.specialKeyColor, font: .systemFont(ofSize: 14))
        open.addAction(UIAction { [weak self] _ in self?.hideMenu(); self?.openApp() }, for: .touchUpInside)
        extras.addArrangedSubview(open)
        extras.heightAnchor.constraint(equalToConstant: 44).isActive = true
        menuPanel.addArrangedSubview(extras)
        let style = WritingStyle.allCases.first { $0 == current }
        let hint = UILabel()
        hint.text = (style?.subtitle ?? "") + " · rules-only cleanup stays neutral"
        hint.font = .preferredFont(forTextStyle: .caption2)
        hint.textColor = .tertiaryLabel
        menuPanel.addArrangedSubview(hint)
        menuPanel.isHidden = false
        keysStack.isHidden = true
        menuButton.configuration?.image = UIImage(systemName: "xmark")
    }

    private func hideMenu() {
        guard !menuPanel.isHidden else { return }
        menuPanel.isHidden = true
        keysStack.isHidden = false
        menuButton.configuration?.image = UIImage(systemName: "line.3.horizontal")
    }

    // MARK: - Keys

    private static let letterRows: [[String]] = [
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
        ["z", "x", "c", "v", "b", "n", "m"],
    ]
    private static let numberRows: [[String]] = [
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
        ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""],
        [".", ",", "?", "!", "'"],
    ]
    private static let symbolRows: [[String]] = [
        ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="],
        ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"],
        [".", ",", "?", "!", "'"],
    ]

    private func rebuildKeys() {
        keysStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        letterButtons = []
        shiftButton = nil
        let rows: [[String]]
        switch layer {
        case .letters: rows = Self.letterRows
        case .numbers: rows = Self.numberRows
        case .symbols: rows = Self.symbolRows
        }

        // Row 1 and 2: character keys (row 2 inset on letters, like the system keyboard).
        for (index, row) in rows.prefix(2).enumerated() {
            let inset: CGFloat = (layer == .letters && index == 1) ? 0.05 : 0
            keysStack.addArrangedSubview(characterRow(row, inset: inset))
        }

        // Row 3: shift (or layer switch) + keys + delete.
        let row3 = UIStackView()
        row3.spacing = 6
        let left: UIButton
        switch layer {
        case .letters:
            left = makeKey(symbol: "shift", color: Self.specialKeyColor)
            left.accessibilityLabel = "Shift"
            left.addTarget(self, action: #selector(shiftTapped), for: .touchUpInside)
            shiftButton = left
        case .numbers:
            left = makeKey(title: "#+=", color: Self.specialKeyColor, font: .systemFont(ofSize: 16))
            left.addAction(UIAction { [weak self] _ in self?.setLayer(.symbols) }, for: .touchUpInside)
        case .symbols:
            left = makeKey(title: "123", color: Self.specialKeyColor, font: .systemFont(ofSize: 16))
            left.addAction(UIAction { [weak self] _ in self?.setLayer(.numbers) }, for: .touchUpInside)
        }
        let delete = makeKey(symbol: "delete.left", color: Self.specialKeyColor)
        delete.accessibilityLabel = "Delete"
        delete.addTarget(self, action: #selector(deleteDown), for: .touchDown)
        delete.addTarget(self, action: #selector(deleteUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        let middle = UIStackView(arrangedSubviews: rows[2].map { characterKey($0) })
        middle.spacing = 6
        middle.distribution = .fillEqually
        row3.addArrangedSubview(left)
        row3.addArrangedSubview(middle)
        row3.addArrangedSubview(delete)
        left.widthAnchor.constraint(equalTo: delete.widthAnchor).isActive = true
        left.widthAnchor.constraint(equalTo: row3.widthAnchor, multiplier: layer == .letters ? 0.12 : 0.14).isActive = true
        keysStack.addArrangedSubview(row3)

        // Row 4: 123/ABC, (globe when the system doesn't show one), space "Flow", return.
        let row4 = UIStackView()
        row4.spacing = 6
        let modeKey = makeKey(title: layer == .letters ? "123" : "ABC", color: Self.specialKeyColor, font: .systemFont(ofSize: 16))
        modeKey.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setLayer(self.layer == .letters ? .numbers : .letters)
        }, for: .touchUpInside)
        row4.addArrangedSubview(modeKey)
        modeKey.widthAnchor.constraint(equalTo: row4.widthAnchor, multiplier: 0.24).isActive = true
        if needsInputModeSwitchKey {
            let globe = makeKey(symbol: "globe", color: Self.specialKeyColor)
            globe.accessibilityLabel = "Next keyboard"
            globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
            row4.addArrangedSubview(globe)
            globe.widthAnchor.constraint(equalTo: row4.widthAnchor, multiplier: 0.11).isActive = true
        }
        let space = makeKey(title: "Flow", color: Self.keyColor, font: .systemFont(ofSize: 15))
        space.accessibilityLabel = "Space"
        space.addTarget(self, action: #selector(spaceTapped), for: .touchUpInside)
        row4.addArrangedSubview(space)
        let ret = makeKey(symbol: "return.left", color: Self.specialKeyColor)
        ret.accessibilityLabel = "Return"
        ret.addTarget(self, action: #selector(returnTapped), for: .touchUpInside)
        row4.addArrangedSubview(ret)
        ret.widthAnchor.constraint(equalTo: row4.widthAnchor, multiplier: 0.24).isActive = true
        keysStack.addArrangedSubview(row4)

        updateShiftAppearance()
    }

    private func characterRow(_ keys: [String], inset: CGFloat) -> UIView {
        let row = UIStackView(arrangedSubviews: keys.map { characterKey($0) })
        row.spacing = 6
        row.distribution = .fillEqually
        guard inset > 0 else { return row }
        let container = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: container.topAnchor),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            row.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            row.widthAnchor.constraint(equalTo: container.widthAnchor, multiplier: 1 - inset * 2),
        ])
        return container
    }

    private func characterKey(_ key: String) -> UIButton {
        let b = makeKey(title: key, color: Self.keyColor, font: .systemFont(ofSize: 22))
        b.accessibilityIdentifier = "key-" + key
        b.addAction(UIAction { [weak self] _ in self?.typeCharacter(key) }, for: .touchUpInside)
        if layer == .letters { letterButtons.append(b) }
        return b
    }

    private func typeCharacter(_ key: String) {
        let text = (layer == .letters && shift != .off) ? key.uppercased() : key
        textDocumentProxy.insertText(text)
        if shift == .once {
            shift = .off
            updateShiftAppearance()
        }
        if layer != .letters, key == "'" { setLayer(.letters) }
    }

    @objc private func shiftTapped() {
        let now = Date()
        if now.timeIntervalSince(lastShiftTap) < 0.35 {
            shift = .locked
        } else {
            shift = shift == .off ? .once : .off
        }
        lastShiftTap = now
        updateShiftAppearance()
    }

    private func updateShiftAppearance() {
        let upper = layer == .letters && shift != .off
        for b in letterButtons {
            guard let t = b.configuration?.title else { continue }
            b.configuration?.title = upper ? t.uppercased() : t.lowercased()
        }
        guard let shiftButton else { return }
        let name: String
        switch shift {
        case .off: name = "shift"
        case .once: name = "shift.fill"
        case .locked: name = "capslock.fill"
        }
        shiftButton.configuration?.image = UIImage(systemName: name)
        shiftButton.configuration?.baseBackgroundColor = shift == .off ? Self.specialKeyColor : UIColor(white: 0.85, alpha: 1)
        shiftButton.configuration?.baseForegroundColor = shift == .off ? .white : .black
    }

    /// Capitalize at the start of the text and after a sentence end.
    private func updateAutoShift() {
        guard layer == .letters, shift != .locked else { return }
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        let trimmed = before.trimmingCharacters(in: .whitespaces)
        let wantsCap = trimmed.isEmpty || before.hasSuffix("\n") ||
            ((trimmed.hasSuffix(".") || trimmed.hasSuffix("?") || trimmed.hasSuffix("!")) && before.hasSuffix(" "))
        let newShift: Shift = wantsCap ? .once : .off
        if newShift != shift {
            shift = newShift
            updateShiftAppearance()
        }
    }

    private func setLayer(_ newLayer: Layer) {
        layer = newLayer
        if newLayer == .letters { shift = .off }
        rebuildKeys()
        if newLayer == .letters { updateAutoShift() }
    }

    @objc private func spaceTapped() {
        // Double space types a period, like the system keyboard.
        if let before = textDocumentProxy.documentContextBeforeInput, before.hasSuffix(" "),
           let prev = before.dropLast().last, prev.isLetter || prev.isNumber {
            textDocumentProxy.deleteBackward()
            textDocumentProxy.insertText(". ")
        } else {
            textDocumentProxy.insertText(" ")
        }
        if layer != .letters { setLayer(.letters) } else { updateAutoShift() }
    }

    @objc private func returnTapped() {
        textDocumentProxy.insertText("\n")
        updateAutoShift()
    }

    @objc private func deleteDown() {
        textDocumentProxy.deleteBackward()
        deleteTimer?.invalidate()
        deleteTimer = Timer.scheduledTimer(timeInterval: 0.45, target: self, selector: #selector(startDeleteRepeat), userInfo: nil, repeats: false)
    }

    @objc private func startDeleteRepeat() {
        deleteTimer = Timer.scheduledTimer(timeInterval: 0.08, target: self, selector: #selector(deleteRepeatTick), userInfo: nil, repeats: true)
    }

    @objc private func deleteRepeatTick() { textDocumentProxy.deleteBackward() }
    @objc private func deleteUp() {
        stopDeleteRepeat()
        updateAutoShift()
    }

    private func stopDeleteRepeat() {
        deleteTimer?.invalidate()
        deleteTimer = nil
    }

    // MARK: - Layout

    private func buildLayout() {
        let height = view.heightAnchor.constraint(equalToConstant: 268)
        height.priority = UILayoutPriority(999)
        height.isActive = true

        // Top bar: menu, status, dictation button.
        var menuConfig = UIButton.Configuration.plain()
        menuConfig.image = UIImage(systemName: "line.3.horizontal")
        menuConfig.baseForegroundColor = .white
        menuButton.configuration = menuConfig
        menuButton.accessibilityLabel = "Menu"
        menuButton.addTarget(self, action: #selector(menuTapped), for: .touchUpInside)

        statusLabel.font = .preferredFont(forTextStyle: .footnote)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.adjustsFontSizeToFitWidth = true
        statusLabel.minimumScaleFactor = 0.7

        // A 64x48 tap area around a 40 pt white circle.
        micCircle.backgroundColor = .white
        micCircle.layer.cornerRadius = 20
        micCircle.isUserInteractionEnabled = false
        micIcon.image = UIImage(systemName: "waveform")
        micIcon.tintColor = .black
        micIcon.contentMode = .scaleAspectFit
        micIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 18, weight: .bold)
        micSpinner.hidesWhenStopped = true
        micButton.accessibilityLabel = "Dictate"
        micButton.accessibilityIdentifier = "Dictate"
        micButton.addTarget(self, action: #selector(micTapped), for: .touchUpInside)
        for v in [micCircle, micIcon, micSpinner] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.isUserInteractionEnabled = false
        }
        micButton.addSubview(micCircle)
        micCircle.addSubview(micIcon)
        micCircle.addSubview(micSpinner)

        for v in [menuButton, statusLabel, micButton] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            topBar.addSubview(v)
        }

        keysStack.axis = .vertical
        keysStack.spacing = 10
        keysStack.distribution = .fillEqually

        menuPanel.axis = .vertical
        menuPanel.spacing = 10
        menuPanel.isHidden = true

        for v in [topBar, keysStack, menuPanel] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }

        NSLayoutConstraint.activate([
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.topAnchor.constraint(equalTo: view.topAnchor, constant: 2),
            topBar.heightAnchor.constraint(equalToConstant: 48),

            menuButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 4),
            menuButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            menuButton.widthAnchor.constraint(equalToConstant: 48),
            menuButton.heightAnchor.constraint(equalToConstant: 48),

            micButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            micButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            micButton.widthAnchor.constraint(equalToConstant: 64),
            micButton.heightAnchor.constraint(equalToConstant: 48),
            micCircle.centerXAnchor.constraint(equalTo: micButton.centerXAnchor),
            micCircle.centerYAnchor.constraint(equalTo: micButton.centerYAnchor),
            micCircle.widthAnchor.constraint(equalToConstant: 40),
            micCircle.heightAnchor.constraint(equalToConstant: 40),
            micIcon.centerXAnchor.constraint(equalTo: micCircle.centerXAnchor),
            micIcon.centerYAnchor.constraint(equalTo: micCircle.centerYAnchor),
            micIcon.widthAnchor.constraint(equalToConstant: 22),
            micIcon.heightAnchor.constraint(equalToConstant: 22),
            micSpinner.centerXAnchor.constraint(equalTo: micCircle.centerXAnchor),
            micSpinner.centerYAnchor.constraint(equalTo: micCircle.centerYAnchor),

            statusLabel.leadingAnchor.constraint(equalTo: menuButton.trailingAnchor, constant: 4),
            statusLabel.trailingAnchor.constraint(equalTo: micButton.leadingAnchor, constant: -4),
            statusLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            keysStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            keysStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            keysStack.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 4),
            keysStack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -6),

            menuPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            menuPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            menuPanel.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 6),
        ])
    }

    private func makeKey(title: String? = nil, symbol: String? = nil, color: UIColor, font: UIFont = .systemFont(ofSize: 18)) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = color
        config.baseForegroundColor = .white
        config.background.cornerRadius = 8
        config.cornerStyle = .fixed
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
        if let title {
            config.title = title
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
                var a = attrs
                a.font = font
                return a
            }
        }
        if let symbol {
            config.image = UIImage(systemName: symbol)
            config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        }
        let button = UIButton(configuration: config)
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.35
        button.layer.shadowOffset = CGSize(width: 0, height: 1)
        button.layer.shadowRadius = 0
        return button
    }
}
