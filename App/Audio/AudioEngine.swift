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
        case failed(String)
    }

    private(set) var status: Status = .idle
    var onStatusChange: ((Status) -> Void)?

    private let engine = AVAudioEngine()
    private let core: CoreEngine
    private var sourceNode: AVAudioSourceNode?
    private var sinkNode: AVAudioSinkNode?
    private var micGranted = false
    /// True while the app is in the background. Playback keeps running there (background audio
    /// mode), but the microphone is only used while the app is in the foreground.
    private var inBackground = false
    private var useInput: Bool { micGranted && !inBackground }
    private var observers: [NSObjectProtocol] = []

    init(core: CoreEngine) {
        self.core = core
    }

    func start() async {
        micGranted = await AVAudioApplication.requestRecordPermission()
        do {
            try configureSession()
            try rebuildAndStart()
        } catch {
            setStatus(.failed(error.localizedDescription))
        }
        // Installed even if the first start failed, so coming back to the foreground retries.
        installObservers()
    }

    // MARK: - Session & graph

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        if useInput {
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

    private func rebuildAndStart() throws {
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
        if useInput {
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
    private func restart(reconfigure: Bool = false) {
        do {
            if reconfigure {
                engine.stop() // don't change the session category under a running engine
                try configureSession()
            } else {
                try AVAudioSession.sharedInstance().setActive(true)
            }
            try rebuildAndStart()
        } catch {
            setStatus(.failed(error.localizedDescription))
        }
    }

    /// Called when the app comes to the foreground: recover from a failed restart, or from an
    /// interruption whose "ended" notification never arrived (iOS doesn't guarantee one).
    private func resumeIfNeeded() {
        inBackground = false
        let failed = if case .failed = status { true } else { false }
        let inputMissing = micGranted && AVAudioSession.sharedInstance().category != .playAndRecord
        guard failed || inputMissing || !engine.isRunning else { return }
        restart(reconfigure: true)
    }

    /// Called when the app goes to the background: drop the input node and switch the session to
    /// playback only, so the mic is released (playback continues).
    private func enterBackground() {
        inBackground = true
        // Finish any recording/overdub (from either source): a new recording becomes a playing loop, an
        // overdub drops back to playing.
        for t in 0..<CoreEngine.trackCount {
            let status = core.state(track: t).status
            if status == SC_TRACK_RECORDING || status == SC_TRACK_OVERDUBBING {
                core.send(SC_CMD_RECORD, track: t)
            }
        }
        guard sinkNode != nil || AVAudioSession.sharedInstance().category == .playAndRecord else { return }
        restart(reconfigure: true)
    }

    /// On the built-in speaker the mic hears the playback: a mic recording would pick up the other tracks, and an
    /// overdub would write its loop back on top every pass (squealing feedback). Mute the output while recording or
    /// overdubbing from the mic then. Headphones etc. stay audible.
    private func updateSpeakerMute() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        core.setMuteOnMicOverdub(outputs.contains { $0.portType == .builtInSpeaker })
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
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard raw == AVAudioSession.InterruptionType.ended.rawValue else { return }
            Task { @MainActor in self?.restart() }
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
        AVAudioSourceNode(format: format) { _, _, frameCount, bufferList in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            guard buffers.count > 0, let left = buffers[0].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            let right = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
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
