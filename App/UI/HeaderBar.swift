import AudioHost
import PlatformUI
import SamplerCore
import SwiftUI

struct HeaderBar: View {
    @Environment(AppModel.self) private var model
    /// The audio error being shown in an alert; nothing about audio is shown in the header itself.
    @State private var audioError: String?
    @State private var micAlert = false
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    /// Room taken by an iPad window's controls at the header's leading end (0 elsewhere).
    @State private var corner = CornerInset()

    private struct ErrorWatch: Equatable {
        let status: AudioEngine.Status
        let active: Bool
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                // No logo where a window's controls sit over the header's leading end: they take its place.
                if corner.leading == 0 {
                    SpoolLogo()
                        .frame(height: 15)
                    Text("SPOOL")
                        .font(Theme.mono(18, weight: .bold))
                        .tracking(4)
                }
            }
            .fixedSize()
            // Each alert on its own view: two on one view don't both work.
            .onChange(of: model.micDenied, initial: true) { _, denied in
                // Not right after "Don't Allow" on iOS's own prompt: from the next launch on.
                micAlert = denied && !model.micAskedThisLaunch
            }
            .alert("No Microphone Access", isPresented: $micAlert) {
                Button("Open Settings") {
                    if let url = SystemSettings.microphoneAccess { openURL(url) }
                }
                Button("Not Now", role: .cancel) {}
            } message: {
                Text("Spool doesn't have permission to use the microphone. To enable recording with the microphone, allow microphone for Spool in Settings.")
            }
            Spacer()
            CpuMeter()
            ProjectButton()
            TempoPad()
            // The Mac's Settings window (audio devices, buffer size); nothing on iOS.
            SettingsButton {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ui)
                    .frame(width: 28, height: 28)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.block))
                    .contentShape(Rectangle())
                    .accessibilityLabel("Settings")
            }
        }
        // Clear of an iPad window's controls, which sit over the header's leading end when the window is narrower
        // than the content column, so the buttons on the right never slide under them.
        .padding(.leading, corner.leading)
        .background(CornerInsetReader { corner = $0 })
        .task(id: ErrorWatch(status: model.audioStatus, active: scenePhase == .active)) {
            // A failure pops up only once the app is in the foreground and it has lasted a moment: coming back from
            // the background, the engine fails until iOS hands the mic back, and recovers a moment later. A recovery
            // takes it away.
            guard case .failed(let msg) = model.audioStatus else { audioError = nil; return }
            guard scenePhase == .active, audioError == nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            audioError = msg
        }
        .alert("Audio Error", isPresented: Binding(
            get: { audioError != nil },
            set: { if !$0 { audioError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(audioError ?? "")
        }
    }
}

/// The tempo and time signature, with a light per beat that follows the clock while it runs (the metronome icon
/// filled while the click sounds, and flipping on each beat). Sits in the header beside the project button; opens and
/// folds the MIX tray on its CLOCK tab.
struct TempoPad: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let c = model.clock
        let beats = Int(sc_meter_beats(Int32(model.value(SC_G_METER).rounded())))
        let shown = model.nav.clockShown
        Button { model.nav.showClock() } label: {
            HStack(spacing: 6) {
                Image(systemName: c.clicking != 0 ? "metronome.fill" : "metronome")
                    .font(.system(size: 12, weight: .semibold))
                    // Mirrored on every other beat while the clock runs, so the arm swings in time. Counted across
                    // bars, so odd meters keep alternating over the barline.
                    .scaleEffect(x: c.running != 0 && (Int(c.bar) * Int(c.beatsPerBar) + Int(c.beat)) % 2 == 1 ? -1 : 1)
                VStack(spacing: 3) {
                    // Sized for a three-digit tempo (hidden template), so the pad doesn't shrink going below 100.
                    Text("000 · \(model.meterText)")
                        .hidden()
                        .overlay {
                            Text("\(Int(model.value(SC_G_TEMPO).rounded())) · \(model.meterText)")
                                .fixedSize()
                        }
                        .font(Theme.Fonts.button)
                        .lineLimit(1)
                        .fixedSize()
                    BeatLights(count: beats, current: c.running != 0 ? Int(c.beat) : nil,
                               lit: Theme.text, unlit: Theme.line)
                }
            }
            .foregroundStyle(Theme.global)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.block))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Tempo \(Int(model.value(SC_G_TEMPO).rounded())) BPM, \(model.meterText)")
        .accessibilityHint(shown ? "Closes the clock settings" : "Opens the clock settings")
    }
}

/// A light per beat of the bar; the current beat's is lit, the downbeat's is wider.
private struct BeatLights: View {
    let count: Int
    let current: Int?
    var lit: Color = Theme.text
    var unlit: Color = Theme.line

    var body: some View {
        HStack(spacing: count > 8 ? 2 : 3) {
            ForEach(0..<count, id: \.self) { b in
                Capsule()
                    .fill(b == current ? lit : unlit)
                    .frame(width: b == 0 ? 9 : 5, height: 5)
            }
        }
    }
}
