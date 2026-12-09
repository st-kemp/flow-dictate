// Software gain for quiet speech. Apple's recognizer misses whispered or distant speech; lifting the level before it
// helps a lot, and unlike voice processing it can't conflict with the background audio session.
//
// Per buffer: measure RMS; if there is speech-level signal (above the noise gate) move the gain toward
// target/rms (fast down, slow up, so a sudden loud word isn't clipped), ramp the gain across the buffer to avoid
// clicks, and soft-limit peaks. Silence and room noise below the gate don't pump the gain up.

public struct GainNormalizer: Sendable {
    /// RMS level to aim for (0.1 is about -20 dBFS, a comfortable speech level).
    public var targetRMS: Float
    /// Never amplify by more than this factor (20 = +26 dB).
    public var maxGain: Float
    /// Buffers quieter than this RMS (about -50 dBFS) are treated as silence: the gain holds.
    public var noiseGate: Float
    public private(set) var gain: Float = 1

    public init(targetRMS: Float = 0.1, maxGain: Float = 20, noiseGate: Float = 0.003) {
        self.targetRMS = targetRMS
        self.maxGain = maxGain
        self.noiseGate = noiseGate
    }

    public mutating func reset() { gain = 1 }

    /// Processes one mono channel in place.
    public mutating func process(_ samples: UnsafeMutablePointer<Float>, count: Int) {
        guard count > 0 else { return }
        var sum: Float = 0
        for i in 0..<count { sum += samples[i] * samples[i] }
        let rms = (sum / Float(count)).squareRoot()
        let previous = gain
        if rms > noiseGate {
            let desired = min(maxGain, max(1, targetRMS / rms))
            gain += (desired - gain) * (desired < gain ? 0.6 : 0.15)
        }
        let step = (gain - previous) / Float(count)
        var g = previous
        for i in 0..<count {
            g += step
            samples[i] = Self.softLimit(samples[i] * g)
        }
    }

    /// Linear below 0.8, smooth roll-off to 1.0 above.
    static func softLimit(_ x: Float) -> Float {
        let a = abs(x)
        guard a > 0.8 else { return x }
        let over = a - 0.8
        let limited = 0.8 + 0.2 * (over / (0.2 + over))
        return x < 0 ? -limited : limited
    }
}
