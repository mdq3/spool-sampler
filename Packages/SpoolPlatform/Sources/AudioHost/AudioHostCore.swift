import SamplerCore

/// Raw engine pointer captured by real-time render blocks.
public struct RealtimeHandle: @unchecked Sendable {
    public let raw: OpaquePointer

    public init(raw: OpaquePointer) {
        self.raw = raw
    }
}

/// What the audio host needs of the app's wrapper around the DSP core (`CoreEngine`). All main thread; the audio
/// threads only ever see the `realtimeHandle`.
@MainActor
public protocol AudioHostCore: AnyObject {
    var sampleRate: Double { get }
    /// Reallocates buffers, resampling the loops. Only called while audio is stopped.
    func setSampleRate(_ rate: Double)
    /// The handle for real-time render blocks. Once taken, the core must outlive any render callback.
    var realtimeHandle: RealtimeHandle { get }
    func state(track: Int) -> SCTrackState
    @discardableResult func send(_ command: SCCommand, track: Int) -> Bool
    func setMuteOnMicOverdub(_ on: Bool)
    func setIoLatency(frames: Int)
}

extension AudioHostCore {
    /// Finishes any recording/overdub (from either source): a new recording becomes a playing loop, an overdub drops
    /// back to playing. While audio is stopped the command waits for the next render, which ends the take where it was.
    func finishTakes() {
        for t in 0..<Int(SC_NUM_TRACKS) {
            let status = state(track: t).status
            if status == SC_TRACK_RECORDING || status == SC_TRACK_OVERDUBBING {
                send(SC_CMD_RECORD, track: t)
            }
        }
    }
}
