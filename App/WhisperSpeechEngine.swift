import AVFoundation
import Foundation
#if canImport(WhisperKit)
import CoreML
import WhisperKit
#endif

enum WhisperSupport {
    static var isCompiledIn: Bool {
        #if canImport(WhisperKit)
        return true
        #else
        return false
        #endif
    }
}

/// Whisper models (Core ML, argmaxinc/whisperkit-coreml on Hugging Face), downloaded on first use.
enum WhisperVariant: String, CaseIterable, Identifiable {
    case small = "openai_whisper-small.en_217MB"
    case base = "openai_whisper-base.en"

    var id: String { rawValue }
    var engineID: String { self == .small ? "whisper-small" : "whisper-base" }
    var title: String { self == .small ? "Whisper small.en (accurate, 217 MB)" : "Whisper base.en (fast, about 150 MB)" }

    static func forEngine(_ id: String) -> WhisperVariant? { allCases.first { $0.engineID == id } }
}

/// Downloads and loads WhisperKit models. Models live in Application Support/Models/whisper (excluded from backup).
@MainActor
final class WhisperStore: ObservableObject {
    static let shared = WhisperStore()

    enum State: Equatable { case missing, downloading(Double), loading, ready, failed(String) }

    @Published private(set) var states: [WhisperVariant: State] = [:]
    #if canImport(WhisperKit)
    private var kits: [WhisperVariant: WhisperKit] = [:]
    #endif
    private var downloads: [WhisperVariant: Task<URL?, Never>] = [:]

    private init() {
        for v in WhisperVariant.allCases { states[v] = folder(v) != nil ? .ready : .missing }
    }

    func state(_ v: WhisperVariant) -> State { states[v] ?? .missing }

    var summary: String {
        WhisperVariant.allCases.map { v -> String in
            let s: String
            switch state(v) {
            case .missing: s = "not downloaded"
            case .downloading(let f): s = "downloading " + String(Int(f * 100)) + "%"
            case .loading: s = "loading"
            case .ready: s = "ready"
            case .failed(let m): s = "failed: " + m
            }
            return v.engineID + " " + s
        }.joined(separator: ", ") + (WhisperSupport.isCompiledIn ? "" : " (WhisperKit not in this build)")
    }

    static var baseDirectory: URL {
        let dir = ModelFiles.directory.appendingPathComponent("whisper", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func folderKey(_ v: WhisperVariant) -> String { "whisperFolder." + v.rawValue }

    /// The downloaded model folder (stored relative to Application Support so it survives container moves).
    func folder(_ v: WhisperVariant) -> URL? {
        guard let rel = UserDefaults.standard.string(forKey: folderKey(v)) else { return nil }
        let url = Self.baseDirectory.appendingPathComponent(rel, isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Starts (or joins) the download. Returns the model folder, or nil on failure.
    @discardableResult
    func download(_ v: WhisperVariant) async -> URL? {
        if let f = folder(v) {
            if state(v) != .loading { states[v] = .ready }
            return f
        }
        if let running = downloads[v] { return await running.value }
        #if canImport(WhisperKit)
        states[v] = .downloading(0)
        let base = Self.baseDirectory
        let task = Task<URL?, Never> {
            do {
                let url = try await WhisperKit.download(variant: v.rawValue, downloadBase: base, useBackgroundSession: false,
                                                        from: "argmaxinc/whisperkit-coreml") { progress in
                    let f = progress.fractionCompleted
                    Task { @MainActor in WhisperStore.shared.states[v] = .downloading(f) }
                }
                return url
            } catch {
                let message = error.localizedDescription
                await MainActor.run { WhisperStore.shared.states[v] = .failed(message) }
                return nil
            }
        }
        downloads[v] = task
        let url = await task.value
        downloads[v] = nil
        if let url {
            let rel = url.path.replacingOccurrences(of: base.path + "/", with: "")
            UserDefaults.standard.set(rel, forKey: folderKey(v))
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutable = base
            try? mutable.setResourceValues(values)
            states[v] = .ready
        }
        return url
        #else
        states[v] = .failed("WhisperKit isn't in this build")
        return nil
        #endif
    }

    private func kitLoaded(_ v: WhisperVariant) -> Bool {
        #if canImport(WhisperKit)
        return kits[v] != nil
        #else
        return false
        #endif
    }

    func delete(_ v: WhisperVariant) {
        #if canImport(WhisperKit)
        kits[v] = nil
        #endif
        if let f = folder(v) { try? FileManager.default.removeItem(at: f) }
        UserDefaults.standard.removeObject(forKey: folderKey(v))
        states[v] = .missing
    }

    func unloadAll() {
        #if canImport(WhisperKit)
        kits.removeAll()
        #endif
    }

    #if canImport(WhisperKit)
    /// The loaded pipeline. Neural Engine + CPU only (no GPU: the app often transcribes in the background).
    func kit(_ v: WhisperVariant) async throws -> WhisperKit {
        if let k = kits[v] { return k }
        guard let folder = await download(v) else { throw ModelError.message("Whisper model not downloaded") }
        states[v] = .loading
        let compute = ModelComputeOptions(melCompute: .cpuOnly, audioEncoderCompute: .cpuAndNeuralEngine,
                                          textDecoderCompute: .cpuAndNeuralEngine)
        let config = WhisperKitConfig(model: v.rawValue, downloadBase: Self.baseDirectory, modelFolder: folder.path,
                                      computeOptions: compute, verbose: false, prewarm: false, load: true, download: false)
        do {
            let k = try await WhisperKit(config)
            kits[v] = k
            states[v] = .ready
            return k
        } catch {
            states[v] = .failed(error.localizedDescription)
            throw error
        }
    }
    #endif
}

/// Collects microphone audio as 16 kHz mono Float32 (Whisper's input) on the audio thread.
final class PCMCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    /// 20 minutes at 16 kHz.
    private let maxSamples = 16_000 * 60 * 20

    func reset() {
        lock.lock(); samples = []; samples.reserveCapacity(16_000 * 60); lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        guard samples.count < maxSamples else { return }
        if inputFormat != buffer.format {
            inputFormat = buffer.format
            converter = AVAudioConverter(from: buffer.format, to: outFormat)
        }
        guard let converter else { return }
        let ratio = outFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        if let data = out.floatChannelData?[0], out.frameLength > 0 {
            samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
        }
    }

    func take() -> [Float] {
        lock.lock(); defer { lock.unlock() }
        let s = samples
        samples = []
        return s
    }
}

/// Voice-activity gate and loudness normalization for Whisper's input.
enum WhisperAudio {
    /// 30 ms frames; a frame is speech when its RMS is well above the recording's noise floor.
    static func speechFraction(_ x: [Float]) -> (fraction: Double, peakRMS: Float) {
        let frame = 480
        guard x.count >= frame else { return (0, 0) }
        var rms: [Float] = []
        rms.reserveCapacity(x.count / frame)
        var i = 0
        while i + frame <= x.count {
            var sum: Float = 0
            for j in i..<(i + frame) { sum += x[j] * x[j] }
            rms.append((sum / Float(frame)).squareRoot())
            i += frame
        }
        let sorted = rms.sorted()
        let floor = max(sorted[sorted.count / 10], 0.0003)
        let threshold = max(floor * 3, 0.002)
        let speech = rms.filter { $0 > threshold }.count
        return (Double(speech) / Double(rms.count), sorted.last ?? 0)
    }

    /// Scales the speech to about -20 dBFS RMS (measured over the loud frames), with a peak limit.
    static func normalize(_ x: [Float]) -> [Float] {
        let frame = 480
        var loud: [Float] = []
        var i = 0
        var peak: Float = 0
        while i + frame <= x.count {
            var sum: Float = 0
            for j in i..<(i + frame) { sum += x[j] * x[j]; peak = max(peak, abs(x[j])) }
            loud.append((sum / Float(frame)).squareRoot())
            i += frame
        }
        guard !loud.isEmpty, peak > 0 else { return x }
        loud.sort()
        let speechRMS = loud[Int(Double(loud.count - 1) * 0.9)]
        guard speechRMS > 0 else { return x }
        let target: Float = 0.1   // -20 dBFS
        let gain = min(target / speechRMS, 0.95 / peak, 30)
        guard abs(gain - 1) > 0.05 else { return x }
        return x.map { $0 * gain }
    }
}

/// "Whisper mode": OpenAI Whisper (small.en, or base.en as the fast tier) through WhisperKit, run once after stop on
/// the whole recording (16 kHz mono, VAD gate, normalized). Apple Speech runs alongside for the live preview and as
/// the fallback when the Whisper model isn't downloaded yet or fails.
@MainActor
final class WhisperSpeechEngine: SpeechEngine {
    let variant: WhisperVariant
    var id: String { variant.engineID }
    var displayName: String { variant.title }
    var isAvailable: Bool { WhisperSupport.isCompiledIn }
    var onTranscript: ((String) -> Void)? {
        didSet { live.onTranscript = onTranscript }
    }
    var onProblem: ((String) -> Void)?

    private let live = AppleSpeechEngine()
    private let collector = PCMCollector()
    private var liveOK = false
    /// What happened on the last finish(), for the Test Lab export.
    private(set) var lastNote = ""

    init(variant: WhisperVariant) {
        self.variant = variant
        live.onProblem = { _ in }   // a live-preview problem must not stop the Whisper recording
    }

    func begin(_ config: SpeechConfig) -> Bool {
        collector.reset()
        liveOK = live.begin(config)
        if !liveOK { onTranscript?("Recording… (Whisper transcribes when you stop)") }
        // Download (first use) and load in the background while the user speaks.
        Task { @MainActor in
            #if canImport(WhisperKit)
            _ = try? await WhisperStore.shared.kit(variant)
            #endif
        }
        return true
    }

    nonisolated func feed(_ buffer: AVAudioPCMBuffer) {
        collector.append(buffer)
        live.feed(buffer)
    }

    func finish() async -> String {
        var appleText = ""
        if liveOK { appleText = await live.finish() }
        let audio = collector.take()
        let seconds = Double(audio.count) / 16_000
        let (fraction, peak) = WhisperAudio.speechFraction(audio)
        // VAD gate: nothing that looks like speech, so don't let Whisper invent text from noise.
        guard seconds >= 0.4, fraction >= 0.03, peak >= 0.003 else {
            lastNote = "vad_gate: no speech (" + String(format: "%.0f%%", fraction * 100) + " speech frames)"
            WhisperEngineLog.last = lastNote
            return appleText
        }
        #if canImport(WhisperKit)
        do {
            // Don't hold Stop hostage to a first-time download or a slow first load: wait briefly, then use the Apple Speech
            // text (the model keeps downloading/loading in the background for next time).
            let downloading: Bool = await MainActor.run {
                if case .downloading = WhisperStore.shared.state(variant) { return true }
                return false
            }
            let limit: Double = downloading ? 3 : 20
            guard let kit = await readyKit(within: limit) else {
                lastNote = "whisper model not ready after " + String(Int(limit)) + " s: Apple Speech used (it keeps preparing for next time)"
                WhisperEngineLog.last = lastNote
                return appleText
            }
            let samples = WhisperAudio.normalize(audio)
            let options = DecodingOptions(verbose: false, task: .transcribe, language: "en", temperature: 0,
                                          usePrefillPrompt: true, skipSpecialTokens: true, withoutTimestamps: true,
                                          noSpeechThreshold: 0.6, chunkingStrategy: .vad)
            let start = Date()
            let results = try await kit.transcribe(audioArray: samples, decodeOptions: options)
            let text = results.map(\.text).joined(separator: " ")
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            lastNote = variant.engineID + " " + String(format: "%.1f s audio in %.1f s", seconds, Date().timeIntervalSince(start))
            WhisperEngineLog.last = lastNote
            if text.isEmpty || WhisperAudio.isHallucination(text) {
                lastNote += ", empty/hallucinated: Apple Speech used"
                WhisperEngineLog.last = lastNote
                return appleText
            }
            return text
        } catch {
            lastNote = "whisper failed (" + error.localizedDescription + "): Apple Speech used"
            WhisperEngineLog.last = lastNote
            return appleText
        }
        #else
        return appleText
        #endif
    }

    #if canImport(WhisperKit)
    /// The Whisper pipeline, or nil if it isn't ready within the time limit (the load itself keeps going).
    private func readyKit(within seconds: Double) async -> WhisperKit? {
        let variant = self.variant
        return await withCheckedContinuation { (cont: CheckedContinuation<WhisperKit?, Never>) in
            let gate = OneShotGate()
            Task {
                let k = try? await WhisperStore.shared.kit(variant)
                if gate.claim() { cont.resume(returning: k) }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if gate.claim() { cont.resume(returning: nil) }
            }
        }
    }
    #endif

    func cancel() {
        live.cancel()
        _ = collector.take()
    }
}

/// Last Whisper run, for Diagnostics and Test Lab settings.
enum WhisperEngineLog {
    @MainActor static var last = "none yet"
}

extension WhisperAudio {
    /// Whisper's typical outputs for noise or silence.
    static func isHallucination(_ text: String) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        return ["thank you", "thanks for watching", "you", "bye", "[blank_audio]", "blank_audio", "(silence)", "silence"].contains(t)
    }
}


/// First caller wins (used to race the Whisper load against a timer).
final class OneShotGate: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if used { return false }
        used = true
        return true
    }
}
