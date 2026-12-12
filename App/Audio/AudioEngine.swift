import AVFoundation
import SamplerCore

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
    private var observers: [NSObjectProtocol] = []

    init(core: CoreEngine) {
        self.core = core
    }

    func start() async {
        micGranted = await AVAudioApplication.requestRecordPermission()
        do {
            try configureSession()
            try rebuildAndStart()
            installObservers()
        } catch {
            setStatus(.failed(error.localizedDescription))
        }
    }

    // MARK: - Session & graph

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        if micGranted {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        } else {
            // Without mic permission an input-enabled session can stall the IO unit; play back only
            // (resampling still works).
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
        if micGranted {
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
        setStatus(.running(inputEnabled: inputEnabled))
    }

    private func restart() {
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            try rebuildAndStart()
        } catch {
            setStatus(.failed(error.localizedDescription))
        }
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
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? self?.configureSession()
                self?.restart()
            }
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
