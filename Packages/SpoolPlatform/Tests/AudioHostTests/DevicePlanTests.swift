#if os(macOS)
@testable import AudioHost
import CoreAudio
import Testing

/// Which devices the macOS driver opens, from made-up devices shaped like the ones measured on a MacBook Pro
/// (docs/MACOS.md).
@Suite struct DevicePlanTests {
    static let speakers = DeviceInfo(
        id: 84, uid: "BuiltInSpeakerDevice", name: "MacBook Pro Speakers", transport: kAudioDeviceTransportTypeBuiltIn,
        outputDataSource: DevicePlan.builtInSpeaker, inputChannels: 0, outputChannels: 2, nominalRate: 48_000,
        outputLatency: 70 + 74 + 690, inputLatency: 0)
    static let mic = DeviceInfo(
        id: 91, uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", transport: kAudioDeviceTransportTypeBuiltIn,
        outputDataSource: nil, inputChannels: 1, outputChannels: 0, nominalRate: 48_000,
        outputLatency: 0, inputLatency: 50 + 1439)
    static let headphones = DeviceInfo(
        id: 70, uid: "BuiltInHeadphoneOutputDevice", name: "External Headphones", transport: kAudioDeviceTransportTypeBuiltIn,
        outputDataSource: 0x6864_706E /* 'hdpn' */, inputChannels: 0, outputChannels: 2, nominalRate: 48_000,
        outputLatency: 100, inputLatency: 0)
    static let interface = DeviceInfo(
        id: 120, uid: "USB-Interface", name: "USB Interface", transport: kAudioDeviceTransportTypeUSB,
        outputDataSource: nil, inputChannels: 2, outputChannels: 2, nominalRate: 48_000,
        outputLatency: 40, inputLatency: 30)
    static let all = [speakers, mic, headphones, interface]

    @Test func builtInMicAndSpeakersAreJoinedInAnAggregate() throws {
        let plan = try #require(DevicePlan.make(devices: Self.all, defaultOutput: 84, defaultInput: 91, micGranted: true))
        #expect(plan.output == Self.speakers)
        #expect(plan.input == Self.mic)
        #expect(plan.needsAggregate)
        #expect(plan.outputIsBuiltInSpeaker)
    }

    @Test func oneDeviceForBothNeedsNoAggregate() throws {
        let plan = try #require(DevicePlan.make(devices: Self.all, defaultOutput: 120, defaultInput: 120, micGranted: true))
        #expect(plan.input == Self.interface)
        #expect(!plan.needsAggregate)
        #expect(!plan.outputIsBuiltInSpeaker)
    }

    @Test func withoutTheMicItRunsOutputOnly() throws {
        let plan = try #require(DevicePlan.make(devices: Self.all, defaultOutput: 84, defaultInput: 91, micGranted: false))
        #expect(plan.input == nil)
        #expect(!plan.needsAggregate)
    }

    @Test func anInputWithNoChannelsIsLeftOut() throws {
        // A default input that has no input (gone, or reporting none): output only rather than failing.
        let plan = try #require(DevicePlan.make(devices: Self.all, defaultOutput: 84, defaultInput: 84, micGranted: true))
        #expect(plan.input == nil)
    }

    @Test func noOutputDeviceGivesNoPlan() {
        #expect(DevicePlan.make(devices: Self.all, defaultOutput: 91, defaultInput: 91, micGranted: true) == nil)
        #expect(DevicePlan.make(devices: Self.all, defaultOutput: 0, defaultInput: 91, micGranted: true) == nil)
    }

    @Test func headphonesAreNotTheSpeaker() throws {
        let plan = try #require(DevicePlan.make(devices: Self.all, defaultOutput: 70, defaultInput: 91, micGranted: true))
        #expect(!plan.outputIsBuiltInSpeaker)
    }

    /// Change notifications restart the driver only when the plan really changed (else it loops, restarting on its own
    /// aggregate's notifications).
    @Test func onlyARealChangeCountsAsOtherDevices() throws {
        let plan = try #require(DevicePlan.make(devices: Self.all, defaultOutput: 84, defaultInput: 91, micGranted: true))
        var shifted = Self.all
        shifted[0].outputLatency += 100 // reported differently while in an aggregate: the same devices
        let same = try #require(DevicePlan.make(devices: shifted, defaultOutput: 84, defaultInput: 91, micGranted: true))
        #expect(same.sameDevices(as: plan))

        var rate = Self.all
        rate[1].nominalRate = 44_100
        let newRate = try #require(DevicePlan.make(devices: rate, defaultOutput: 84, defaultInput: 91, micGranted: true))
        #expect(!newRate.sameDevices(as: plan))

        let headphones = try #require(DevicePlan.make(devices: Self.all, defaultOutput: 70, defaultInput: 91, micGranted: true))
        #expect(!headphones.sameDevices(as: plan))

        let noMic = try #require(DevicePlan.make(devices: Self.all, defaultOutput: 84, defaultInput: 91, micGranted: false))
        #expect(!noMic.sameDevices(as: plan))
        #expect(!plan.sameDevices(as: noMic))
    }

    @Test func aChosenDeviceIsUsedOverTheDefault() throws {
        let plan = try #require(DevicePlan.make(devices: Self.all, defaultOutput: 84, defaultInput: 91, micGranted: true,
                                                output: .device(uid: "BuiltInHeadphoneOutputDevice"),
                                                input: .device(uid: "USB-Interface")))
        #expect(plan.output == Self.headphones)
        #expect(plan.input == Self.interface)
        #expect(plan.needsAggregate)
    }

    @Test func aChosenDeviceThatIsGoneFallsBackToTheDefault() throws {
        let plan = try #require(DevicePlan.make(devices: Self.all, defaultOutput: 84, defaultInput: 91, micGranted: true,
                                                output: .device(uid: "Unplugged"), input: .device(uid: "Unplugged")))
        #expect(plan.output == Self.speakers)
        #expect(plan.input == Self.mic)
    }

    @Test func aDeviceIsOnlyChosenForASideItHas() throws {
        // The mic has no output: chosen as the output it falls back to the default.
        let plan = try #require(DevicePlan.make(devices: Self.all, defaultOutput: 84, defaultInput: 91, micGranted: true,
                                                output: .device(uid: "BuiltInMicrophoneDevice")))
        #expect(plan.output == Self.speakers)
    }

    @Test func noInputRunsOutputOnly() throws {
        let plan = try #require(DevicePlan.make(devices: Self.all, defaultOutput: 84, defaultInput: 91, micGranted: true,
                                                input: .none))
        #expect(plan.input == nil)
        #expect(!plan.needsAggregate)
    }

    @Test func theMicHearsSpeakersAsChosenOrDetected() throws {
        let speakers = try #require(DevicePlan.make(devices: Self.all, defaultOutput: 84, defaultInput: 91, micGranted: true))
        let interface = try #require(DevicePlan.make(devices: Self.all, defaultOutput: 120, defaultInput: 120, micGranted: true))
        #expect(speakers.micHearsOutput(.automatic))
        #expect(!interface.micHearsOutput(.automatic)) // can't tell: assumed headphones
        #expect(interface.micHearsOutput(.speakers)) // monitors on the interface
        #expect(!speakers.micHearsOutput(.headphones))
    }

    @Test func choicesSurviveSaving() {
        for c in [DeviceChoice.systemDefault, .none, .device(uid: "USB-Interface")] {
            #expect(DeviceChoice(saved: c.saved) == c)
        }
        #expect(DeviceChoice(saved: nil) == .systemDefault)
    }

    @Test func roundTripIsBothLatenciesPlusABuffer() throws {
        let plan = try #require(DevicePlan.make(devices: Self.all, defaultOutput: 84, defaultInput: 91, micGranted: true))
        #expect(plan.ioLatency(bufferFrames: 256) == (70 + 74 + 690) + (50 + 1439) + 256)
        let outputOnly = try #require(DevicePlan.make(devices: Self.all, defaultOutput: 84, defaultInput: 91, micGranted: false))
        #expect(outputOnly.ioLatency(bufferFrames: 256) == 70 + 74 + 690 + 256)
    }
}
#endif
