import AVFoundation
import FlowCleanup

/// Writes the microphone audio of a recording to an .m4a (Test Lab, to re-run recordings through other engines later).
final class AudioFileSink: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    let url: URL

    init?(url: URL, format: AVAudioFormat) {
        self.url = url
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount),
            AVEncoderBitRateKey: 64_000,
        ]
        guard let file = try? AVAudioFile(forWriting: url, settings: settings,
                                          commonFormat: .pcmFormatFloat32, interleaved: false) else { return nil }
        self.file = file
    }

    func write(_ buffer: AVAudioPCMBuffer) {
        lock.lock(); defer { lock.unlock() }
        try? file?.write(from: buffer)
    }

    func close() {
        lock.lock(); file = nil; lock.unlock()
    }
}

/// Everything the microphone tap does with a buffer. While no recording is running (an idle session) it does nothing,
/// so a session costs almost no power. While recording: save the untouched audio (optional), lift quiet speech
/// (software gain), then hand the buffer to the speech engine.
final class TapContext: @unchecked Sendable {
    private let lock = NSLock()
    private var speech: SpeechEngine?
    private var sink: AudioFileSink?
    private var normalizer = GainNormalizer()
    private var normalize = true

    func configure(speech: SpeechEngine?, normalize: Bool, sink: AudioFileSink?) {
        lock.lock()
        self.speech = speech
        self.sink = sink
        self.normalize = normalize
        normalizer.reset()
        lock.unlock()
    }

    var currentGain: Float {
        lock.lock(); defer { lock.unlock() }
        return normalizer.gain
    }

    func handle(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let engine = speech
        let file = sink
        let shouldNormalize = normalize
        lock.unlock()
        guard engine != nil || file != nil else { return }

        file?.write(buffer)
        if shouldNormalize, let channels = buffer.floatChannelData, buffer.frameLength > 0 {
            let count = Int(buffer.frameLength)
            lock.lock()
            normalizer.process(channels[0], count: count)
            lock.unlock()
            if buffer.format.channelCount > 1 {
                for c in 1..<Int(buffer.format.channelCount) { channels[c].update(from: channels[0], count: count) }
            }
        }
        engine?.feed(buffer)
    }
}
