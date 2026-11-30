import AVFoundation
import MediaToolbox

/// Gain above 100 % for an audio mix track (AVAudioMix volume stops at 1). A processing tap
/// multiplies the samples and soft-limits peaks so a boost never clips harshly. Works in the
/// player (preview) and in AVAssetReaderAudioMixOutput (export).
enum AudioGain {
    private final class State {
        let gain: Float
        var isFloat = false
        init(gain: Float) { self.gain = gain }
    }

    /// Sample after gain: unchanged up to 0.9, then smoothly compressed to stay below 1.
    static func limit(_ x: Float) -> Float {
        let a = abs(x)
        guard a > 0.9 else { return x }
        let y = 0.9 + 0.1 * tanh((a - 0.9) / 0.1)
        return x < 0 ? -y : y
    }

    static func tap(gain: Float) -> MTAudioProcessingTap? {
        let state = Unmanaged.passRetained(State(gain: gain))
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: state.toOpaque(),
            init: { _, clientInfo, storageOut in storageOut.pointee = clientInfo },
            finalize: { tap in
                Unmanaged<State>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let s = Unmanaged<State>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let f = format.pointee
                s.isFloat = f.mFormatID == kAudioFormatLinearPCM && f.mFormatFlags & kAudioFormatFlagIsFloat != 0 && f.mBitsPerChannel == 32
            },
            unprepare: nil,
            process: { tap, frames, _, bufferList, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut) == noErr else { return }
                let s = Unmanaged<State>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                guard s.isFloat else { return }
                for buf in UnsafeMutableAudioBufferListPointer(bufferList) {
                    guard let d = buf.mData else { continue }
                    let p = d.assumingMemoryBound(to: Float.self)
                    for i in 0..<Int(buf.mDataByteSize) / 4 { p[i] = AudioGain.limit(p[i] * s.gain) }
                }
            })
        var tap: Unmanaged<MTAudioProcessingTap>?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr,
              let tap else {
            state.release()
            return nil
        }
        return tap.takeRetainedValue()
    }
}
