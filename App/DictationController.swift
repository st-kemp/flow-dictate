import AVFoundation
import Speech
import UIKit
import FlowCleanup

enum DictationError: LocalizedError {
    case noMicrophone
    var errorDescription: String? { "No microphone input is available." }
}

/// The latest cleaned dictation result, persisted in the app's own Documents folder (not the App Group) at
/// handoff time, whatever the app state. File I/O works while backgrounded; the pasteboard doesn't (iOS drops
/// background pasteboard writes) and there is no App Group under free signing — so this file is the source of
/// truth a result is never lost to: the manual Copy fallback reads it, and any future channel can re-deliver it.
enum LatestResultStore {
    struct Entry: Codable, Equatable {
        let id: String
        let text: String
        let date: Date
        let note: String
        var age: TimeInterval { Date().timeIntervalSince(date) }
    }

    private static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("latest-result.json")
    }

    static func save(id: String, text: String, note: String) {
        let entry = Entry(id: id, text: text, date: Date(), note: note)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entry) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    static func load() -> Entry? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Entry.self, from: data)
    }
}

/// Live dictation in sessions.
///
/// A session keeps the microphone engine running with the audio session active (UIBackgroundModes = audio), so the
/// app stays alive in the background. While a session is active the keyboard starts and stops recording with Darwin
/// notifications, without leaving the app the user is typing in. The app answers the keyboard's ping with its state, so
/// the keyboard knows a session is alive even when the App Group isn't shared (free signing). Each result goes to the
/// App Group (HandoffStore) and — best-effort — the clipboard with a marker, then dictationFinished tells the keyboard
/// to insert it. The clipboard write only lands while the app is foreground (iOS silently drops background pasteboard
/// writes), so a backgrounded delivery relies on the result already being persisted (LatestResultStore) and the user
/// copying it from the app, or the keyboard picking it up from the clipboard once the app has written it foreground.
///
/// Speech recognition is a SpeechEngine (Apple Speech now) and cleanup a CleanupEngine, both chosen in Settings.
@MainActor
final class DictationController: ObservableObject {
    enum Phase { case idle, ready, listening, processing }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var liveText = ""
    @Published private(set) var finalText = ""
    @Published private(set) var usedAIPolish = false
    /// The last raw transcript and the rules-only result, for the raw vs cleaned comparison.
    @Published private(set) var lastRaw = ""
    @Published private(set) var lastRulesText = ""
    @Published private(set) var lastAIStatus = ""
    /// What happened to the last Apple Intelligence cleanup: handed to the keyboard extension, cleaned
    /// in-app, or not needed — for Diagnostics.
    private var lastAFMPolishReport = "none yet"
    /// Non-empty when the model cleanup fell back to the rules for all or part of the text (shown in the app and on the keyboard).
    @Published private(set) var lastFallbackNote = ""
    @Published private(set) var lastStyle = StyleStore.current
    @Published private(set) var lastSpeechSeconds: Double = 0
    @Published private(set) var lastCleanupSeconds: Double = 0
    @Published private(set) var lastEngine = "rules"
    @Published private(set) var lastEngineRuns: [EngineRun] = []
    /// Where the last result went (shared store / clipboard) and from which app state, for Diagnostics.
    private var lastHandoffReport = "none yet"
    /// llama.cpp runner state for Diagnostics (refreshed after each dictation and by refreshLlamaStatus()).
    @Published private(set) var llamaStatus: (loaded: String, lastRun: String) = ("not loaded", "none yet")

    func refreshLlamaStatus() {
        Task { llamaStatus = await LlamaRunner.shared.status() }
    }
    /// Name of the saved audio file of the last recording (Test Lab, when enabled), relative to Documents.
    @Published private(set) var lastAudioFile: String?
    /// The settings that applied to the last recording (included in Test Lab exports).
    private(set) var lastSettings: [String: Any] = [:]
    /// Bumped after every finished dictation (the Test Lab waits on it).
    @Published private(set) var resultCounter = 0
    @Published private(set) var sessionEndsAt: Date?
    @Published var errorMessage: String?

    /// The host app to return to after a keyboard-initiated dictation (set when the keyboard opens the app, so the
    /// return can be retried once the result is delivered).
    private var pendingHostHint: String?
    private var pendingHostOpenedAt: Date?

    /// Shown instead of the home screen when the keyboard opened the app ("Recording started — returning…").
    @Published var showHandoff = false
    @Published private(set) var handoffMessage = "Recording started — returning…"
    @Published private(set) var handoffReturned = false
    @Published private(set) var lastReturnReport = "No automatic return attempted yet."
    @Published private(set) var keyboardPingResult = "Not tested yet."

    /// The id of the last result the keyboard confirmed inserting (via Darwin), so the app can hide the manual
    /// Copy fallback once the result is known to be in the field.
    @Published private(set) var lastConfirmedInsertedID: String?

    /// The Test Lab turns this off so its recordings don't go to the keyboard, clipboard or History.
    var deliversResults = true
    /// Per-dictation origin: true when the dictation was started from the keyboard (URL with from=keyboard,
    /// or the keyboard's startRequested signal), false when started in the app (record button). This is
    /// per-dictation, not per-session: a keyboard Dictate tap mid-session still counts as keyboard-started,
    /// where the session-level OnboardLLMEngine.keyboardSession would stay false. Written onto the result
    /// so the keyboard only auto-inserts keyboard-started dictations — an in-app test dictation must not
    /// paste itself into whatever field the keyboard next opens.
    private var dictationFromKeyboard = false
    /// The Test Lab sets this to have the next recording's audio saved there (.m4a).
    var pendingAudioURL: URL?

    var isSessionActive: Bool { phase != .idle }
    var isNotRecording: Bool { phase == .idle || phase == .ready }

    private let engine = AVAudioEngine()
    private let tap = TapContext()
    private let store = HandoffStore()
    private var speech: SpeechEngine?
    private var sink: AudioFileSink?
    private var recordingStartedAt = Date()
    private var isStarting = false
    private var isStopping = false
    private var heartbeat: Timer?
    private var observers: [DarwinObserver] = []
    private var interruptionObserver: NSObjectProtocol?
    private var voiceProcessingActive = false
    private var pingSentAt = Date()

    init() {
        store.setState(.none)
        lastConfirmedInsertedID = UserDefaults.standard.string(forKey: "fd.lastInsertedID")
        observers = [
            DarwinObserver(name: DarwinName.startRequested) { [weak self] in
                Task { @MainActor in
                    self?.dictationFromKeyboard = true // the keyboard asked for this dictation
                    await self?.startListening()
                }
            },
            DarwinObserver(name: DarwinName.stopRequested) { [weak self] in
                Task { @MainActor in await self?.stopListening() }
            },
            DarwinObserver(name: DarwinName.endSessionRequested) { [weak self] in
                Task { @MainActor in await self?.endSession() }
            },
            // The keyboard confirms a result reached the field. The signal carries no id (Darwin notifications
            // have no payload), so the latest persisted result is the confirmed one — the keyboard always
            // inserts newest-first.
            DarwinObserver(name: DarwinName.resultConsumed) { [weak self] in
                Task { @MainActor in self?.markResultConfirmedInserted() }
            },
            // The keyboard asks "is a session alive?" and gets the answer in the notification name itself.
            DarwinObserver(name: DarwinName.ping) { [weak self] in
                Task { @MainActor in self?.answerPing() }
            },
            DarwinObserver(name: DarwinName.keyboardPong) { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.keyboardPingResult = String(format: "Keyboard answered in %.0f ms", Date().timeIntervalSince(self.pingSentAt) * 1000)
                }
            },
        ]
        // The keyboard announces style changes by name when there is no App Group.
        for style in WritingStyle.allCases {
            observers.append(DarwinObserver(name: DarwinName.style(style.rawValue)) {
                StyleStore.current = style
            })
        }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            Task { @MainActor in
                await self.stopListening()
                await self.endSession()
            }
        }
    }

    // MARK: - Public

    /// flowdictate://dictate?from=keyboard&host=<bundle id>&style=<style>   (also: stop, session)
    func handle(url: URL) {
        guard url.scheme?.lowercased() == AppConfig.urlScheme.lowercased() else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first(where: { $0.name == name })?.value }
        if let styleName = value("style"), let style = WritingStyle(rawValue: styleName) {
            StyleStore.current = style // the App Group may be missing with free signing
        }
        let fromKeyboard = value("from") == "keyboard"
        let openedAt = Date()
        switch url.host {
        case "stop":
            Task { await stopListening() }
        case "session":
            Task { await activateSession() }
        default:
            if fromKeyboard {
                dictationFromKeyboard = true
                if phase == .idle { OnboardLLMEngine.keyboardSession = true }
                handoffMessage = "Recording started — returning…"
                handoffReturned = false
                showHandoff = true
                pendingHostHint = value("host")
                pendingHostOpenedAt = openedAt
            }
            Task {
                await startListening()
                if fromKeyboard { await returnToHost(hint: value("host"), openedAt: openedAt) }
            }
        }
    }

    /// A short, plain note when the on-device model's output wasn't used (all or some parts), nil text otherwise.
    static func fallbackNote(for status: String) -> String {
        let low = status.lowercased()
        guard low.contains("rules used") || low.contains("rules for the rest") else { return "" }
        if low.contains("cancelled") { return "basic cleanup (you skipped the model)" }
        if low.contains("timeout") || low.contains("budget") { return "basic cleanup (model ran out of time)" }
        return "basic cleanup (model output not used)"
    }

    /// "Use basic cleanup now": stop waiting for the model; the rules text is delivered.
    func useBasicCleanupNow() {
        guard phase == .processing else { return }
        CleanupCancel.request()
    }

    func toggle() {
        if phase == .idle { OnboardLLMEngine.keyboardSession = false }
        Task {
            if phase == .listening { await stopListening() } else {
                dictationFromKeyboard = false // started from the app's own record button
                await startListening()
            }
        }
    }

    /// Starts the background session (mic engine running, nothing recognized yet).
    @discardableResult
    func activateSession() async -> Bool {
        if phase != .idle { extendSession(); return true }
        errorMessage = nil
        guard await Self.requestPermissions() else {
            errorMessage = "Allow Microphone and Speech Recognition for Flow Dictate in Settings."
            return false
        }
        do {
            try startAudio(useVoiceProcessing: Prefs.bool(Prefs.voiceProcessing, default: false))
        } catch {
            teardownAudio()
            errorMessage = "Couldn't start dictation: \(error.localizedDescription)"
            return false
        }
        phase = .ready
        DictationSessionFlag.isActive = true
        extendSession()
        startHeartbeat()
        OnboardLLMEngine.warmUp()
        return true
    }

    func startListening() async {
        guard phase == .idle || phase == .ready, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        guard await activateSession() else { return }

        let speechEngine = SpeechEngines.make(id: Prefs.string(Prefs.speechEngine, default: SpeechEngines.defaultID))
        let config = SpeechConfig(addsPunctuation: Prefs.bool(Prefs.autoPunctuation, default: false),
                                  contextualStrings: Prefs.vocabularyWords)
        speechEngine.onTranscript = { [weak self] text in self?.liveText = text }
        speechEngine.onProblem = { [weak self] message in
            guard let self else { return }
            self.errorMessage = message
            Task { await self.stopListening() }
        }
        errorMessage = nil
        liveText = ""; finalText = ""
        lastRaw = ""; lastRulesText = ""; lastAIStatus = ""; lastFallbackNote = ""; lastAudioFile = nil
        guard speechEngine.begin(config) else {
            errorMessage = "Speech recognition is unavailable right now."
            return
        }
        speech = speechEngine

        let boost = Prefs.bool(Prefs.boostQuiet)
        if let url = pendingAudioURL {
            sink = AudioFileSink(url: url, format: engine.inputNode.outputFormat(forBus: 0))
            pendingAudioURL = nil
        }
        lastSettings = [
            "speechEngine": speechEngine.id,
            "appleAutoPunctuation": config.addsPunctuation,
            "boostQuietSpeech": boost,
            "voiceProcessing": voiceProcessingActive,
            "contextualStrings": config.contextualStrings.count,
            "sessionMinutes": Prefs.sessionLength,
            "cleanupEngine": Prefs.string(Prefs.cleanupEngine, default: CleanupEngines.defaultID),
            "onboardModel": LLMModel.selected.rawValue,
            "onboardModelReady": ModelFiles.readyURL(for: LLMModel.selected) != nil,
        ]
        recordingStartedAt = Date()
        phase = .listening
        publishState()
        tap.configure(speech: speechEngine, normalize: boost, sink: sink)
    }

    func stopListening() async {
        guard phase == .listening, !isStopping else { return }
        isStopping = true
        defer { isStopping = false }
        phase = .processing
        CleanupCancel.reset()
        publishState()
        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "FinishDictation", expirationHandler: nil)
        defer { UIApplication.shared.endBackgroundTask(backgroundTask) }

        // The engine keeps running for the session; just stop feeding the recognizer (and the audio file).
        lastSettings["finalGain"] = Double(tap.currentGain)
        tap.configure(speech: nil, normalize: false, sink: nil)
        lastSpeechSeconds = Date().timeIntervalSince(recordingStartedAt)
        let raw = await speech?.finish() ?? ""
        speech = nil
        if let sink {
            sink.close()
            lastAudioFile = sink.url.lastPathComponent
            self.sink = nil
        }
        lastRaw = raw
        lastAIStatus = "Cleaning up…"

        let style = StyleStore.current
        lastStyle = style
        let cleanupStart = Date()
        // Keyboard-started session with Apple Intelligence: the app's own AFM call is backgrounded and
        // rate-limits, so the app cleans with the rules only and hands the transcript to the keyboard
        // extension, which polishes it with AFM as a foreground process (probe: 10/10 while the app was
        // confirmed latched). In-app sessions keep app-side AFM cleanup (foreground AFM works); Qwen and
        // rules engines are unchanged.
        let keyboardAFM = deliversResults
            && Prefs.bool(Prefs.aiPolish)
            && CleanupEngines.selected.id == CleanupEngines.appleFM.id
            && OnboardLLMEngine.keyboardSession
        let result: TextPipeline.Output
        if keyboardAFM {
            result = await TextPipeline.process(
                raw,
                aiPolish: true,
                spokenPunctuation: Prefs.bool(Prefs.spokenPunctuation),
                style: style,
                preferred: CleanupEngines.rules,
                runAllEngines: false
            )
        } else {
            result = await TextPipeline.process(
                raw,
                aiPolish: Prefs.bool(Prefs.aiPolish),
                spokenPunctuation: Prefs.bool(Prefs.spokenPunctuation),
                style: style,
                runAllEngines: !deliversResults
            )
        }
        lastEngine = result.engine
        lastEngineRuns = result.runs
        refreshLlamaStatus()
        lastCleanupSeconds = Date().timeIntervalSince(cleanupStart)
        finalText = result.text
        usedAIPolish = result.usedAI
        lastRulesText = result.rulesText
        lastAIStatus = result.aiStatus
        lastFallbackNote = Self.fallbackNote(for: result.aiStatus)
        if result.text.isEmpty {
            errorMessage = "Didn't catch anything. Try again."
            lastAFMPolishReport = "none (nothing caught)"
        } else if deliversResults {
            let id: String
            if keyboardAFM {
                // Write the polish record first: the keyboard must never see a pendingAFM result without one.
                id = UUID().uuidString
                let recordOK = AFMPolishHandoff.save(
                    id: id, raw: raw, rulesText: result.text, style: style,
                    spokenCommands: Prefs.bool(Prefs.spokenPunctuation),
                    instructions: PromptChoice.current.instructions,
                    chunkSize: AppleChunkSize.current.rawValue,
                    vocabulary: Prefs.vocabularyWords)
                store.save(result.text, id: id, note: lastFallbackNote, pendingAFM: true, fromKeyboard: dictationFromKeyboard)
                lastAFMPolishReport = recordOK
                    ? "handed to keyboard · rules text sent, extension polishes with Apple Intelligence"
                    : "handed to keyboard FAILED (no shared container) · rules text sent instead"
                lastAIStatus = recordOK
                    ? "Apple Intelligence (keyboard): polishing in the keyboard…"
                    : "Apple Intelligence (keyboard) unavailable — rules text sent"
            } else {
                id = store.save(result.text, note: lastFallbackNote, fromKeyboard: dictationFromKeyboard)
                if result.engine == CleanupEngines.appleFM.id {
                    lastAFMPolishReport = "in-app (foreground)"
                } else if !Prefs.bool(Prefs.aiPolish) {
                    lastAFMPolishReport = "off (AI cleanup is off)"
                } else {
                    lastAFMPolishReport = "not needed (engine is \(result.engine))"
                }
            }
            // Persist first: file I/O works whatever the app state, and this is the record the result is
            // never lost to — the clipboard write below is expected to fail while backgrounded.
            LatestResultStore.save(id: id, text: result.text, note: lastFallbackNote)
            var clipReport = PasteboardHandoff.writeVerified(text: result.text, id: id, fromKeyboard: dictationFromKeyboard)
            var clipRetried = false
            if !clipReport.succeeded {
                // One retry: covers the write racing the app's move to the background. A retry while still
                // backgrounded is expected to fail the same way — iOS drops background pasteboard writes
                // (foreground gate, not suspension) — so a failed retry is diagnostic, not a fix.
                try? await Task.sleep(nanoseconds: 500_000_000)
                clipReport = PasteboardHandoff.writeVerified(text: result.text, id: id, fromKeyboard: dictationFromKeyboard)
                clipRetried = true
            }
            let appState = UIApplication.shared.applicationState
            lastHandoffReport = "shared container: " + (SharedContainer.resolved.isShared ? "yes" : "NO")
                + ", result file: " + (HandoffStore.lastResultFileWritten ? "written" : "NOT written")
                + ", clipboard write: " + clipReport.summary + (clipRetried ? " (retried once)" : "")
                + ", app " + (appState == .active ? "in foreground" : "in background")
                + ", cleanup " + String(format: "%.1f s", lastCleanupSeconds) + " (" + result.engine + ")"
            HistoryStore.append(HistoryEntry(id: id, date: Date(), text: result.text, raw: raw,
                                             style: style.rawValue, usedAI: result.usedAI))
        }
        // The session stays alive after a dictation: the next tap on the keyboard records without leaving the app.
        phase = engine.isRunning ? .ready : .idle
        if phase == .ready { extendSession() }
        publishState()
        // Bare signal on purpose: Darwin notifications carry no payload (the center ignores userInfo), so the
        // text cannot ride along — the keyboard reads it from the App Group or the clipboard when the app has
        // managed to write it, and from the persisted latest result via the app's Copy fallback.
        if deliversResults { DarwinNotifier.post(DarwinName.dictationFinished) }
        // Keyboard-initiated dictation: try returning to the host app again now that the result is delivered.
        // The first attempt (at recording start) often fails because the app has only just come to the foreground;
        // by now the host is known and the app can switch away cleanly. Skipped when the first attempt already
        // worked (showHandoff is dismissed as the app backgrounds) or the session has ended.
        if showHandoff, !handoffReturned, phase == .ready, let openedAt = pendingHostOpenedAt {
            let hint = pendingHostHint
            pendingHostHint = nil
            pendingHostOpenedAt = nil
            await returnToHost(hint: hint, openedAt: openedAt)
        }
        resultCounter += 1
    }

    func endSession() async {
        if phase == .listening || phase == .processing { return }
        phase = .idle
        sessionEndsAt = nil
        DictationSessionFlag.isActive = false
        OnboardLLMEngine.keyboardSession = false
        // A later dictation must not return to this session's host app.
        pendingHostHint = nil
        pendingHostOpenedAt = nil
        teardownAudio()
        // Free the model's memory (about 1.2 GB) with the session; it reloads on the next one.
        Task { await LlamaRunner.shared.unload() }
    }

    // MARK: - Return to the host app

    func dismissHandoff() { showHandoff = false }

    /// The keyboard confirmed a result reached the field: remember which one, so the manual Copy fallback hides.
    private func markResultConfirmedInserted() {
        guard let id = LatestResultStore.load()?.id else { return }
        lastConfirmedInsertedID = id
        UserDefaults.standard.set(id, forKey: "fd.lastInsertedID")
    }

    private func returnToHost(hint: String?, openedAt: Date) async {
        guard phase == .listening || phase == .ready || phase == .processing else {
            handoffMessage = errorMessage ?? "Couldn't start recording."
            return
        }
        guard Prefs.bool(Prefs.autoReturn) else {
            lastReturnReport = "Auto-return is off in Settings."
            handoffMessage = "Recording started. Swipe back to your app (or tap its name at the top left)."
            return
        }
        let report = await HostReturn.attempt(hostHint: hint, startedAt: openedAt)
        lastReturnReport = report.summary
        handoffReturned = report.returned
        if report.returned {
            // iOS moves this app to the background by itself; leave the overlay up for a moment in case it doesn't.
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if UIApplication.shared.applicationState == .active {
                handoffMessage = "Recording started. Swipe back to your app."
            }
        } else {
            handoffMessage = "Recording started. Swipe back to your app: use the back arrow at the top left, or swipe along the bottom edge."
        }
    }

    // MARK: - Ping / diagnostics

    /// The keyboard's "is a session alive?" question. Silence means no session.
    private func answerPing() {
        switch phase {
        case .idle: return
        case .ready: DarwinNotifier.post(DarwinName.pongReady)
        case .listening: DarwinNotifier.post(DarwinName.pongRecording)
        case .processing: DarwinNotifier.post(DarwinName.pongProcessing)
        }
    }

    func pingKeyboard() {
        pingSentAt = Date()
        keyboardPingResult = "Waiting for the keyboard…"
        DarwinNotifier.post(DarwinName.keyboardPing)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, self.keyboardPingResult == "Waiting for the keyboard…" else { return }
            self.keyboardPingResult = "No answer: the keyboard isn't visible, or Darwin notifications don't reach it."
        }
    }

    var diagnosticLines: [DiagLine] {
        var lines = Diagnostics.baseLines()
        lines.append(DiagLine(label: "Session", value: String(describing: phase) + (sessionEndsAt.map { ", ends " + $0.formatted(date: .omitted, time: .shortened) } ?? (isSessionActive ? ", until stopped" : "")),
                              status: isSessionActive ? .ok : .warn))
        lines.append(DiagLine(label: "Audio engine running", value: engine.isRunning ? "yes" : "no", status: engine.isRunning ? .ok : .warn))
        lines.append(DiagLine(label: "Voice processing", value: voiceProcessingActive ? "on" : "off"))
        lines.append(DiagLine(label: "Keyboard ping", value: keyboardPingResult))
        lines.append(DiagLine(label: "Last auto-return", value: lastReturnReport))
        lines.append(DiagLine(label: "Remote-keyboard observer", value: HostAppObserver.shared.isAvailable ? "attached" : "not available",
                              status: HostAppObserver.shared.isAvailable ? .ok : .warn))
        lines.append(DiagLine(label: "Last host app seen", value: HostAppObserver.shared.lastBundle ?? "none"))
        let model = LLMModel.selected
        let modelReady = ModelFiles.readyURL(for: model) != nil
        lines.append(DiagLine(label: "Cleanup engine", value: Prefs.string(Prefs.cleanupEngine, default: CleanupEngines.defaultID)))
        lines.append(DiagLine(label: "Onboard model (in-app)", value: model.rawValue + (modelReady ? " (verified)" : " (not downloaded; falls back to 1.5B/rules)") + (LlamaRunner.isCompiledIn ? "" : ", llama.cpp not in this build"),
                              status: modelReady && LlamaRunner.isCompiledIn ? .ok : .warn))
        let kbReady = ModelFiles.readyURL(for: LLMModel.keyboardModel) != nil
        lines.append(DiagLine(label: "Onboard model (keyboard)", value: LLMModel.keyboardModel.rawValue + (kbReady ? " (verified, CPU)" : " (not downloaded)"),
                              status: kbReady ? .ok : .warn))
        lines.append(DiagLine(label: "Model runtime", value: llamaStatus.loaded))
        lines.append(DiagLine(label: "Last model run", value: llamaStatus.lastRun))
        lines.append(DiagLine(label: "Speech engine", value: Prefs.string(Prefs.speechEngine, default: SpeechEngines.defaultID) + " / Whisper " + WhisperStore.shared.summary))
        lines.append(DiagLine(label: "Last result hand-off", value: lastHandoffReport))
        lines.append(DiagLine(label: "AFM background state", value: AFMProbeState.summary() ?? "no rate-limited error recorded"))
        lines.append(DiagLine(label: "AFM polish", value: lastAFMPolishReport))
        lines.append(DiagLine(label: "AFM extension polish", value: AFMPolishHandoff.summary() ?? "no extension polish yet"))
        lines.append(DiagLine(label: "AFM keyboard probe", value: AFMProbeResult.summary() ?? "no probe run yet", status: AFMProbeResult.status))
        if let probeDetail = AFMProbeResult.detail {
            lines.append(DiagLine(label: "AFM probe calls", value: probeDetail))
        }
        let events = KeyboardEventLog.recent(limit: 8)
        lines.append(DiagLine(label: "Keyboard hand-off log", value: events.isEmpty ? "none (keyboard hasn't logged, or no shared container)" : events.joined(separator: " | ")))
        if let kb = SharedFiles.read("diag-keyboard.json") {
            let t = kb["time"] as? Double ?? 0
            lines.append(DiagLine(label: "Keyboard report", value: (kb["summary"] as? String ?? "?") + " (" + Diagnostics.format(Date().timeIntervalSince1970 - t) + " ago)"))
        }
        return lines
    }

    // MARK: - Audio

    private func startAudio(useVoiceProcessing: Bool) throws {
        let boost = Prefs.bool(Prefs.boostQuiet)
        let session = AVAudioSession.sharedInstance()
        voiceProcessingActive = false
        if useVoiceProcessing {
            // Noise suppression + automatic gain control. Experimental: if it can't start, fall back to the plain input.
            do {
                try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.duckOthers, .defaultToSpeaker])
                try session.setActive(true, options: .notifyOthersOnDeactivation)
                let input = engine.inputNode
                try input.setVoiceProcessingEnabled(true)
                input.isVoiceProcessingAGCEnabled = true
                try installTapAndStart()
                voiceProcessingActive = true
                return
            } catch {
                teardownAudio()
                try? engine.inputNode.setVoiceProcessingEnabled(false)
            }
        }
        // .measurement turns the system's own gain and filtering off; with the software gain on, the default mode is
        // better for quiet speech, because the system may lift it too.
        try session.setCategory(.record, mode: boost ? .default : .measurement, options: [.duckOthers])
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        try? engine.inputNode.setVoiceProcessingEnabled(false)
        try installTapAndStart()
    }

    private func installTapAndStart() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw DictationError.noMicrophone }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.makeTapBlock(tap))
        engine.prepare()
        try engine.start()
    }

    // Built outside the main actor: this closure runs on the audio thread.
    nonisolated private static func makeTapBlock(_ tap: TapContext) -> AVAudioNodeTapBlock {
        return { buffer, _ in tap.handle(buffer) }
    }

    // MARK: - Session state

    private var sessionState: SessionState {
        switch phase {
        case .idle: return .none
        case .ready: return .ready
        case .listening: return .recording
        case .processing: return .processing
        }
    }

    private func publishState() {
        store.setState(sessionState)
        DarwinNotifier.post(DarwinName.stateChanged)
    }

    /// An idle session ends after the length chosen in Settings (never when set to "until stopped").
    private func extendSession() {
        let minutes = Prefs.sessionLength
        sessionEndsAt = minutes > 0 ? Date().addingTimeInterval(Double(minutes) * 60) : nil
    }

    private func startHeartbeat() {
        publishState()
        Diagnostics.writeOwnProbe()
        heartbeat?.invalidate()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        if phase == .ready, let end = sessionEndsAt, Date() > end {
            Task { await endSession() }
            return
        }
        store.setState(sessionState)
    }

    private func teardownAudio() {
        tap.configure(speech: nil, normalize: false, sink: nil)
        speech?.cancel(); speech = nil
        sink?.close(); sink = nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        heartbeat?.invalidate()
        heartbeat = nil
        store.setState(.none)
        DarwinNotifier.post(DarwinName.stateChanged)
    }

    private static func requestPermissions() async -> Bool {
        // Fast path: both permissions are usually already granted, and each async request costs a daemon
        // round-trip on every session start — part of the 1–2 s first-tap delay. Only ask when not yet decided.
        if SFSpeechRecognizer.authorizationStatus() == .authorized,
           AVAudioSession.sharedInstance().recordPermission == .granted {
            return true
        }
        let speech = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard speech == .authorized else { return false }
        // AVAudioSession has no async requestRecordPermission() (only the callback form),
        // so wrap it in a continuation like the speech authorization above.
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            AVAudioSession.sharedInstance().requestRecordPermission { continuation.resume(returning: $0) }
        }
    }
}
