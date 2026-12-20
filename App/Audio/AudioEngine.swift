import AVFoundation
import SamplerCore
import UIKit

/// Owns the audio session and the AVAudioEngine graph:
///   inputNode → AVAudioSinkNode (pushes into core) … AVAudioSourceNode (core renders) → mainMixer → output
@MainActor
final class AudioEngine {
    enum Status: Equatable {
        case idle
        case running(inputEnabled: Bool)
        /// A call, Siri or another app's audio has the session: nothing renders until it ends.
        case interrupted
        case failed(String)

        /// Whether the transport can act now. While interrupted or failed nothing renders, so a tap would only queue a
        /// command to fire, out of the blue, once audio comes back. (Before the first start, and offline under tests,
        /// commands are taken: they run at the first render.)
        var takesCommands: Bool {
            switch self {
            case .idle, .running: true
            case .interrupted, .failed: false
            }
        }
    }

    private(set) var status: Status = .idle
    var onStatusChange: ((Status) -> Void)?

    private let engine = AVAudioEngine()
    private let core: CoreEngine
    private var sourceNode: AVAudioSourceNode?
    private var sinkNode: AVAudioSinkNode?
    private var micGranted = false
    /// The user turned the microphone off for the app (not just "not asked yet").
    var micDenied: Bool { AVAudioApplication.shared.recordPermission == .denied }
    /// iOS showed its own microphone prompt this launch (only ever once per install).
    private(set) var micAskedThisLaunch = false
    /// True while the app is in the background. Playback keeps running there (background audio
    /// mode), but the microphone is only used while the app is in the foreground.
    private var inBackground = false
    private var useInput: Bool { micGranted && !inBackground }
    private var observers: [NSObjectProtocol] = []
    /// Session work runs one job at a time, in order: activating the session can block for a while (another app's
    /// audio, a Bluetooth route), so it runs off the main thread, and a restart must not overlap another.
    private var sessionJob: Task<Void, Never>?
    /// A restart queued behind the job in progress, by whether it reconfigures; later requests merge into it.
    private var queuedRestart: Bool?
    /// Where the session calls run, off the main thread.
    nonisolated private static let sessionQueue = DispatchQueue(label: "Spool.audioSession", qos: .userInitiated)

    init(core: CoreEngine) {
        self.core = core
    }

    func start() async {
        micAskedThisLaunch = AVAudioApplication.shared.recordPermission == .undetermined
        micGranted = await AVAudioApplication.requestRecordPermission()
        restart(reconfigure: true)
        await sessionJob?.value
        // Installed even if the first start failed, so coming back to the foreground retries.
        installObservers()
    }

    // MARK: - Session & graph

    /// Runs `work` on `sessionQueue` and waits for it there, so the main thread stays free.
    nonisolated private static func onSessionQueue(_ work: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            sessionQueue.async { done.resume(with: Result { try work() }) }
        }
    }

    /// Sets the category and activates the session. Blocking: call on `sessionQueue`.
    nonisolated private static func configureSession(input: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        if input {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        } else {
            // Without mic permission an input-enabled session can stall the IO unit; play back only
            // (resampling still works). Also used in the background, so iOS releases the mic.
            try session.setCategory(.playback, mode: .default)
        }
        try session.setPreferredSampleRate(48_000)
        try session.setPreferredIOBufferDuration(0.005)
        try session.setActive(true)
    }

    /// Rebuilds the graph and starts it, with the mic node if `input` (the session must be set up for it).
    private func rebuildAndStart(input: Bool) throws {
        engine.stop()
        if let sourceNode { engine.detach(sourceNode) }
        if let sinkNode { engine.detach(sinkNode) }
        sourceNode = nil
        sinkNode = nil

        let outputRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let rate = outputRate > 0 ? outputRate : AVAudioSession.sharedInstance().sampleRate
        if abs(core.sampleRate - rate) > 0.5 {
            core.setSampleRate(rate) // audio is stopped here
        }

        let handle = core.realtimeHandle
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else {
            throw NSError(domain: "Spool", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unsupported audio format"])
        }
        let source = Self.makeSourceNode(handle: handle, format: format)
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        sourceNode = source

        var inputEnabled = false
        if input {
            let input = engine.inputNode
            let inputFormat = input.inputFormat(forBus: 0)
            if inputFormat.channelCount > 0, inputFormat.sampleRate > 0 {
                let sink = Self.makeSinkNode(handle: handle)
                engine.attach(sink)
                engine.connect(input, to: sink, format: inputFormat)
                sinkNode = sink
                inputEnabled = true
            }
        }

        engine.prepare()
        try engine.start()
        updateSpeakerMute()
        setStatus(.running(inputEnabled: inputEnabled))
    }

    /// Re-activates the session and rebuilds the graph. Can fail while the app is in the background
    /// (e.g. an interruption ends but iOS won't let a backgrounded app start recording); in that case
    /// the status shows the error and `resumeIfNeeded()` tries again when the app becomes active.
    /// Queued behind any session job in progress; restarts asked for meanwhile merge into one.
    private func restart(reconfigure: Bool = false) {
        if let queued = queuedRestart {
            queuedRestart = queued || reconfigure
            return
        }
        queuedRestart = reconfigure
        enqueue { [self] in
            let reconfigure = queuedRestart ?? reconfigure
            queuedRestart = nil
            await performRestart(reconfigure: reconfigure)
        }
    }

    /// Runs `job` once the session jobs before it are done.
    private func enqueue(_ job: @escaping @MainActor @Sendable () async -> Void) {
        let previous = sessionJob
        sessionJob = Task {
            await previous?.value
            await job()
        }
    }

    private func performRestart(reconfigure: Bool) async {
        do {
            if reconfigure {
                engine.stop() // don't change the session category under a running engine
                let input = useInput
                try await Self.onSessionQueue { try Self.configureSession(input: input) }
                // The mic as the session was set up for it, even if the app went to the background meanwhile
                // (that queued another restart, which drops it).
                try rebuildAndStart(input: input)
            } else {
                try await Self.onSessionQueue { try AVAudioSession.sharedInstance().setActive(true) }
                try rebuildAndStart(input: useInput)
            }
        } catch {
            setStatus(.failed(error.localizedDescription))
        }
    }

    /// Called when the app comes to the foreground: recover from a failed restart, or from an
    /// interruption whose "ended" notification never arrived (iOS doesn't guarantee one).
    private func resumeIfNeeded() {
        inBackground = false
        // Checked once the session jobs before it are done (both foreground notifications call this, right after
        // the restart going to the background queued): restart at most once.
        enqueue { [self] in
            // The user may have turned the mic on in Settings meanwhile.
            micGranted = AVAudioApplication.shared.recordPermission == .granted
            let failed = if case .failed = status { true } else { false }
            let inputMissing = micGranted && AVAudioSession.sharedInstance().category != .playAndRecord
            guard failed || inputMissing || !engine.isRunning else { return }
            await performRestart(reconfigure: true)
        }
    }

    /// Called when the app goes to the background: drop the input node and switch the session to
    /// playback only, so the mic is released (playback continues).
    private func enterBackground() {
        inBackground = true
        finishTakes()
        guard sinkNode != nil || AVAudioSession.sharedInstance().category == .playAndRecord else { return }
        restart(reconfigure: true)
    }

    /// Finishes any recording/overdub (from either source): a new recording becomes a playing loop, an overdub drops
    /// back to playing. While audio is stopped the command waits for the next render, which ends the take where it was.
    private func finishTakes() {
        for t in 0..<CoreEngine.trackCount {
            let status = core.state(track: t).status
            if status == SC_TRACK_RECORDING || status == SC_TRACK_OVERDUBBING {
                core.send(SC_CMD_RECORD, track: t)
            }
        }
    }

    /// An interruption (a call, Siri, another app's audio) stopped the engine: end the takes there rather than carry
    /// on across the gap. When it ends, restart if iOS says to or the app is in front (in the background, without
    /// that, coming back to the app does).
    private func interruption(began: Bool, shouldResume: Bool) {
        if began {
            finishTakes()
            setStatus(.interrupted)
        } else if shouldResume || UIApplication.shared.applicationState == .active {
            restart()
        }
    }

    /// On the built-in speaker the mic hears the playback: a mic recording would pick up the other tracks, and an
    /// overdub would write its loop back on top every pass (squealing feedback). Mute the output while recording or
    /// overdubbing from the mic then. Headphones etc. stay audible.
    private func updateSpeakerMute() {
        let session = AVAudioSession.sharedInstance()
        core.setMuteOnMicOverdub(session.currentRoute.outputs.contains { $0.portType == .builtInSpeaker })
        // The round trip from a rendered frame to the mic's frame of the same moment: what the route reports for
        // output and input, plus a buffer (the output is rendered a buffer ahead of the hardware). Takes and overdubs
        // are shifted back by it, so playing in time with the loops lands in time. It changes with the route.
        let seconds = session.outputLatency + session.inputLatency + session.ioBufferDuration
        core.setIoLatency(frames: Int(seconds * session.sampleRate))
    }

    private func setStatus(_ s: Status) {
        status = s
        onStatusChange?(s)
    }

    private func installObservers() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restart() }
        })
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let options = AVAudioSession.InterruptionOptions(
                rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            MainActor.assumeIsolated {
                self?.interruption(began: type == .began, shouldResume: options.contains(.shouldResume))
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.updateSpeakerMute() }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restart(reconfigure: true) }
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.enterBackground() }
        })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.resumeIfNeeded() }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.resumeIfNeeded() }
        })
    }

    // MARK: - Real-time nodes
    // Built in nonisolated functions so the closures are never main-actor isolated.

    nonisolated private static func makeSourceNode(handle: RealtimeHandle, format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, timestamp, frameCount, bufferList in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            guard buffers.count > 0, let left = buffers[0].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            let right = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
            // For the dropout count of the CPU meter: a buffer starting later than the last one ended was skipped.
            if timestamp.pointee.mFlags.contains(.sampleTimeValid) {
                sc_note_render_time(handle.raw, timestamp.pointee.mSampleTime, Int32(frameCount))
            }
            sc_render(handle.raw, left, right, Int32(frameCount))
            return noErr
        }
    }

    nonisolated private static func makeSinkNode(handle: RealtimeHandle) -> AVAudioSinkNode {
        AVAudioSinkNode { _, frameCount, bufferList in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferList))
            guard buffers.count > 0, let left = buffers[0].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            let right = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
            sc_process_input(handle.raw, left, right, Int32(frameCount))
            return noErr
        }
    }
}
