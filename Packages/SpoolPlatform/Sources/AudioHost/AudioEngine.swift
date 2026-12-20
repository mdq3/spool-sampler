import AVFoundation

/// Runs the DSP core on the device's audio hardware. The same API on every platform; the work is done by the
/// platform's `Driver` (iOS: `SessionDriver`, the audio session and an AVAudioEngine graph).
@MainActor
public final class AudioEngine {
    public enum Status: Equatable, Sendable {
        case idle
        case running(inputEnabled: Bool)
        /// A call, Siri or another app's audio has the session: nothing renders until it ends.
        case interrupted
        case failed(String)

        /// Whether the transport can act now. While interrupted or failed nothing renders, so a tap would only queue a
        /// command to fire, out of the blue, once audio comes back. (Before the first start, and offline under tests,
        /// commands are taken: they run at the first render.)
        public var takesCommands: Bool {
            switch self {
            case .idle, .running: true
            case .interrupted, .failed: false
            }
        }
    }

    public private(set) var status: Status = .idle
    public var onStatusChange: ((Status) -> Void)?

    /// The user turned the microphone off for the app (not just "not asked yet").
    public var micDenied: Bool { AVAudioApplication.shared.recordPermission == .denied }
    /// The system showed its own microphone prompt this launch (only ever once per install).
    public private(set) var micAskedThisLaunch = false

    private(set) var driver: Driver!

    public init(core: some AudioHostCore) {
        driver = Driver(core: core) { [weak self] status in
            self?.status = status
            self?.onStatusChange?(status)
        }
    }

    /// Asks for the microphone (the first time), then starts audio.
    public func start() async {
        micAskedThisLaunch = AVAudioApplication.shared.recordPermission == .undetermined
        let micGranted = await AVAudioApplication.requestRecordPermission()
        await driver.start(micGranted: micGranted)
    }
}

/// What each platform's driver does for `AudioEngine`.
@MainActor
protocol AudioDriver: AnyObject {
    /// `report` passes every status change on to the engine.
    init(core: any AudioHostCore, report: @escaping (AudioEngine.Status) -> Void)
    /// Starts audio, with the mic if it was granted, and keeps it running (restarts on route or device changes).
    func start(micGranted: Bool) async
}
