import UIKit

/// Flow keyboard: a full QWERTY keyboard with a dictation button.
///
/// Keyboard extensions cannot record audio, so dictation runs in the containing app:
/// - No session yet: the waveform button opens the app (flowdictate://dictate), which starts a background audio
///   session, starts recording, and switches back to the app being typed in (or shows the swipe-back hint).
/// - Session active: the button starts / stops recording with Darwin notifications without leaving the current app.
///   Whether a session is active is decided from the app's heartbeat in the App Group when there is one, and from a
///   Darwin ping the app answers when there isn't (free signing may not grant the group): the app is only ever
///   opened when neither says a session is alive.
/// - The app writes the cleaned text + an id to the App Group and posts dictationFinished; the keyboard inserts it
///   once (consumed ids are remembered). Without the App Group, the clipboard with a result marker is used.
final class KeyboardViewController: UIInputViewController {
    private enum Layer { case letters, numbers, symbols }
    private enum Shift { case off, once, locked }

    private let store = HandoffStore()
    private let probe = SessionProbe()
    private var observers: [DarwinObserver] = []
    private var pollTimer: Timer?
    private var deleteTimer: Timer?
    private var startWatch: Timer?
    private var pollTicks = 0

    /// Result waiting to be inserted (found in the shared store or on the clipboard, not confirmed in the field yet).
    private var pendingResult: HandoffEntry?
    private var pendingSource = ""
    private var pendingAttempts = 0
    private var nextAttemptAt = Date.distantPast
    /// The result id the extension is currently polishing with Apple Intelligence (one at a time); the
    /// 0.5 s poll retries the rest. While set, the rules text for that id must not be inserted.
    private var polishingID: String?
    /// True while an insert's async verification (~0.4 s) is still running: manual Insert taps wait for its outcome.
    private var verifyingInsert = false
    /// After the keyboard asked to stop, look for a result until this time (covers a missed "finished" signal).
    private var awaitingResultUntil = Date.distantPast
    private var seenProcessing = false
    private var lastPasteboardChange = -1
    private var cachedPasteboardResult: HandoffEntry?
    private var lastPasteboardReadAt = Date.distantPast
    /// Bounded re-reads of an empty clipboard while a result is expected (a read can race the app's background write).
    private var clipboardEmptyRereads = 0
    private let insertButton = UIButton(type: .system)

    private var layer: Layer = .letters
    private var shift: Shift = .once
    private var lastShiftTap = Date.distantPast
    private var shownState: SessionState?
    /// Last AFM latch flag shown on the status line (nil when not latched), so refreshState's early return
    /// doesn't skip redrawing when only the latch state changed.
    private var shownLatchText: String?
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
    /// A result stays insertable for 15 minutes: the app may only switch back to the host app minutes after
    /// recording started (manual swipe-back), and the result must still insert then.
    private static let freshWindow: TimeInterval = 900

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
            DarwinObserver(name: DarwinName.stateChanged) { [weak self] in
                self?.probe.ping()
                self?.refreshState()
            },
            DarwinObserver(name: DarwinName.keyboardPing) { [weak self] in
                DarwinNotifier.post(DarwinName.keyboardPong)
                self?.writeDiagnosticsReport()
            },
        ]
        statusLabel.isUserInteractionEnabled = true
        statusLabel.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(statusLongPressed(_:))))
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        probe.ping()
        refreshState(force: true)
        checkForResult(trigger: "appear")
        updateAutoShift()
        writeDiagnosticsReport()
        // Diagnostic probe (armed in Developer settings): one 10-call AFM burst in this process, only
        // while idle — never while recording or processing, and never more than once per arming.
        Task { [weak self] in
            await AFMProbeRunner.runIfArmed(isBusy: { [weak self] in
                guard let self else { return true }
                return self.effectiveState == .recording || self.effectiveState == .processing
            })
        }
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.pollTicks += 1
            if self.pollTicks % 3 == 0 { self.probe.ping() } // keeps the session state fresh without an App Group
            self.refreshState()
            // Don't rely on the "finished" signal alone: look for new results on every tick.
            self.checkForResult(trigger: "poll")
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pollTimer?.invalidate()
        pollTimer = nil
        startWatch?.invalidate()
        stopDeleteRepeat()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        checkForResult(trigger: "textDidChange")
        updateAutoShift()
    }

    // MARK: - Dictation

    /// The session as the keyboard sees it: the App Group heartbeat if fresh, else the app's last ping answer.
    private var effectiveState: SessionState {
        let shared = store.state
        return shared != .none ? shared : probe.knownState
    }

    @objc private func micTapped() {
        hideMenu()
        switch effectiveState {
        case .recording:
            DarwinNotifier.post(DarwinName.stopRequested)
            awaitingResultUntil = Date().addingTimeInterval(180)
            seenProcessing = false
            KeyboardEventLog.record("stop requested")
            showProcessing()
            probe.ping()
        case .processing:
            break
        case .ready:
            // A live session never opens the app. If the app doesn't start recording, say so and let the user tap again.
            DarwinNotifier.post(DarwinName.startRequested)
            flash("Starting…", seconds: 2)
            startWatch?.invalidate()
            startWatch = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
                guard let self, self.effectiveState != .recording else { return }
                self.probe.ping()
                self.flash("Session not responding. Tap again.", seconds: 3)
            }
        case .none:
            // No heartbeat and no ping answer yet. Ask the app directly before deciding to open it.
            // Short timeout on purpose: a live session answers the ping in tens of milliseconds (16 ms
            // measured), so waiting the old 0.9 s made every cold first tap sit for nearly a second before
            // the app even opened. 0.35 s is still ~20x a normal round trip.
            flash("Checking session…", seconds: 1)
            probe.query(timeout: 0.35) { [weak self] state, _ in
                guard let self else { return }
                if let state, state != .none {
                    self.micTapped() // knownState is now set, so this takes the branch above
                } else {
                    self.openApp()
                }
            }
        }
    }

    private func openApp() {
        guard let url = AppOpener.dictateURL(from: self) else { return }
        flash("Opening Flow Dictate…", seconds: 3)
        AppOpener.open(url, from: self) { [weak self] opened in
            guard let self, !opened, self.effectiveState != .recording else { return }
            self.flash(self.hasFullAccess
                ? "Couldn't open the app. Open Flow Dictate to dictate."
                : "Turn on Allow Full Access for Flow (iOS 26 needs it to open the app)", seconds: 6)
        }
    }

    private func dictationFinished() {
        refreshState(force: true)
        KeyboardEventLog.record("finished signal", detail: view.window != nil ? "keyboard on screen" : "keyboard not on screen")
        // Even off screen: remember it; the poll timer runs while the keyboard is shown, viewWillAppear otherwise.
        checkForResult(trigger: "finished")
        // The file or clipboard may lag the signal: look again shortly.
        for delay in [0.3, 1.0, 2.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.checkForResult(trigger: "finished-retry") }
        }
    }

    /// Results the keyboard can see: the App Group (per-result files and the legacy app.json), plus the marked
    /// clipboard when Full Access is on. Under free signing there is no App Group at all, so the clipboard is the
    /// only channel: it is checked on every call (the poll, viewWillAppear, the finished signal, textDidChange),
    /// not just when a signal arrives. The clipboard content itself is only read when its change count moved,
    /// because reading it can show the iOS paste prompt — except for a bounded re-read while a result is expected
    /// (see below), and a forced fresh read for the user-tapped "Insert last result".
    private func availableResults(forcePasteboardRead: Bool = false) -> [(entry: HandoffEntry, source: String)] {
        var out = store.recent().map { (entry: $0, source: "shared store") }
        if hasFullAccess {
            let change = PasteboardHandoff.changeCount
            let changed = change != lastPasteboardChange
            // Re-read while a result is expected (a dictation just finished) if the last read found nothing: a
            // read can race the app's background write, and a stale nil must not silently drop the fresh result.
            // Bounded to 10 re-reads per clipboard content and throttled to 1 s.
            let expectResult = Date() < awaitingResultUntil
            let rereadEmpty = cachedPasteboardResult == nil && expectResult
                && Date().timeIntervalSince(lastPasteboardReadAt) >= 1.0 && clipboardEmptyRereads < 10
            if forcePasteboardRead || changed || rereadEmpty {
                if changed { clipboardEmptyRereads = 0 }
                lastPasteboardChange = change
                lastPasteboardReadAt = Date()
                cachedPasteboardResult = PasteboardHandoff.read()
                if cachedPasteboardResult == nil { clipboardEmptyRereads += 1 } else { clipboardEmptyRereads = 0 }
            }
            if let pb = cachedPasteboardResult, !out.contains(where: { $0.entry.id == pb.id }) {
                out.append((entry: pb, source: "clipboard"))
            }
        }
        return out.sorted { $0.entry.date > $1.entry.date }
    }

    /// What the clipboard channel looked like when a result went missing, for the keyboard diagnostics events.
    private func clipboardDiagnosticDetail() -> String {
        let shared = store.isShared ? "shared store ok" : "no shared container"
        guard hasFullAccess else { return shared + ", Full Access off so the clipboard can't be read" }
        if let pb = cachedPasteboardResult {
            return shared + ", clipboard holds an unpicked result (" + String(pb.text.count) + " chars) — it wasn't picked up"
        }
        let lastRead = lastPasteboardReadAt == .distantPast
            ? "never read"
            : Diagnostics.format(Date().timeIntervalSince(lastPasteboardReadAt)) + " ago"
        return shared + ", clipboard: no Flow Dictate result (changeCount " + String(PasteboardHandoff.changeCount)
            + ", last read " + lastRead + ")"
    }

    /// Finds a fresh result that hasn't been inserted and tries to insert it. Called from the "finished" signal, the
    /// 0.5 s poll, viewWillAppear and textDidChange, so a missed signal or a late write doesn't lose the result.
    /// The clipboard is checked on every call (availableResults), because under free signing it is the only channel.
    private func checkForResult(trigger: String) {
        let state = effectiveState
        if state == .recording || state == .processing {
            awaitingResultUntil = Date().addingTimeInterval(180)
            if state == .processing { seenProcessing = true }
        }
        let results = availableResults()
        // A result the app handed to the keyboard for Apple Intelligence polish is polished here, not
        // inserted as rules text. The polish upgrades the result file in place; the normal path below
        // then inserts the polished text (same id, so it can never double-insert). When the polish
        // record is gone or stale, the entry is an ordinary rules result and inserts as usual.
        if let newest = results.first(where: { $0.entry.age < Self.freshWindow && $0.entry.age > -5 && !isConsumed($0.entry.id) }),
           newest.entry.pendingAFM,
           AFMPolishHandoff.pendingRecord(id: newest.entry.id) != nil {
            startExtensionPolishIfIdle(entry: newest.entry)
            // An older pending result (if any) still proceeds below; otherwise wait for the polish.
            if pendingResult == nil {
                updateInsertButton()
                return
            }
        }
        if pendingResult == nil {
            for c in results where c.entry.age < Self.freshWindow && c.entry.age > -5 && !isConsumed(c.entry.id)
                && c.entry.fromKeyboard
                && !(c.entry.pendingAFM && AFMPolishHandoff.pendingRecord(id: c.entry.id) != nil) {
                pendingResult = c.entry
                pendingSource = c.source
                pendingAttempts = 0
                nextAttemptAt = .distantPast
                KeyboardEventLog.record("result found", detail: c.source + ", via " + trigger)
                break
            }
        } else if let pending = pendingResult,
                  let newer = results.first(where: { $0.entry.date > pending.date && $0.entry.age < Self.freshWindow && $0.entry.age > -5 && !isConsumed($0.entry.id)
                      && $0.entry.fromKeyboard
                      && !($0.entry.pendingAFM && AFMPolishHandoff.pendingRecord(id: $0.entry.id) != nil) }) {
            // A newer dictation arrived while the old result was still pending (e.g. an unverified insert in a
            // field that never reports content). The old one stays unconsumed; the fresh one takes over
            // auto-insert instead of being silently dropped.
            pendingResult = newer.entry
            pendingSource = newer.source
            pendingAttempts = 0
            nextAttemptAt = .distantPast
            KeyboardEventLog.record("newer result superseded pending", detail: newer.source + ", via " + trigger)
        }
        guard let pending = pendingResult else {
            updateInsertButton()
            // Processing ended, nothing arrived: tell the user where the text is.
            if seenProcessing, state != .processing, state != .recording {
                seenProcessing = false
                if Date() < awaitingResultUntil {
                    awaitingResultUntil = .distantPast
                    flash(store.isShared ? "No result received. Menu › Insert last, or copy it in Flow Dictate."
                                         : "No shared storage with the app. Copy the result in Flow Dictate.", seconds: 6)
                    KeyboardEventLog.record("processing ended without a result", detail: clipboardDiagnosticDetail())
                }
            }
            return
        }
        // At most 3 automatic insert attempts (each calls insertText, so retrying forever could duplicate text);
        // after that only the visible Insert button / menu item inserts it.
        guard pendingAttempts < 3, Date() >= nextAttemptAt else { updateInsertButton(); return }
        attemptInsert(pending, manual: false)
    }

    /// Inserts and checks that the text reached the field (documentContextBeforeInput). Unconfirmed results stay
    /// pending behind a visible "Insert" button — they are never marked consumed on an unverified outcome.
    private func attemptInsert(_ entry: HandoffEntry, manual: Bool) {
        pendingAttempts += 1
        // Block re-entrant attempts until the async verification (~0.4 s) has run; checkForResult's
        // nextAttemptAt guard does the blocking, and verifyingInsert blocks manual taps.
        nextAttemptAt = Date().addingTimeInterval(0.6)
        verifyingInsert = true
        insert(entry.text) { [weak self] outcome in
            guard let self else { return }
            self.verifyingInsert = false
            guard self.pendingResult?.id == entry.id else { return }
            switch outcome {
            case .confirmed:
                self.finishPending(entry, note: "inserted")
                self.insertedUntil = Date().addingTimeInterval(2.5)
                if !entry.note.isEmpty { self.transientMessage = ("Inserted · " + entry.note, Date().addingTimeInterval(6)) }
                KeyboardEventLog.record("inserted", detail: self.pendingSource + (manual ? ", manual" : ", attempt " + String(self.pendingAttempts)))
            case .unverified:
                // The field never reported its content, so the text may or may not be in the field. Never mark
                // it consumed and never auto-retry (a retry could duplicate it): it stays pending behind the
                // Insert button, and the user taps it only if the text isn't there.
                self.nextAttemptAt = .distantFuture
                self.transientMessage = ("Couldn't confirm the insert · tap Insert if the text isn't there", Date().addingTimeInterval(30))
                KeyboardEventLog.record("insert unverified, kept pending", detail: self.pendingSource)
            case .notInserted:
                self.nextAttemptAt = Date().addingTimeInterval(1.0)
                if self.pendingAttempts == 1 || manual {
                    KeyboardEventLog.record("insert did not reach the field", detail: "attempt " + String(self.pendingAttempts))
                }
                if self.pendingAttempts >= 3 || manual {
                    self.transientMessage = ("Result ready · tap Insert", Date().addingTimeInterval(30))
                }
            }
            self.updateInsertButton()
            self.refreshState(force: true)
        }
    }

    private func finishPending(_ entry: HandoffEntry, note: String) {
        markConsumed(entry.id)
        pendingResult = nil
        pendingAttempts = 0
        awaitingResultUntil = .distantPast
        seenProcessing = false
    }

    /// Starts the extension AFM polish for a handed-off result, when the keyboard is idle. One polish at a
    /// time; the 0.5 s poll retries the rest. Never runs while recording or processing. The polish is not
    /// aborted by a dictation starting mid-way: it must finish to deliver the text, and the polished text
    /// inserts through the normal path afterwards.
    private func startExtensionPolishIfIdle(entry: HandoffEntry) {
        guard polishingID == nil else { return }
        let state = effectiveState
        guard state != .recording && state != .processing else { return }
        polishingID = entry.id
        KeyboardEventLog.record("AFM polish started", detail: "extension, " + String(entry.text.count) + " chars rules")
        flash("Polishing with Apple Intelligence…", seconds: 3)
        Task { [weak self] in
            guard let self else { return }
            // Re-read the record at polish time: it may have been marked finished since the poll saw it.
            guard let record = AFMPolishHandoff.pendingRecord(id: entry.id) else {
                // Record gone: nothing to polish from. Clear the flag so the rules text inserts.
                let fallback = AFMExtensionPolish.Result(text: entry.text, usedAI: false, status: "polish record gone, used rules.", ms: 0)
                await MainActor.run { self.finishExtensionPolish(entry: entry, outcome: fallback) }
                return
            }
            let outcome = await AFMExtensionPolish.polish(record: record)
            await MainActor.run { self.finishExtensionPolish(entry: entry, outcome: outcome) }
        }
    }

    /// The polish is done (or fell back to the rules): upgrade the result file in place so the normal
    /// insert path picks the polished text up, then re-check. Same id, so it can never double-insert.
    private func finishExtensionPolish(entry: HandoffEntry, outcome: AFMExtensionPolish.Result) {
        polishingID = nil
        let note = outcome.usedAI ? "Apple Intelligence (keyboard)" : "basic cleanup"
        let updated = store.updateResult(id: entry.id, text: outcome.text, note: note, pendingAFM: false)
        AFMPolishHandoff.markFinished(id: entry.id, status: outcome.status, ms: outcome.ms)
        KeyboardEventLog.record("AFM polish done", detail: AFMPolishHandoff.summary() ?? outcome.status)
        if !updated {
            // The result file is gone (pruned): deliver the polished text through the normal insert path.
            pendingResult = HandoffEntry(id: entry.id, text: outcome.text, date: entry.date, note: note, fromKeyboard: entry.fromKeyboard)
            pendingSource = "extension polish"
            pendingAttempts = 0
            nextAttemptAt = .distantPast
        }
        checkForResult(trigger: "polish-done")
    }

    @objc private func insertButtonTapped() {
        guard !verifyingInsert else { return } // an insert is being verified; its outcome decides what happens
        if let pending = pendingResult {
            attemptInsert(pending, manual: true)
            return
        }
        insertLast()
    }

    private func updateInsertButton() {
        let show = pendingResult != nil && pendingAttempts >= 1
        insertButton.isHidden = !show
    }

    private func insertLast() {
        guard !verifyingInsert else { return } // an insert is being verified; don't insert the same text twice
        // Force a fresh clipboard read: this is a user-tapped action, and a stale cached nil must not hide a
        // result that is sitting on the clipboard right now.
        let candidate = pendingResult ?? availableResults(forcePasteboardRead: true).first?.entry
        if let entry = candidate {
            // A result handed to the keyboard for AFM polish is polished first, not inserted as rules text.
            if entry.pendingAFM, AFMPolishHandoff.pendingRecord(id: entry.id) != nil {
                startExtensionPolishIfIdle(entry: entry)
                flash("Polishing with Apple Intelligence…", seconds: 3)
                return
            }
            pendingResult = entry
            verifyingInsert = true
            insert(entry.text) { [weak self] outcome in
                guard let self else { return }
                self.verifyingInsert = false
                switch outcome {
                case .confirmed:
                    self.markConsumed(entry.id)
                    self.pendingResult = nil
                    self.flash("Inserted last dictation", seconds: 3)
                case .unverified:
                    // Don't consume: the text may not be in the field. It stays pending behind the Insert
                    // button (make sure the button shows even for a result found fresh here).
                    self.pendingAttempts = max(self.pendingAttempts, 1)
                    self.nextAttemptAt = .distantFuture
                    self.flash("Couldn't confirm the insert · tap Insert if the text isn't there", seconds: 3)
                case .notInserted:
                    // Don't consume either; keep it pending so the button / auto-retry can try again.
                    self.pendingAttempts = max(self.pendingAttempts, 1)
                    self.flash("Couldn't insert here. Copy it in Flow Dictate.", seconds: 3)
                }
                self.updateInsertButton()
                KeyboardEventLog.record("insert last", detail: String(describing: outcome))
            }
        } else if hasFullAccess, let text = UIPasteboard.general.string, !text.isEmpty {
            insert(text) { _ in }
            flash("Inserted from clipboard", seconds: 2)
        } else {
            flash(store.isShared ? "Nothing to insert yet" : "No shared storage: copy the result in Flow Dictate", seconds: 3)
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
        // Tell the app this result reached the field, so it can hide the manual Copy fallback. Bare signal:
        // Darwin notifications carry no payload, so the app marks its latest result confirmed.
        DarwinNotifier.post(DarwinName.resultConsumed)
    }

    private enum InsertOutcome { case confirmed, unverified, notInserted }

    /// Inserts the text (with a leading space if needed) and checks the field content afterwards. The check is
    /// asynchronous: documentContextBeforeInput is re-read ~0.4 s later, after textDidChange has refreshed the
    /// snapshot, so a stale snapshot taken right after insertText can't fake a failure. `.unverified` means the
    /// field never reported its content (nil context, or the proxy isn't connected) — the caller must not treat
    /// that as inserted.
    private func insert(_ text: String, completion: @escaping (InsertOutcome) -> Void) {
        let proxy = textDocumentProxy
        let before = proxy.documentContextBeforeInput
        var toInsert = text
        if let before, let last = before.last, !last.isWhitespace, !text.hasPrefix(" "), !text.hasPrefix("\n"), !text.hasPrefix("- ") {
            toInsert = " " + text
        }
        proxy.insertText(toInsert)
        let beforeSnapshot = before
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            guard let after = self.textDocumentProxy.documentContextBeforeInput else {
                completion(.unverified)
                return
            }
            if let beforeSnapshot, after == beforeSnapshot { completion(.notInserted); return }
            let tail = String(text.trimmingCharacters(in: .whitespacesAndNewlines).suffix(12))
            if tail.isEmpty { completion(.unverified); return }
            // The context window can be truncated or rewritten (autocorrect, web views): a changed field with the tail
            // not found is trusted rather than inserted again (duplicates were worse than a missed verification).
            completion(after.contains(tail) ? .confirmed : .unverified)
        }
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
        let state = effectiveState
        let latch = AFMProbeState.statusLine
        if state == .recording { startWatch?.invalidate() }
        if !force && state == shownState && transientMessage == nil && Date() > insertedUntil && latch == shownLatchText { return }
        shownLatchText = latch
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
        // No shared App Group means results have no channel to the keyboard (the clipboard fallback needs Full
        // Access and is easily lost): say so on the status line instead of silently never inserting. Kept out of
        // the recording / processing states and the "Inserted ✓" moment, so it never hides what the user is doing.
        if !store.isShared, transientMessage == nil, Date() >= insertedUntil,
           state != .recording, state != .processing {
            text = "No shared container — auto-insert can't work, use Copy in the app"
        }
        // Latch flag: when the backgrounded app's AFM calls are currently rate-limited, say so on the status
        // line (with the time) so Stephen can see it without opening the app. Idle states only — never over
        // recording, processing, "Inserted ✓", or a transient message. (With no shared container the flag is
        // always nil anyway, since the latch state can't be read.)
        if let latch = shownLatchText, transientMessage == nil, Date() >= insertedUntil,
           state != .recording, state != .processing {
            text += " · " + latch
        }
        // A dot before the text shows a live session: green when idle, red while recording.
        if state != .none {
            let dot = NSMutableAttributedString(string: "● ", attributes: [
                .foregroundColor: state == .recording ? UIColor.systemRed : UIColor.systemGreen,
            ])
            dot.append(NSAttributedString(string: text))
            statusLabel.attributedText = dot
        } else {
            statusLabel.attributedText = nil
            statusLabel.text = text
        }
        statusLabel.accessibilityLabel = (state != .none ? "Session active. " : "") + text
    }

    // MARK: - Diagnostics (long-press the status line)

    private var diagnosticsLabel: UILabel?

    @objc private func statusLongPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        showDiagnostics()
    }

    private func keyboardDiagnosticLines() -> [DiagLine] {
        var lines = Diagnostics.baseLines()
        lines.append(DiagLine(label: "Full Access", value: hasFullAccess ? "on" : "off", status: hasFullAccess ? .ok : .bad))
        lines.append(DiagLine(label: "Session (as keyboard sees it)", value: effectiveState.rawValue + (store.state == .none ? " via ping" : " via shared file"),
                              status: effectiveState == .none ? .warn : .ok))
        let rtt = probe.lastRoundTrip.map { String(format: "%.0f ms", $0 * 1000) }
        let age = probe.lastPongAt.map { Diagnostics.format(Date().timeIntervalSince($0)) + " ago" }
        lines.append(DiagLine(label: "Darwin ping round trip", value: rtt.map { $0 + " (" + (age ?? "") + ")" } ?? "no answer yet (session not running, or notifications blocked)",
                              status: rtt == nil ? .warn : .ok))
        lines.append(DiagLine(label: "Host app", value: AppOpener.hostBundleID(from: self) ?? "not readable (iOS 26.4+ hides it)"))
        let results = store.recent()
        if let latest = results.first {
            lines.append(DiagLine(label: "Latest result in shared store", value: Diagnostics.format(latest.age) + " ago, " + String(latest.text.count) + " chars"
                                  + (isConsumed(latest.id) ? ", inserted" : ", NOT inserted")))
        } else {
            lines.append(DiagLine(label: "Latest result in shared store", value: store.isShared ? "none" : "no shared container", status: .warn))
        }
        if hasFullAccess {
            lines.append(DiagLine(label: "Clipboard", value: PasteboardHandoff.hasMarker ? "has a Flow Dictate result" : "no Flow Dictate result"))
        }
        lines.append(DiagLine(label: "AFM probe", value: AFMProbeResult.summary() ?? "no probe run yet", status: AFMProbeResult.status))
        let polishSummary = AFMPolishHandoff.summary() ?? "no extension polish yet"
        lines.append(DiagLine(label: "AFM extension polish", value: (polishingID == nil ? "" : "polishing now · ") + polishSummary))
        lines.append(DiagLine(label: "AFM latch (app)", value: AFMProbeState.latchLine, status: AFMProbeState.latchStatus))
        for e in KeyboardEventLog.recent(limit: 6) { lines.append(DiagLine(label: "Keyboard event", value: e)) }
        return lines
    }

    private func showDiagnostics() {
        menuPanel.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let label = UILabel()
        label.numberOfLines = 0
        label.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        label.textColor = .white
        diagnosticsLabel = label
        menuPanel.addArrangedSubview(label)
        let row = UIStackView()
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.spacing = 6
        let refresh = makeKey(title: "Refresh", color: Self.specialKeyColor, font: .systemFont(ofSize: 14))
        refresh.addAction(UIAction { [weak self] _ in self?.refreshDiagnostics() }, for: .touchUpInside)
        let copy = makeKey(title: "Copy", color: Self.specialKeyColor, font: .systemFont(ofSize: 14))
        copy.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let text = Diagnostics.text(self.keyboardDiagnosticLines(), title: "keyboard")
            UIPasteboard.general.string = text
            self.flash(self.hasFullAccess ? "Diagnostics copied" : "Copy needs Full Access", seconds: 2)
        }, for: .touchUpInside)
        let close = makeKey(title: "Close", color: Self.specialKeyColor, font: .systemFont(ofSize: 14))
        close.addAction(UIAction { [weak self] _ in self?.hideMenu() }, for: .touchUpInside)
        for b in [refresh, copy, close] { b.heightAnchor.constraint(equalToConstant: 40).isActive = true; row.addArrangedSubview(b) }
        menuPanel.addArrangedSubview(row)
        menuPanel.isHidden = false
        keysStack.isHidden = true
        menuButton.configuration?.image = UIImage(systemName: "xmark")
        refreshDiagnostics()
    }

    private func refreshDiagnostics() {
        probe.query(timeout: 1.0) { [weak self] _, _ in
            guard let self, let label = self.diagnosticsLabel, !self.menuPanel.isHidden else { return }
            label.text = Diagnostics.text(self.keyboardDiagnosticLines(), title: "keyboard")
            self.writeDiagnosticsReport()
        }
        diagnosticsLabel?.text = Diagnostics.text(keyboardDiagnosticLines(), title: "keyboard")
    }

    /// Lets the app's Diagnostics screen show what the keyboard sees (only travels if the App Group is shared).
    private func writeDiagnosticsReport() {
        let summary = "fullAccess=" + (hasFullAccess ? "on" : "off") + ", session=" + effectiveState.rawValue
            + ", group=" + (SharedContainer.resolved.groupID ?? "none") + ", bundle=" + (Bundle.main.bundleIdentifier ?? "?")
        SharedFiles.write("diag-keyboard.json", ["time": Date().timeIntervalSince1970, "summary": summary])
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
                StyleStore.choose(style)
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
        let hasResult = pendingResult != nil || !availableResults().isEmpty
        let insert = makeKey(title: hasResult ? "Insert last result" : "Insert last result (none)", color: Self.specialKeyColor, font: .systemFont(ofSize: 14))
        insert.addAction(UIAction { [weak self] _ in self?.hideMenu(); self?.insertLast() }, for: .touchUpInside)
        extras.addArrangedSubview(insert)
        if effectiveState == .ready {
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

        var insertConfig = UIButton.Configuration.filled()
        insertConfig.title = "Insert"
        insertConfig.image = UIImage(systemName: "text.insert")
        insertConfig.imagePadding = 4
        insertConfig.baseBackgroundColor = .systemBlue
        insertConfig.baseForegroundColor = .white
        insertConfig.cornerStyle = .capsule
        insertButton.configuration = insertConfig
        insertButton.accessibilityLabel = "Insert dictation result"
        insertButton.accessibilityIdentifier = "insertResultButton"
        insertButton.isHidden = true
        insertButton.addTarget(self, action: #selector(insertButtonTapped), for: .touchUpInside)

        for v in [menuButton, statusLabel, insertButton, micButton] as [UIView] {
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

            insertButton.trailingAnchor.constraint(equalTo: micButton.leadingAnchor, constant: -2),
            insertButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            insertButton.heightAnchor.constraint(equalToConstant: 36),

            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: menuButton.trailingAnchor, constant: 4),
            statusLabel.trailingAnchor.constraint(equalTo: insertButton.leadingAnchor, constant: -4),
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
