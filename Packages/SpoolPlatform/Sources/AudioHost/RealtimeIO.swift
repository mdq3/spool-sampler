import SamplerCore

/// The real-time side of every driver: what an I/O cycle hands the core. Called on the audio threads only, so nothing
/// here may allocate, lock or touch the main actor.
enum RealtimeIO {
    /// Renders `frames` frames of the core's output. `sampleTime` (the buffer's start, where the platform gives one)
    /// feeds the CPU meter's dropout count: a buffer starting later than the last one ended was skipped.
    static func render(_ handle: RealtimeHandle, sampleTime: Double?, frames: UInt32,
                       left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?) {
        if let sampleTime {
            sc_note_render_time(handle.raw, sampleTime, Int32(frames))
        }
        sc_render(handle.raw, left, right, Int32(frames))
    }

    /// Hands the core `frames` frames of input (mono when `right` is nil).
    static func input(_ handle: RealtimeHandle, frames: UInt32,
                      left: UnsafePointer<Float>, right: UnsafePointer<Float>?) {
        sc_process_input(handle.raw, left, right, Int32(frames))
    }
}
