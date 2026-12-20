#if os(macOS)
@testable import AudioHost
import Foundation
import Testing

/// The Settings window's choices: kept across launches, and each one restarts audio once.
@MainActor @Suite struct AudioDeviceSettingsTests {
    let defaults: UserDefaults

    init() throws {
        let name = "AudioDeviceSettingsTests.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
    }

    @Test func startsOnTheDefaults() {
        let s = AudioDeviceSettings(defaults: defaults)
        #expect(s.output == .systemDefault)
        #expect(s.input == .systemDefault)
        #expect(s.bufferFrames == AudioDeviceSettings.defaultBufferFrames)
    }

    @Test func choicesAreKeptWithTheDevicesName() {
        let s = AudioDeviceSettings(defaults: defaults)
        s.refresh(devices: DevicePlanTests.all, defaultOutput: 84, defaultInput: 91)
        s.output = .device(uid: "USB-Interface")
        s.input = .none
        s.bufferFrames = 128

        let again = AudioDeviceSettings(defaults: defaults)
        #expect(again.output == .device(uid: "USB-Interface"))
        #expect(again.input == .none)
        #expect(again.bufferFrames == 128)
        #expect(again.savedName(of: again.output) == "USB Interface")
    }

    @Test func listeningOnIsKeptAndAppliedWithoutARestart() {
        let s = AudioDeviceSettings(defaults: defaults)
        #expect(s.listeningOn == .automatic)
        var restarts = 0, applied = 0
        s.onChange = { restarts += 1 }
        s.onListeningChange = { applied += 1 }
        s.listeningOn = .speakers
        #expect(restarts == 0 && applied == 1)
        #expect(AudioDeviceSettings(defaults: defaults).listeningOn == .speakers)
    }

    @Test func eachChangeRestartsOnce() {
        let s = AudioDeviceSettings(defaults: defaults)
        var restarts = 0
        s.onChange = { restarts += 1 }
        s.bufferFrames = 512
        s.bufferFrames = 512 // unchanged: no restart
        s.input = .none
        #expect(restarts == 2)
    }

    @Test func listsEachSideItsOwnDevices() {
        let s = AudioDeviceSettings(defaults: defaults)
        s.refresh(devices: DevicePlanTests.all, defaultOutput: 84, defaultInput: 91)
        #expect(s.outputs.map(\.name) == ["MacBook Pro Speakers", "External Headphones", "USB Interface"])
        #expect(s.inputs.map(\.name) == ["MacBook Pro Microphone", "USB Interface"])
        #expect(s.defaultOutputName == "MacBook Pro Speakers")
    }
}
#endif
