#if os(macOS)
import Foundation
import Observation

extension AudioEngine {
    /// The devices and buffer size audio runs on (the Settings window's). macOS only: on iOS the system picks the route.
    public var devices: AudioDeviceSettings { driver.settings }
}

/// The audio devices there are, the user's choice of them and of the buffer size (kept in the user defaults), and what
/// audio is running on now. Setting a choice restarts audio on it (the driver's `onChange`), ending any take.
@MainActor @Observable
public final class AudioDeviceSettings {
    public struct Device: Identifiable, Hashable, Sendable {
        public let uid: String
        public let name: String
        public var id: String { uid }
    }

    /// What audio is running on, as opened (an input left out, a buffer size the device rounded).
    public struct Running: Equatable, Sendable {
        public let output: String
        /// Nil: output only.
        public let input: String?
        public let sampleRate: Double
        public let bufferFrames: Int
        /// The round trip, mic to speaker, that takes are shifted back by (`sc_set_io_latency`).
        public let roundTripFrames: Int
        /// The output is the built-in speaker: what Listening On's Automatic takes as speakers.
        public let builtInSpeaker: Bool

        public var bufferMilliseconds: Double { Double(bufferFrames) / sampleRate * 1000 }
        public var roundTripMilliseconds: Double { Double(roundTripFrames) / sampleRate * 1000 }
    }

    public static let bufferChoices = [64, 128, 256, 512, 1024]
    /// About 5 ms at 48 kHz, as on iOS.
    public static let defaultBufferFrames = 256

    public private(set) var outputs: [Device] = []
    public private(set) var inputs: [Device] = []
    /// The system's defaults now, by name (for "System Default (…)").
    public private(set) var defaultOutputName: String?
    public private(set) var defaultInputName: String?
    public private(set) var running: Running?
    /// The mic may be used: with it off, audio runs output only whatever the input choice.
    public internal(set) var micGranted = false

    public var output: DeviceChoice {
        didSet { guard output != oldValue else { return }; save(output, Keys.output, outputs); onChange?() }
    }
    public var input: DeviceChoice {
        didSet { guard input != oldValue else { return }; save(input, Keys.input, inputs); onChange?() }
    }
    /// Whether the mic hears the output (speakers: echo cancel and the duck apply). Applied at once, no restart.
    public var listeningOn: ListeningOn {
        didSet {
            guard listeningOn != oldValue else { return }
            defaults.set(listeningOn.rawValue, forKey: Keys.listening)
            onListeningChange?()
        }
    }
    public var bufferFrames: Int {
        didSet {
            guard bufferFrames != oldValue else { return }
            defaults.set(bufferFrames, forKey: Keys.buffer)
            onChange?()
        }
    }

    /// The name a chosen device had when it was chosen: shown for it while it isn't connected.
    public func savedName(of choice: DeviceChoice) -> String? {
        guard case .device(let uid) = choice else { return nil }
        return defaults.dictionary(forKey: Keys.names)?[uid] as? String
    }

    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onListeningChange: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        output = DeviceChoice(saved: defaults.string(forKey: Keys.output))
        input = DeviceChoice(saved: defaults.string(forKey: Keys.input))
        listeningOn = defaults.string(forKey: Keys.listening).flatMap(ListeningOn.init) ?? .automatic
        let frames = defaults.integer(forKey: Keys.buffer)
        bufferFrames = Self.bufferChoices.contains(frames) ? frames : Self.defaultBufferFrames
    }

    /// The device lists, from what the HAL has now (the driver's own aggregates left out by the caller).
    func refresh(devices: [DeviceInfo], defaultOutput: UInt32, defaultInput: UInt32) {
        let outs = devices.filter { $0.outputChannels > 0 }.map { Device(uid: $0.uid, name: $0.name) }
        let ins = devices.filter { $0.inputChannels > 0 }.map { Device(uid: $0.uid, name: $0.name) }
        if outs != outputs { outputs = outs }
        if ins != inputs { inputs = ins }
        let outName = devices.first { $0.id == defaultOutput }?.name, inName = devices.first { $0.id == defaultInput }?.name
        if outName != defaultOutputName { defaultOutputName = outName }
        if inName != defaultInputName { defaultInputName = inName }
    }

    func setRunning(_ r: Running?) {
        if r != running { running = r }
    }

    private func save(_ choice: DeviceChoice, _ key: String, _ devices: [Device]) {
        defaults.set(choice.saved, forKey: key)
        if case .device(let uid) = choice, let name = devices.first(where: { $0.uid == uid })?.name {
            var names = defaults.dictionary(forKey: Keys.names) ?? [:]
            names[uid] = name
            defaults.set(names, forKey: Keys.names)
        }
    }

    private enum Keys {
        static let output = "audio.output"
        static let input = "audio.input"
        static let buffer = "audio.bufferFrames"
        static let names = "audio.deviceNames"
        static let listening = "audio.listeningOn"
    }
}
#endif
