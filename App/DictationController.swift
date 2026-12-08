import AVFoundation
import Speech
import UIKit
import FlowCleanup

enum DictationError: LocalizedError {
    case noMicrophone
    var errorDescription: String? { "No microphone input is available." }
}

/// Lets the real-time audio tap feed whichever recognition request is current.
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

/// Live dictation with Apple's Speech framework. The audio session stays active in the background
/// (UIBackgroundModes = audio), so the user can switch back to another app while it keeps listening
/// and stop from the keyboard.
@MainActor
final class DictationController: ObservableObject {
    enum Phase { case idle, listening, processing }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var liveText = ""
    @Published private(set) var finalText = ""
    @Published private(set) var usedAIPolish = false
    /// The last raw transcript and the rules-only result, for the raw vs cleaned comparison.
    @Published private(set) var lastRaw = ""
    @Published private(set) var lastRulesText = ""
    @Published private(set) var lastAIStatus = ""
    @Published var errorMessage: String?

    private let engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let requestBox = RequestBox()
    private let store = HandoffStore()
    private var task: SFSpeechRecognitionTask?
    private var currentRequest: SFSpeechAudioBufferRecognitionRequest?
    private var currentSegment: UUID?
    private var segmentFinished = false
    private var committed = ""   // text from recognition segments that already ended
    private var partial = ""     // best guess for the current segment
    private var restarts = 0
    private var isStarting = false
    private var isStopping = false
    private var heartbeat: Timer?
    private var stopObserver: DarwinObserver?
    private var interruptionObserver: NSObjectProtocol?

    init() {
        store.setRecording(false)
        stopObserver = DarwinObserver(name: DarwinName.stopRequested) { [weak self] in
            guard let self else { return }
            Task { @MainActor in await self.stop() }
        }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            Task { @MainActor in await self.stop() }
        }
    }

    // MARK: - Public

    func handle(url: URL) {
        guard url.scheme?.lowercased() == AppConfig.urlScheme.lowercased() else { return }
        if url.host == "stop" {
            Task { await stop() }
        } else {
            Task { await start() }
        }
    }

    func toggle() {
        Task {
            if phase == .listening { await stop() } else { await start() }
        }
    }

    func start() async {
        guard phase == .idle, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        errorMessage = nil

        guard await Self.requestPermissions() else {
            errorMessage = "Allow Microphone and Speech Recognition for Flow Dictate in Settings."
            return
        }
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "Speech recognition is unavailable right now."
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            committed = ""; partial = ""; liveText = ""; finalText = ""; restarts = 0
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw DictationError.noMicrophone }
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: format, block: Self.makeTapBlock(requestBox))
            engine.prepare()
            try engine.start()

            phase = .listening
            startRecognitionSegment(using: recognizer)
            startHeartbeat()
        } catch {
            teardownAudio()
            errorMessage = "Couldn't start dictation: \(error.localizedDescription)"
        }
    }

    func stop() async {
        guard phase == .listening, !isStopping else { return }
        isStopping = true
        phase = .processing
        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "FinishDictation", expirationHandler: nil)
        defer { UIApplication.shared.endBackgroundTask(backgroundTask) }

        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        currentRequest?.endAudio()
        var waited = 0
        while currentSegment != nil, !segmentFinished, waited < 20 { // up to 2 s for the final result
            try? await Task.sleep(nanoseconds: 100_000_000)
            waited += 1
        }
        task?.cancel()
        task = nil
        currentRequest = nil
        currentSegment = nil
        requestBox.set(nil)
        let raw = Self.join(committed, partial)
        committed = ""; partial = ""
        teardownAudio()

        let result = await TextPipeline.process(
            raw,
            aiPolish: Prefs.bool(Prefs.aiPolish),
            spokenPunctuation: Prefs.bool(Prefs.spokenPunctuation)
        )
        finalText = result.text
        usedAIPolish = result.usedAI
        lastRaw = raw
        lastRulesText = result.rulesText
        lastAIStatus = result.aiStatus
        if result.text.isEmpty {
            errorMessage = "Didn't catch anything. Try again."
        } else {
            store.save(result.text)
            UIPasteboard.general.string = result.text
        }
        DarwinNotifier.post(DarwinName.dictationFinished)
        phase = .idle
        isStopping = false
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
        requestBox.set(request)
        task = recognizer.recognitionTask(with: request, resultHandler: Self.makeResultHandler(owner: self, segment: segment))
    }

    private func handleResult(segment: UUID, text: String?, isFinal: Bool, failed: Bool) {
        guard segment == currentSegment else { return }
        if let text { partial = text }
        liveText = Self.join(committed, partial)
        guard isFinal || failed else { return }

        committed = Self.join(committed, partial)
        partial = ""
        segmentFinished = true
        requestBox.set(nil)

        // The recognizer ended on its own (long pause, server time limit): keep listening.
        guard phase == .listening, !isStopping else { return }
        restarts += 1
        guard restarts < 50 else {
            Task { await stop() }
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
            let failed = error != nil
            guard let owner else { return }
            Task { @MainActor in
                owner.handleResult(segment: segment, text: text, isFinal: isFinal, failed: failed)
            }
        }
    }

    // MARK: - Helpers

    private func startHeartbeat() {
        let store = self.store
        store.setRecording(true)
        DarwinNotifier.post(DarwinName.stateChanged)
        heartbeat?.invalidate()
        heartbeat = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            store.setRecording(true)
        }
    }

    private func teardownAudio() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        heartbeat?.invalidate()
        heartbeat = nil
        store.setRecording(false)
        DarwinNotifier.post(DarwinName.stateChanged)
    }

    private static func requestPermissions() async -> Bool {
        let speech = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard speech == .authorized else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    private static func join(_ a: String, _ b: String) -> String {
        let a = a.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = b.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        return a + " " + b
    }
}
