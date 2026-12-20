#if os(macOS)
import CoreAudio

/// What the driver needs to know of an audio device, read from the HAL (`AudioDevices.info`). Plain values, so the
/// decisions below can be tested with made-up devices.
struct DeviceInfo: Equatable, Sendable {
    var id: AudioObjectID
    var uid: String
    var name: String
    /// `kAudioDeviceTransportType…` (built-in, USB, Bluetooth, aggregate…).
    var transport: UInt32
    /// The output's data source (`'ispk'` built-in speaker, `'hdpn'` headphones), where the device has one.
    var outputDataSource: UInt32?
    var inputChannels: Int
    var outputChannels: Int
    var nominalRate: Double
    /// Frames from a buffer handed to the device to the sound coming out: device latency + safety offset + stream
    /// latency, output side.
    var outputLatency: Int
    /// Frames from the sound arriving to its buffer being handed over, input side (the same three).
    var inputLatency: Int
}

/// A device the user chose for output or input: the system's default (following it as it changes), a device by its
/// UID (kept across launches and reconnections), or, for the input only, none (output only, the mic closed).
public enum DeviceChoice: Hashable, Sendable {
    case systemDefault
    case none
    case device(uid: String)

    /// The chosen device among `devices`, if it is one and is connected.
    func pick(from devices: [DeviceInfo]) -> DeviceInfo? {
        guard case .device(let uid) = self else { return nil }
        return devices.first { $0.uid == uid }
    }

    /// As saved in the user defaults: "" the default, "-" none, else the UID.
    var saved: String {
        switch self {
        case .systemDefault: ""
        case .none: "-"
        case .device(let uid): uid
        }
    }

    init(saved: String?) {
        switch saved {
        case nil, "": self = .systemDefault
        case "-": self = .none
        case let uid?: self = .device(uid: uid)
        }
    }
}

/// What the output plays into, as far as the mic is concerned: speakers it hears (echo cancel and the duck then
/// apply, per the TAPE page's switches) or headphones it doesn't. Automatic: speakers for the built-in speaker only.
public enum ListeningOn: String, CaseIterable, Hashable, Sendable {
    case automatic, speakers, headphones
}

/// Which devices the driver opens and how, decided from the devices there are.
struct DevicePlan: Equatable, Sendable {
    var output: DeviceInfo
    /// Nil: output only (no mic permission, no input device, or one that has no input).
    var input: DeviceInfo?

    /// AVAudioEngine and AUHAL run input and output on one device: two different devices are joined in a private
    /// aggregate device, with the output as its clock (docs/MACOS.md).
    var needsAggregate: Bool { input.map { $0.id != output.id } ?? false }

    /// The devices to use: the chosen ones (`AudioDeviceSettings`), or the system's defaults where the choice is the
    /// default or its device isn't connected; the input only if the mic may be used and isn't turned off.
    static func make(devices: [DeviceInfo], defaultOutput: AudioObjectID, defaultInput: AudioObjectID,
                     micGranted: Bool, output chosenOutput: DeviceChoice = .systemDefault,
                     input chosenInput: DeviceChoice = .systemDefault) -> DevicePlan? {
        let outputs = devices.filter { $0.outputChannels > 0 }, inputs = devices.filter { $0.inputChannels > 0 }
        guard let output = chosenOutput.pick(from: outputs) ?? outputs.first(where: { $0.id == defaultOutput })
        else { return nil }
        let input = micGranted && chosenInput != .none
            ? chosenInput.pick(from: inputs) ?? inputs.first { $0.id == defaultInput } : nil
        return DevicePlan(output: output, input: input)
    }

    /// Whether `other` would open the same devices the same way: the same devices, rates, channels and output data
    /// source. Latencies are left out: what a device reports can shift while it is part of an aggregate, and that is
    /// no reason to start over.
    func sameDevices(as other: DevicePlan) -> Bool {
        Self.same(output, other.output) && input.map { a in other.input.map { Self.same(a, $0) } ?? false } ?? (other.input == nil)
    }

    private static func same(_ a: DeviceInfo, _ b: DeviceInfo) -> Bool {
        a.id == b.id && a.uid == b.uid && a.nominalRate == b.nominalRate && a.inputChannels == b.inputChannels
            && a.outputChannels == b.outputChannels && a.outputDataSource == b.outputDataSource
    }

    /// The built-in speaker is playing: the mic hears the playback, so the core mutes it while recording from the mic
    /// and cancels its echo (`sc_set_mute_on_mic_overdub`). Headphones (a data source of their own, or a device of
    /// their own on Apple silicon) and other outputs don't.
    var outputIsBuiltInSpeaker: Bool {
        output.transport == kAudioDeviceTransportTypeBuiltIn && output.outputDataSource == Self.builtInSpeaker
    }

    static let builtInSpeaker: UInt32 = 0x6973_706B // 'ispk'

    /// Whether the mic hears the output (`sc_set_mute_on_mic_overdub`): the user's say, else the built-in speaker.
    func micHearsOutput(_ listening: ListeningOn) -> Bool {
        switch listening {
        case .automatic: outputIsBuiltInSpeaker
        case .speakers: true
        case .headphones: false
        }
    }

    /// The round trip from a rendered frame to the mic's frame of the same moment (`sc_set_io_latency`): the output's
    /// and the input's latency, plus a buffer (the output is rendered a buffer ahead of the hardware). Takes and
    /// overdubs are shifted back by it, so playing in time with the loops lands in time.
    func ioLatency(bufferFrames: Int) -> Int {
        output.outputLatency + (input?.inputLatency ?? 0) + bufferFrames
    }
}
#endif
