import PlatformUI
import SamplerCore
import SwiftUI

/// Four track pads: tap to select, tap the selected one to play / pause it; long press for mute, solo and the sample menu. Shows status, mode and level.
struct TrackPads: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<CoreEngine.trackCount, id: \.self) { t in
                TrackPad(index: t, track: model.tracks[t], selected: model.selectedTrack == t,
                         muted: model.value(SC_P_MUTE, track: t) > 0.5,
                         soloed: model.value(SC_P_SOLO, track: t) > 0.5,
                         audible: model.isAudible(track: t),
                         tempo: model.trackTempoText(t), sync: model.trackSync(t))
                    .onTapGesture {
                        if model.selectedTrack == t { model.playPauseTrack(t) } else { model.selectedTrack = t }
                    }
                    .accessibilityAction(named: model.value(SC_P_MUTE, track: t) > 0.5 ? "Unmute" : "Mute") {
                        model.toggleMute(track: t)
                    }
                    .accessibilityAction(named: model.value(SC_P_SOLO, track: t) > 0.5 ? "Unsolo" : "Solo") {
                        model.toggleSolo(track: t)
                    }
                    .modifier(SampleMenu(track: t, menu: SampleMenuState(model, track: t)))
            }
        }
    }
}

/// Long press on a pad: mute, solo, and copy, paste, edit (trim, reverse, normalize) or delete its sample. Deleting, or pasting over a sample, asks first.
/// The last edit or paste can be undone from the top of the menu.
///
/// The menu reads only `menu`, a snapshot that changes when an item's state does, never `model`'s
/// live telemetry: a body re-run at 30 Hz rebuilds the open menu, which swallows taps on its items.
private struct SampleMenu: ViewModifier {
    @Environment(AppModel.self) private var model
    let track: Int
    let menu: SampleMenuState
    @State private var confirmDelete = false
    @State private var confirmPaste = false

    func body(content: Content) -> some View {
        let empty = menu.empty
        let number = track + 1
        content
            .contextMenuPreviewShape(RoundedRectangle(cornerRadius: Theme.Radius.block))
            .contextMenu {
                Button(menu.muted ? "Unmute" : "Mute",
                       systemImage: menu.muted ? "speaker.wave.2" : "speaker.slash") { model.toggleMute(track: track) }
                Button(menu.soloed ? "Unsolo" : "Solo",
                       systemImage: "headphones") { model.toggleSolo(track: track) }
                Divider()
                if let sync = menu.sync, sync != .locked, let tempo = menu.tempo {
                    // Off the clock: put the clock on the track, or the track on the clock.
                    Section(sync == .offTempo ? "Track at \(tempo) BPM, clock at \(menu.clockTempo)"
                                               : "Track's bars are \(menu.takeMeter ?? ""), clock's \(menu.clockMeter)") {
                        if let (bpm, meter) = menu.clockFromTrack {
                            Button("Clock to \(Int(bpm)) · \(meter)", systemImage: "metronome") {
                                model.setClockFromTrack(track)
                            }
                        }
                        // With KEEP PITCH on, SPEED doesn't bend the pitch anyway: only Stretch to (if it can).
                        if sync == .offTempo, let speed = menu.fitSpeed, menu.stretchSpeed == nil || !menu.keepPitch {
                            Button("Speed to \(String(format: "%.3g", speed))x", systemImage: "gauge.with.needle") {
                                model.fitTrackToClock(track)
                            }
                        }
                        if sync == .offTempo, let speed = menu.stretchSpeed {
                            // The same, keeping the pitch (KEEP PITCH on).
                            Button("Stretch to \(String(format: "%.3g", speed))x", systemImage: "arrow.left.and.right") {
                                model.stretchTrackToClock(track)
                            }
                        }
                    }
                    Divider()
                }
                if let edit = menu.undoableEdit {
                    Button("Undo \(edit)", systemImage: "arrow.uturn.backward") { model.edits.undo(track) }
                        .disabled(!menu.canEdit)
                    Divider()
                }
                Button("Copy Sample", systemImage: "doc.on.doc") { model.edits.copy(track) }
                    .disabled(empty)
                Button("Paste Sample", systemImage: "doc.on.clipboard") {
                    if empty { model.edits.paste(track) } else { confirmPaste = true }
                }
                .disabled(!menu.canPaste)
                Divider()
                Button("Trim", systemImage: "crop") { model.edits.trim(track) }
                    .disabled(!menu.canTrim)
                Button("Reverse", systemImage: "arrow.left.arrow.right") { model.edits.reverse(track) }
                    .disabled(!menu.canEdit)
                Button("Normalize", systemImage: "waveform.badge.plus") { model.edits.normalize(track) }
                    .disabled(!menu.canEdit)
                Divider()
                Button("Delete Sample", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    .disabled(empty)
            }
            .alert("Delete Track \(number) Sample?", isPresented: $confirmDelete) {
                Button("Delete", role: .destructive) { model.clearTrack(track) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The recorded sample on this track will be erased. This can't be undone.")
            }
            .alert("Replace Track \(number) Sample?", isPresented: $confirmPaste) {
                Button("Replace", role: .destructive) { model.edits.paste(track) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The pasted sample takes the place of the one on this track.")
            }
    }
}

/// What a pad's sample menu shows enabled, read from the model by the pad row.
private struct SampleMenuState: Equatable {
    let muted: Bool
    let soloed: Bool
    let empty: Bool
    let undoableEdit: String?
    let canEdit: Bool
    let canTrim: Bool
    let canPaste: Bool
    let sync: TrackSync?
    let tempo: String?
    let takeMeter: String?
    let clockTempo: String
    let clockMeter: String
    let clockFromTrack: (bpm: Float, meter: String)?
    let fitSpeed: Float?
    let stretchSpeed: Float?
    let keepPitch: Bool

    static func == (a: Self, b: Self) -> Bool {
        a.muted == b.muted && a.soloed == b.soloed && a.empty == b.empty && a.undoableEdit == b.undoableEdit
            && a.canEdit == b.canEdit && a.canTrim == b.canTrim && a.canPaste == b.canPaste && a.sync == b.sync
            && a.tempo == b.tempo && a.takeMeter == b.takeMeter && a.clockTempo == b.clockTempo
            && a.clockMeter == b.clockMeter && a.clockFromTrack?.bpm == b.clockFromTrack?.bpm
            && a.clockFromTrack?.meter == b.clockFromTrack?.meter && a.fitSpeed == b.fitSpeed
            && a.stretchSpeed == b.stretchSpeed && a.keepPitch == b.keepPitch
    }

    @MainActor init(_ model: AppModel, track: Int) {
        muted = model.value(SC_P_MUTE, track: track) > 0.5
        soloed = model.value(SC_P_SOLO, track: track) > 0.5
        empty = model.tracks[track].status.isEmpty
        undoableEdit = model.edits.undoableEdit(track)
        canEdit = model.edits.canEdit(track)
        canTrim = model.edits.canTrim(track)
        canPaste = model.edits.clipboard != nil
        sync = model.trackSync(track)
        tempo = model.trackTempoText(track)
        takeMeter = model.takeMeterText(track)
        clockTempo = AppModel.tempoText(Double(model.value(SC_G_TEMPO)))
        clockMeter = model.meterText
        clockFromTrack = model.clockFromTrack(track).map {
            ($0.bpm, "\(sc_meter_beats(Int32($0.meter)))/\(sc_meter_unit(Int32($0.meter)))")
        }
        fitSpeed = model.speedToFitClock(track)
        stretchSpeed = model.stretchToFitClock(track)
        keepPitch = model.value(SC_P_KEEP_PITCH, track: track) > 0.5
    }
}

private struct TrackPad: View {
    let index: Int
    let track: TrackTelemetry
    let selected: Bool
    let muted: Bool
    let soloed: Bool
    /// False while its own mute or another track's solo silences it: the pad fades like a disabled control
    /// (it can still be selected for editing).
    let audible: Bool
    /// The tempo its tape plays at (nil without a grid) and how that sits against the clock.
    let tempo: String?
    let sync: TrackSync?

    var body: some View {
        let color = !audible ? Theme.dim : selected ? Theme.trackOnSelectedPad(index) : Theme.tracks[index]
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Track \(index + 1)")
                    .font(Theme.Fonts.title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .opacity(audible ? 1 : 0.4)
                Spacer()
                statusDot
            }
            HStack(spacing: 3) {
                Text(state.isEmpty ? "—" : modeLabel)
                    .font(Theme.Fonts.small)
                    .foregroundStyle(Theme.dim)
                    .opacity(audible ? 1 : 0.4)
                Spacer(minLength: 0)
                if let tempo, let sync { tempoBadge(tempo, sync: sync) }
                if soloed { badge("S", fill: Theme.tracks[index], text: Theme.onAccent) }
                if muted { badge("M", fill: Theme.transportLit, text: Theme.onTransportLit) }
            }
            .frame(height: 12)
            Group {
                PadScope(track: track, color: color,
                         baseline: state.isRunning ? nil : selected ? Theme.padSelectedBaseline : Theme.line)
                    .frame(height: 26)
                TrackLevelMeter(track: track, color: color, trackColor: selected ? Theme.padSelectedTrack : Theme.line)
                    .frame(height: 4)
            }
            .opacity(audible ? 1 : 0.3)
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(selected ? Theme.padSelected : Theme.panel, in: RoundedRectangle(cornerRadius: Theme.Radius.block))
        .foregroundStyle(Theme.text)
        .accessibilityElement()
        .accessibilityLabel("Track \(index + 1), \(state.statusLabel)\(tempoLabel)\(soloed ? ", soloed" : "")\(muted ? ", muted" : "")\(audible ? "" : ", silent")")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var state: TrackStatus { track.status }
    private var modeLabel: String { state.mode.title }

    private var tempoLabel: String {
        guard let tempo, let sync else { return "" }
        return switch sync {
        case .locked: ", \(tempo) BPM"
        case .offTempo: ", \(tempo) BPM, off the clock's tempo"
        case .offMeter: ", \(tempo) BPM, off the clock's bars"
        }
    }

    /// The tempo its tape plays at: quiet while it is with the clock, a filled ochre block when it isn't (the pad's
    /// long-press menu then offers to put them back together).
    @ViewBuilder private func tempoBadge(_ tempo: String, sync: TrackSync) -> some View {
        let off = sync != .locked
        Text(tempo)
            .font(Theme.mono(9, weight: off ? .bold : .regular))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(off ? Theme.onSyncWarn : Theme.dim)
            .padding(.horizontal, off ? 3 : 0)
            .frame(height: 12)
            .background(off ? Theme.syncWarn : .clear, in: RoundedRectangle(cornerRadius: Theme.Radius.tag))
            .opacity(audible ? 1 : 0.4)
    }

    /// MUTE / SOLO marker under the status icon, lit like the mixer's M / S buttons.
    private func badge(_ title: String, fill: Color, text: Color) -> some View {
        Text(title)
            .font(Theme.Fonts.tag)
            .foregroundStyle(text)
            .frame(width: 12, height: 12)
            .background(fill, in: RoundedRectangle(cornerRadius: Theme.Radius.tag))
    }

    @ViewBuilder private var statusDot: some View {
        if state.isCountingIn {
            Text("\(state.countIn)") // beats left of the count-in
                .font(Theme.Fonts.tab)
                .foregroundStyle(Theme.record)
                .contentTransition(.numericText(countsDown: true))
        } else {
            statusIcon
        }
    }

    @ViewBuilder private var statusIcon: some View {
        switch state.status {
        case SC_TRACK_RECORDING, SC_TRACK_OVERDUBBING:
            Circle().fill(Theme.record).frame(width: 8, height: 8)
        case SC_TRACK_PLAYING:
            Image(systemName: "play.fill").font(.system(size: 9)).foregroundStyle(Theme.ui)
        case SC_TRACK_STOPPED where state.isPaused:
            Image(systemName: "pause.fill").font(.system(size: 9)).foregroundStyle(Theme.ui)
        case SC_TRACK_STOPPED:
            Image(systemName: "stop.fill").font(.system(size: 8)).foregroundStyle(Theme.ui)
        default:
            EmptyView() // nothing recorded: no status to show
        }
    }
}

/// A pad's oscilloscope, read here so that only the trace redraws as it moves.
private struct PadScope: View {
    let track: TrackTelemetry
    let color: Color
    let baseline: Color?

    var body: some View {
        ScopeView(scope: track.scope, color: color, baseline: baseline)
    }
}

/// Oscilloscope of what a track is sounding right now. Triggered on a rising zero crossing so a
/// steady pitch stands still instead of rolling, and auto-scaled so quiet tracks still read.
private struct ScopeView: View {
    let scope: [Float]
    let color: Color
    /// Centre line drawn when the track isn't playing; nil hides it so the trace stands alone.
    let baseline: Color?

    /// Samples across the view (~21 ms at 48 kHz): one cycle of a low bass note.
    static let window = 1024
    static let stride = 2

    var body: some View {
        Canvas { ctx, size in
            let mid = size.height / 2
            if let lineColor = self.baseline {
                var baseline = Path()
                baseline.move(to: CGPoint(x: 0, y: mid))
                baseline.addLine(to: CGPoint(x: size.width, y: mid))
                ctx.stroke(baseline, with: .color(lineColor), lineWidth: 0.5)
            }

            let w = Self.window
            guard scope.count >= w else { return }
            let start = Self.trigger(scope, window: w)
            var peak: Float = 0
            for i in start..<start + w { peak = max(peak, abs(scope[i])) }
            guard peak > 0.0005 else { return }
            let gain = CGFloat(0.9 / max(peak, 0.2)) * mid

            var trace = Path()
            for i in Swift.stride(from: 0, to: w, by: Self.stride) {
                let p = CGPoint(x: CGFloat(i) / CGFloat(w - 1) * size.width,
                                y: mid - CGFloat(scope[start + i]) * gain)
                if i == 0 { trace.move(to: p) } else { trace.addLine(to: p) }
            }
            ctx.stroke(trace, with: .color(color), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
        }
        .clipped()
        .accessibilityHidden(true)
    }

    /// Start of the newest `window` samples that begin on a rising zero crossing, with a little
    /// hysteresis so noise riding on the signal doesn't make it jump. Free-runs if none.
    static func trigger(_ s: [Float], window: Int) -> Int {
        let latest = s.count - window
        var peak: Float = 0
        for v in s { peak = max(peak, abs(v)) }
        let hyst = peak * 0.05
        var armed = false
        // Scan oldest to newest, keeping the last crossing that leaves a full window after it.
        var found = latest
        for i in 1...latest {
            if s[i - 1] < -hyst { armed = true }
            if armed && s[i - 1] <= 0 && s[i] > 0 {
                found = i
                armed = false
            }
        }
        return found
    }
}
