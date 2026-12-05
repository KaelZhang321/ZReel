import AVFoundation
import Foundation
import MediaToolbox

/// Real-time zero-allocation 10-band RBJ peaking Biquad EQ + Night Mode dynamic range compressor + 200% gain DSP.
/// Attaches directly to `AVPlayerItem.audioMix` via `MTAudioProcessingTap`.
public final class AudioDSPProcessor: @unchecked Sendable {
    public static let centerFrequencies: [Double] = [
        32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000
    ]

    private struct BiquadCoeffs {
        var b0: Float = 1
        var b1: Float = 0
        var b2: Float = 0
        var a1: Float = 0
        var a2: Float = 0
    }

    private struct BiquadState {
        var z1: Float = 0
        var z2: Float = 0
    }

    private let lock = NSLock()
    private var sampleRate: Double = 48_000
    private var bandGainsDB: [Double] = Array(repeating: 0, count: 10)
    private var linearGain: Float = 1.0
    private var nightModeEnabled: Bool = false
    private var delaySeconds: Double = 0.0
    private var coeffs: [BiquadCoeffs] = Array(repeating: BiquadCoeffs(), count: 10)
    // Channel -> 10 band filter states (up to 8 channels for 7.1 surround)
    private var states: [[BiquadState]] = Array(repeating: Array(repeating: BiquadState(), count: 10), count: 8)
    // Channel -> Ring buffer delay line (lazily sized up to 5.0s when positive delay > 0 is enabled)
    private var delayBuffers: [[Float]] = Array(repeating: [], count: 8)
    private var delayWritePos: [Int] = Array(repeating: 0, count: 8)

    public init() {
        recomputeCoefficientsLocked()
    }

    public func update(bandsDB: [Double], volumePercent: Double, nightMode: Bool, audioDelaySeconds: Double = 0.0) {
        lock.lock()
        defer { lock.unlock() }
        for i in 0..<min(10, bandsDB.count) {
            bandGainsDB[i] = max(-12.0, min(12.0, bandsDB[i]))
        }
        linearGain = Float(max(0.0, min(2.0, volumePercent / 100.0)))
        nightModeEnabled = nightMode
        delaySeconds = max(0.0, min(5.0, audioDelaySeconds))
        if delaySeconds > 0.005 {
            let cap = Int(sampleRate * 5.0) + 1024
            for ch in 0..<delayBuffers.count where delayBuffers[ch].count < cap {
                delayBuffers[ch] = Array(repeating: 0, count: cap)
                delayWritePos[ch] = 0
            }
        }
        recomputeCoefficientsLocked()
    }

    public func setSampleRate(_ sr: Double) {
        guard sr > 8_000 else { return }
        lock.lock()
        defer { lock.unlock() }
        if abs(sampleRate - sr) > 1.0 {
            sampleRate = sr
            recomputeCoefficientsLocked()
            resetStatesLocked()
        }
    }

    /// Processes a single channel of Float32 PCM samples in-place (usable both from CoreAudio tap and unit tests).
    public func processChannel(_ samples: UnsafeMutablePointer<Float>, count: Int, channelIndex: Int) {
        guard count > 0 else { return }
        lock.lock()
        let activeCoeffs = coeffs
        let gain = linearGain
        let night = nightModeEnabled
        let hasEQ = bandGainsDB.contains { abs($0) > 0.05 }
        let ch = min(max(0, channelIndex), states.count - 1)
        var chStates = states[ch]
        let delaySamples = delaySeconds > 0.005 ? Int(delaySeconds * sampleRate) : 0
        var ringBuf = (delaySamples > 0 && delayBuffers[ch].count > delaySamples) ? delayBuffers[ch] : []
        var writePos = delayWritePos[ch]
        lock.unlock()

        for i in 0..<count {
            var x = samples[i]
            if delaySamples > 0 && !ringBuf.isEmpty {
                let cap = ringBuf.count
                ringBuf[writePos] = x
                let readPos = (writePos - delaySamples + cap) % cap
                x = ringBuf[readPos]
                writePos = (writePos + 1) % cap
            }
            if hasEQ {
                for b in 0..<10 {
                    let c = activeCoeffs[b]
                    let y = c.b0 * x + chStates[b].z1
                    chStates[b].z1 = c.b1 * x - c.a1 * y + chStates[b].z2
                    chStates[b].z2 = c.b2 * x - c.a2 * y
                    x = y
                }
            }
            if night {
                // Soft-knee dynamic range compression boosting quiet dialogue while taming loud peaks
                x = tanhf(x * 1.85) * 0.85
            }
            if gain != 1.0 {
                x = max(-1.0, min(1.0, x * gain))
            }
            samples[i] = x
        }

        lock.lock()
        states[ch] = chStates
        if !ringBuf.isEmpty {
            delayBuffers[ch] = ringBuf
            delayWritePos[ch] = writePos
        }
        lock.unlock()
    }

    /// Creates a `MTAudioProcessingTap` bound to this processor instance.
    public func makeAudioTap() -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(self).toOpaque(),
            init: { _, clientInfo, tapStorageOut in
                tapStorageOut.pointee = clientInfo
            },
            finalize: { tap in
                let storage = MTAudioProcessingTapGetStorage(tap)
                Unmanaged<AudioDSPProcessor>.fromOpaque(storage).release()
            },
            prepare: { tap, _, processingFormat in
                let storage = MTAudioProcessingTapGetStorage(tap)
                let processor = Unmanaged<AudioDSPProcessor>.fromOpaque(storage).takeUnretainedValue()
                processor.setSampleRate(processingFormat.pointee.mSampleRate)
            },
            unprepare: { _ in },
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferListInOut, flagsOut, nil, numberFramesOut)
                guard status == noErr else { return }

                let storage = MTAudioProcessingTapGetStorage(tap)
                let processor = Unmanaged<AudioDSPProcessor>.fromOpaque(storage).takeUnretainedValue()
                let buffers = UnsafeMutableAudioBufferListPointer(bufferListInOut)
                let frames = Int(numberFramesOut.pointee)
                for (chIdx, buf) in buffers.enumerated() {
                    guard let rawPtr = buf.mData else { continue }
                    let floatPtr = rawPtr.assumingMemoryBound(to: Float.self)
                    let sampleCount = min(frames, Int(buf.mDataByteSize) / MemoryLayout<Float>.size)
                    processor.processChannel(floatPtr, count: sampleCount, channelIndex: chIdx)
                }
            }
        )

        var tap: MTAudioProcessingTap?
        let err = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tap
        )
        guard err == noErr else {
            ZReelLogger.player.warning("MTAudioProcessingTapCreate failed: \(err)")
            return nil
        }
        return tap
    }

    private func recomputeCoefficientsLocked() {
        let q = 1.41421356 // ~1 octave peaking bandwidth
        for i in 0..<10 {
            let db = bandGainsDB[i]
            if abs(db) < 0.05 {
                coeffs[i] = BiquadCoeffs()
                continue
            }
            let freq = min(Self.centerFrequencies[i], sampleRate * 0.45)
            let a = pow(10.0, db / 40.0)
            let w0 = 2.0 * Double.pi * freq / sampleRate
            let cosW0 = cos(w0)
            let sinW0 = sin(w0)
            let alpha = sinW0 / (2.0 * q)

            let b0 = 1.0 + alpha * a
            let b1 = -2.0 * cosW0
            let b2 = 1.0 - alpha * a
            let a0 = 1.0 + alpha / a
            let a1 = -2.0 * cosW0
            let a2 = 1.0 - alpha / a

            coeffs[i] = BiquadCoeffs(
                b0: Float(b0 / a0),
                b1: Float(b1 / a0),
                b2: Float(b2 / a0),
                a1: Float(a1 / a0),
                a2: Float(a2 / a0)
            )
        }
    }

    private func resetStatesLocked() {
        states = Array(repeating: Array(repeating: BiquadState(), count: 10), count: 8)
    }
}
