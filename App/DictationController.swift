import AVFoundation
import Speech
import UIKit
import FlowCleanup

enum DictationError: LocalizedError {
    case noMicrophone
    var errorDescription: String? { "No microphone input is available." }
}

/// Lets the real-time audio tap feed whichever recognition request is current (none while the session idles).
final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func set(_ newValue: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock(); request = newValue; lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); let current = request; lock.unlock()
        current?.append(buffer)
    }
}

/// Live dictation with Apple's Speech framework, in sessions.
///
/// A session keeps the microphone engine running with the audio session active (UIBackgroundModes = audio), so the
/// app stays alive in the background for a few minutes. While a session is active the keyboard starts and stops
/// recording with Darwin notifications, without leaving the app the user is typing in. Each result goes to the
/// App Group (HandoffStore) and the clipboard with a marker, then dictationFinished tells the keyboard to insert it.
@MainActor
final class DictationController: ObservableObject {
    enum Phase { case idle, ready, listening, processing }

    /// An idle session ends after this long without recording.
    static let sessionTimeout: TimeInterval = 8 * 60

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var liveText = ""
    @Published private(set) var finalText = ""
    @Published private(set) var usedAIPolish = false
    /// The last raw transcript and the rules-only result, for the raw vs cleaned comparison.
    @Published private(set) var lastRaw = ""
    @Published private(set) var lastRulesText = ""
    @Published private(set) var lastAIStatus = ""
    @Published private(set) var lastStyle = StyleStore.current
    @Published private(set) var lastSpeechSeconds: Double = 0
    @Published private(set) var lastCleanupSeconds: Double = 0
    @Published private(set) var lastEngine = "rules"
    @Published private(set) var lastEngineRuns: [EngineRun] = []
    /// Bumped after every finished dictation (the Test Lab waits on it).
    @Published private(set) var resultCounter = 0
    @Published private(set) var sessionEndsAt: Date?
    @Published var errorMessage: String?
    /// The Test Lab turns this off so its recordings don't go to the keyboard, clipboard or History.
    var deliversResults = true

    var isSessionActive: Bool { phase != .idle }
    var isNotRecording: Bool { phase == .idle || phase == .ready }

    private let engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let requestBox = RequestBox()
    private let store = HandoffStore()
    private var task: SFSpeechRecognitionTask?
    private var currentRequest: SFSpeechAudioBufferRecognitionRequest?
    private var currentSegment: UUID?
    private var segmentFinished = false
    /// Joins utterances: on iOS 18+ on-device recognition restarts bestTranscription after every pause.
    private var transcript = TranscriptAccumulator()
    private var recentRestarts: [Date] = []
    private var recordingStartedAt = Date()
    private var isStarting = false
    private var isStopping = false
    private var heartbeat: Timer?
    private var observers: [DarwinObserver] = []
    private var interruptionObserver: NSObjectProtocol?

    init() {
        store.setState(.none)
        observers = [
            DarwinObserver(name: DarwinName.startRequested) { [weak self] in
                Task { @MainActor in await self?.startListening() }
            },
            DarwinObserver(name: DarwinName.stopRequested) { [weak self] in
                Task { @MainActor in await self?.stopListening() }
            },
            DarwinObserver(name: DarwinName.endSessionRequested) { [weak self] in
                Task { @MainActor in await self?.endSession() }
            },
        ]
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

    func handle(url: URL) {
        guard url.scheme?.lowercased() == AppConfig.urlScheme.lowercased() else { return }
        if let styleName = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "style" })?.value,
           let style = WritingStyle(rawValue: styleName) {
            StyleStore.current = style // the App Group may be missing with free signing
        }
        switch url.host {
        case "stop": Task { await stopListening() }
        case "session": Task { await activateSession() }
        default: Task { await startListening() }
        }
    }

    func toggle() {
        Task {
            if phase == .listening { await stopListening() } else { await startListening() }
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
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw DictationError.noMicrophone }
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.makeTapBlock(requestBox))
            engine.prepare()
            try engine.start()
        } catch {
            teardownAudio()
            errorMessage = "Couldn't start dictation: \(error.localizedDescription)"
            return false
        }
        phase = .ready
        extendSession()
        startHeartbeat()
        return true
    }

    func startListening() async {
        guard phase == .idle || phase == .ready, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        guard await activateSession() else { return }
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "Speech recognition is unavailable right now."
            return
        }
        errorMessage = nil
        transcript = TranscriptAccumulator(); liveText = ""; finalText = ""; recentRestarts = []
        lastRaw = ""; lastRulesText = ""; lastAIStatus = ""
        recordingStartedAt = Date()
        phase = .listening
        publishState()
        startRecognitionSegment(using: recognizer)
    }

    func stopListening() async {
        guard phase == .listening, !isStopping else { return }
        isStopping = true
        defer { isStopping = false }
        phase = .processing
        publishState()
        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "FinishDictation", expirationHandler: nil)
        defer { UIApplication.shared.endBackgroundTask(backgroundTask) }

        // The engine keeps running for the session; just stop feeding the recognizer.
        requestBox.set(nil)
        currentRequest?.endAudio()
        lastSpeechSeconds = Date().timeIntervalSince(recordingStartedAt)
        var waited = 0
        while currentSegment != nil, !segmentFinished, waited < 40 { // up to 4 s for the final result
            try? await Task.sleep(nanoseconds: 100_000_000)
            waited += 1
        }
        task?.cancel()
        task = nil
        currentRequest = nil
        currentSegment = nil
        transcript.finish()
        let raw = transcript.text
        transcript = TranscriptAccumulator()
        lastRaw = raw
        lastAIStatus = "Cleaning up…"

        let style = StyleStore.current
        lastStyle = style
        let cleanupStart = Date()
        let result = await TextPipeline.process(
            raw,
            aiPolish: Prefs.bool(Prefs.aiPolish),
            spokenPunctuation: Prefs.bool(Prefs.spokenPunctuation),
            style: style
        )
        lastEngine = result.engine
        lastEngineRuns = result.runs
        lastCleanupSeconds = Date().timeIntervalSince(cleanupStart)
        finalText = result.text
        usedAIPolish = result.usedAI
        lastRulesText = result.rulesText
        lastAIStatus = result.aiStatus
        if result.text.isEmpty {
            errorMessage = "Didn't catch anything. Try again."
        } else if deliversResults {
            let id = store.save(result.text)
            PasteboardHandoff.write(text: result.text, id: id)
            HistoryStore.append(HistoryEntry(id: id, date: Date(), text: result.text, raw: raw,
                                             style: style.rawValue, usedAI: result.usedAI))
        }
        phase = engine.isRunning ? .ready : .idle
        if phase == .ready { extendSession() }
        publishState()
        if deliversResults { DarwinNotifier.post(DarwinName.dictationFinished) }
        resultCounter += 1
    }

    func endSession() async {
        if phase == .listening || phase == .processing { return }
        phase = .idle
        sessionEndsAt = nil
        teardownAudio()
    }

    // MARK: - Recognition

    private func startRecognitionSegment(using recognizer: SFSpeechRecognizer) {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        let segment = UUID()
        currentSegment = segment
        segmentFinished = false
        currentRequest = request
        transcript.beginTask()
        requestBox.set(request)
        task = recognizer.recognitionTask(with: request, resultHandler: Self.makeResultHandler(owner: self, segment: segment))
    }

    private func handleResult(segment: UUID, text: String?, utteranceEnded: Bool, isFinal: Bool, failed: Bool) {
        guard segment == currentSegment else { return }
        if let text { transcript.update(text, utteranceEnded: utteranceEnded, isFinal: isFinal) }
        liveText = transcript.text
        guard isFinal || failed else { return }

        transcript.finish()
        liveText = transcript.text
        segmentFinished = true
        requestBox.set(nil)

        // The recognizer ended on its own (long pause, time limit, "no speech" error): keep listening with a new
        // task. Only give up if it keeps failing immediately (10 restarts within 10 seconds).
        guard phase == .listening, !isStopping else { return }
        let now = Date()
        recentRestarts = recentRestarts.filter { now.timeIntervalSince($0) < 10 } + [now]
        guard recentRestarts.count < 10 else {
            errorMessage = "Speech recognition keeps stopping. Kept what was heard so far."
            Task { await stopListening() }
            return
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, self.phase == .listening, !self.isStopping, let recognizer = self.recognizer else { return }
            self.startRecognitionSegment(using: recognizer)
        }
    }

    // Built outside the main actor: these closures run on audio / recognizer threads.
    nonisolated private static func makeTapBlock(_ box: RequestBox) -> AVAudioNodeTapBlock {
        return { buffer, _ in box.append(buffer) }
    }

    nonisolated private static func makeResultHandler(
        owner: DictationController, segment: UUID
    ) -> (SFSpeechRecognitionResult?, Error?) -> Void {
        return { [weak owner] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            // iOS 18+ marks the end of each utterance with metadata (and real confidences); the next result
            // starts a new transcription.
            let utteranceEnded = result.map { r in
                r.speechRecognitionMetadata != nil || (r.bestTranscription.segments.first?.confidence ?? 0) > 0
            } ?? false
            let failed = error != nil
            guard let owner else { return }
            Task { @MainActor in
                owner.handleResult(segment: segment, text: text, utteranceEnded: utteranceEnded, isFinal: isFinal, failed: failed)
            }
        }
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

    private func extendSession() {
        sessionEndsAt = Date().addingTimeInterval(Self.sessionTimeout)
    }

    private func startHeartbeat() {
        publishState()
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
        requestBox.set(nil)
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        heartbeat?.invalidate()
        heartbeat = nil
        store.setState(.none)
        DarwinNotifier.post(DarwinName.stateChanged)
    }

    private static func requestPermissions() async -> Bool {
        let speech = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard speech == .authorized else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }
}
