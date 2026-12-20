import AudioHost
import PlatformUI
import SwiftUI

/// The Settings window's Audio pane: the output and input device, the buffer size, and what audio runs on now. A change
/// restarts audio straight away (ending any take), on the chosen devices or, while one isn't connected, the system's.
struct AudioSettingsView: View {
    @Bindable var devices: AudioDeviceSettings
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                Picker("Output", selection: $devices.output) {
                    Text(defaultLabel(devices.defaultOutputName)).tag(DeviceChoice.systemDefault)
                    Divider()
                    deviceRows(devices.outputs, chosen: devices.output)
                }
                Picker("Input", selection: $devices.input) {
                    Text(defaultLabel(devices.defaultInputName)).tag(DeviceChoice.systemDefault)
                    Text("None").tag(DeviceChoice.none)
                    Divider()
                    deviceRows(devices.inputs, chosen: devices.input)
                }
                .disabled(!devices.micGranted)
                if !devices.micGranted {
                    LabeledContent {
                        Button("Open Privacy Settings") {
                            if let url = SystemSettings.microphoneAccess { openURL(url) }
                        }
                    } label: {
                        Text("Spool isn't allowed to use the microphone, so it plays without recording from an input.")
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("“None” leaves the microphone closed. Spool goes back to a chosen device when it's connected again.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Buffer Size", selection: $devices.bufferFrames) {
                    ForEach(AudioDeviceSettings.bufferChoices, id: \.self) { frames in
                        Text("\(frames) samples (\(milliseconds(frames)))").tag(frames)
                    }
                }
            } footer: {
                Text("Smaller is quicker to respond but needs more of the processor; raise it if you hear clicks.")
                    .foregroundStyle(.secondary)
            }

            Section("Running") {
                if let r = devices.running {
                    LabeledContent("Output", value: r.output)
                    LabeledContent("Input", value: r.input ?? "None")
                    LabeledContent("Sample Rate", value: "\((r.sampleRate / 1000).formatted(.number.precision(.fractionLength(0...1)))) kHz")
                    LabeledContent("Buffer", value: "\(r.bufferFrames) samples (\(format(r.bufferMilliseconds)))")
                    if r.input != nil {
                        LabeledContent("Round Trip", value: format(r.roundTripMilliseconds))
                            .help("Mic to speaker. Takes are moved back by this much, so what you play lands in time.")
                    }
                } else {
                    Text("Audio isn't running.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The devices, and the chosen one while it isn't connected (it's used again when it is).
    @ViewBuilder
    private func deviceRows(_ list: [AudioDeviceSettings.Device], chosen: DeviceChoice) -> some View {
        ForEach(list) { d in
            Text(d.name).tag(DeviceChoice.device(uid: d.uid))
        }
        if case .device(let uid) = chosen, !list.contains(where: { $0.uid == uid }) {
            Text("\(devices.savedName(of: chosen) ?? "Device") (not connected)").tag(chosen)
        }
    }

    private func defaultLabel(_ name: String?) -> String {
        name.map { "System Default (\($0))" } ?? "System Default"
    }

    private func milliseconds(_ frames: Int) -> String {
        format(Double(frames) / (devices.running?.sampleRate ?? 48_000) * 1000)
    }

    private func format(_ ms: Double) -> String {
        "\(ms.formatted(.number.precision(.fractionLength(1)))) ms"
    }
}
