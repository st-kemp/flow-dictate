import AVFoundation
import Speech
import FlowCleanup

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

/// Apple's on-device recognizer. A recognition task ends on its own after a long pause or a time limit, so this keeps
/// starting new tasks while recording, and joins everything with TranscriptAccumulator (since iOS 18 each pause
/// starts a fresh transcription, so the final result of a task only holds the last stretch).
@MainActor
final class AppleSpeechEngine: SpeechEngine {
    let id = "apple-speech"
    let displayName = "Apple Speech (on-device)"
    var isAvailable: Bool { recognizer?.isAvailable ?? false }
    var onTranscript: ((String) -> Void)?
    var onProblem: ((String) -> Void)?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let requestBox = RequestBox()
    private var config = SpeechConfig(addsPunctuation: false, contextualStrings: [])
    private var task: SFSpeechRecognitionTask?
    private var currentRequest: SFSpeechAudioBufferRecognitionRequest?
    private var currentSegment: UUID?
    private var segmentFinished = false
    private var transcript = TranscriptAccumulator()
    private var recentRestarts: [Date] = []
    private var running = false

    func begin(_ config: SpeechConfig) -> Bool {
        guard let recognizer, recognizer.isAvailable else { return false }
        self.config = config
        transcript = TranscriptAccumulator()
        recentRestarts = []
        running = true
        startSegment(using: recognizer)
        return true
    }

    nonisolated func feed(_ buffer: AVAudioPCMBuffer) {
        requestBox.append(buffer)
    }

    func finish() async -> String {
        running = false
        requestBox.set(nil)
        currentRequest?.endAudio()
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
        return transcript.text
    }

    func cancel() {
        running = false
        requestBox.set(nil)
        task?.cancel()
        task = nil
        currentRequest = nil
        currentSegment = nil
    }

    // MARK: - Segments

    private func startSegment(using recognizer: SFSpeechRecognizer) {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = config.addsPunctuation
        if !config.contextualStrings.isEmpty { request.contextualStrings = config.contextualStrings }
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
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
        onTranscript?(transcript.text)
        guard isFinal || failed else { return }

        transcript.finish()
        onTranscript?(transcript.text)
        segmentFinished = true
        requestBox.set(nil)

        // The task ended on its own (long pause, time limit, "no speech" error): keep listening with a new task.
        // Only give up if it keeps failing immediately (10 restarts within 10 seconds).
        guard running else { return }
        let now = Date()
        recentRestarts = recentRestarts.filter { now.timeIntervalSince($0) < 10 } + [now]
        guard recentRestarts.count < 10 else {
            running = false
            onProblem?("Speech recognition keeps stopping. Kept what was heard so far.")
            return
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, self.running, let recognizer = self.recognizer else { return }
            self.startSegment(using: recognizer)
        }
    }

    // Built outside the main actor: these closures run on recognizer threads.
    nonisolated private static func makeResultHandler(
        owner: AppleSpeechEngine, segment: UUID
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
}
