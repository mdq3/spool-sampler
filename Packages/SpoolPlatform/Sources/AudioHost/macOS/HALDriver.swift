#if os(macOS)
import AppKit
import AudioToolbox
import AVFoundation
import CoreAudio
import os

typealias Driver = HALDriver

/// Main-thread only (never from the I/O callbacks): `log stream --predicate 'subsystem == "com.mdq3.spool"'`.
private let log = Logger(subsystem: "com.mdq3.spool", category: "audio")

/// The macOS driver: one AUHAL I/O unit, full duplex, on the system's default output and input. When those are two
/// devices they are joined in a private aggregate device (the output as the clock, the input drift compensated),
/// since an I/O unit runs on one device. AVAudioEngine isn't used: it won't run on an aggregate with an input
/// (docs/MACOS.md, spike results). Each I/O cycle calls the input callback (`sc_process_input`) and then the output
/// callback (`sc_render`), with the same frame count.
@MainActor
final class HALDriver: AudioDriver {
    /// The devices and buffer size to use, and what is running (`AudioEngine.devices`).
    let settings = AudioDeviceSettings()

    private var status: AudioEngine.Status = .idle
    private let report: (AudioEngine.Status) -> Void
    private let core: any AudioHostCore
    private var micGranted = false

    /// What the audio threads read. Made once and never freed: a callback may still be running while the app quits.
    private let io = IOContext()
    private var unit: AudioUnit?
    private var aggregate: AudioObjectID?
    private var deviceListeners: [AudioDevices.Listener] = []
    private var systemListeners: [AudioDevices.Listener] = []
    private var observers: [NSObjectProtocol] = []
    /// Held while audio runs, so App Nap never slows the I/O or the telemetry poll.
    private var activity: NSObjectProtocol?

    /// Restarts run one at a time (making an aggregate takes a moment); requests meanwhile merge into one.
    private var job: Task<Void, Never>?
    private var restartQueued = false
    /// The plan the last restart started from (before any input was left out): a change notification restarts only
    /// when the devices no longer match it. Notifications come for many reasons, our own aggregate settling in among
    /// them; restarting on each would loop.
    private var planned: DevicePlan?
    /// The plan audio is running on (an input left out, if it was): what Listening On's Automatic looks at.
    private var running: DevicePlan?

    init(core: any AudioHostCore, report: @escaping (AudioEngine.Status) -> Void) {
        self.core = core
        self.report = report
        settings.onChange = { [weak self] in self?.settingsChanged() }
        settings.onListeningChange = { [weak self] in self?.applyListening() }
    }

    func start(micGranted: Bool) async {
        self.micGranted = micGranted
        settings.micGranted = micGranted
        restart("start, mic \(micGranted ? "granted" : "not granted")")
        await job?.value
        installListeners()
    }

    // MARK: - Restarting

    private func restart(_ reason: String) {
        log.info("restart: \(reason, privacy: .public)\(self.restartQueued ? " (merged)" : "", privacy: .public)")
        guard !restartQueued else { return }
        restartQueued = true
        let previous = job
        job = Task {
            await previous?.value
            restartQueued = false
            await performRestart()
        }
    }

    private func performRestart() async {
        stopIO()
        planned = currentPlan()
        guard var plan = planned else {
            setStatus(.failed("There is no audio output device."))
            return
        }
        var device = plan.output.id
        if plan.needsAggregate, let input = plan.input {
            // An aggregate runs its devices at one rate: bring the input to the output's, or leave the input out.
            if input.nominalRate != plan.output.nominalRate,
               !AudioDevices.setNominalRate(input.id, plan.output.nominalRate) {
                plan.input = nil
            } else if let made = await makeAggregate(output: plan.output, input: input) {
                aggregate = made
                device = made
            } else {
                plan.input = nil
            }
        }
        do {
            try startIO(device: device, plan: plan)
        } catch {
            stopIO()
            log.error("failed: \(error.localizedDescription, privacy: .public)")
            setStatus(.failed(error.localizedDescription))
        }
    }

    /// Makes the aggregate and waits for it to show its channels (it takes a moment after it is made).
    private func makeAggregate(output: DeviceInfo, input: DeviceInfo) async -> AudioObjectID? {
        guard let id = AudioDevices.makeAggregate(output: output, input: input) else { return nil }
        for _ in 0..<40 {
            if AudioDevices.channels(id, scope: kAudioObjectPropertyScopeInput) > 0,
               AudioDevices.channels(id, scope: kAudioObjectPropertyScopeOutput) > 0 {
                return id
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        AudioDevices.destroyAggregate(id)
        return nil
    }

    // MARK: - The I/O unit

    private func startIO(device: AudioObjectID, plan: DevicePlan) throws {
        let rate: Double = AudioDevices.value(device, kAudioDevicePropertyNominalSampleRate, default: 48_000)
        if abs(core.sampleRate - rate) > 0.5 {
            core.setSampleRate(rate) // audio is stopped here
        }
        let frames = AudioDevices.setBufferFrames(device, UInt32(settings.bufferFrames))

        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else { throw HALError.call("find the I/O unit", -1) }
        var made: AudioUnit?
        try check(AudioComponentInstanceNew(component, &made), "make the I/O unit")
        guard let unit = made else { throw HALError.call("make the I/O unit", -1) }
        self.unit = unit

        let inputChannels = plan.input == nil ? 0 : min(2, AudioDevices.channels(device, scope: kAudioObjectPropertyScopeInput))
        var enableInput: UInt32 = inputChannels > 0 ? 1 : 0
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1,
                                       &enableInput, UInt32(MemoryLayout<UInt32>.size)), "enable the input")
        var current = device
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                       &current, UInt32(MemoryLayout<AudioObjectID>.size)), "choose the device")
        var maxFrames = UInt32(IOContext.capacity)
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                                       &maxFrames, UInt32(MemoryLayout<UInt32>.size)), "set the slice size")
        // What the callbacks see: non-interleaved floats at the device's rate, stereo out, mono or stereo in.
        var output = Self.format(rate: rate, channels: 2)
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                                       &output, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)), "set the output format")
        if inputChannels > 0 {
            var input = Self.format(rate: rate, channels: UInt32(inputChannels))
            try check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1,
                                           &input, UInt32(MemoryLayout<AudioStreamBasicDescription>.size)), "set the input format")
        }

        io.unit = unit
        io.handle = core.realtimeHandle
        io.inputChannels = inputChannels
        try Self.installCallbacks(unit: unit, io: io, input: inputChannels > 0)
        try check(AudioUnitInitialize(unit), "start the I/O unit")
        try check(AudioOutputUnitStart(unit), "start audio")

        running = plan
        applyListening()
        core.setIoLatency(frames: plan.ioLatency(bufferFrames: Int(frames)))
        // The real devices only, never our aggregate: its changes are ours.
        listenToDevices([plan.output.id] + (planned?.input.map { [$0.id] } ?? []))
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                         reason: "Playing and recording audio")
        settings.setRunning(.init(output: plan.output.name, input: inputChannels > 0 ? plan.input?.name : nil,
                                  sampleRate: rate, bufferFrames: Int(frames),
                                  roundTripFrames: plan.ioLatency(bufferFrames: Int(frames)),
                                  builtInSpeaker: plan.outputIsBuiltInSpeaker))
        log.info("""
            running: \(plan.output.name, privacy: .public) \(rate) Hz, input \(plan.input?.name ?? "none", privacy: .public) \
            (\(inputChannels) ch\(self.aggregate != nil ? ", aggregate" : "", privacy: .public)), \(frames) frames, \
            mic hears output \(plan.micHearsOutput(self.settings.listeningOn)), io latency \(plan.ioLatency(bufferFrames: Int(frames)))
            """)
        setStatus(.running(inputEnabled: inputChannels > 0))
    }

    private func stopIO() {
        settings.setRunning(nil)
        running = nil
        AudioDevices.stopListening(deviceListeners)
        deviceListeners = []
        if let unit {
            AudioOutputUnitStop(unit) // returns once the callbacks have stopped
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            self.unit = nil
            io.unit = nil
        }
        if let aggregate {
            AudioDevices.destroyAggregate(aggregate)
            self.aggregate = nil
        }
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    private static func format(rate: Double, channels: UInt32) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: channels,
            mBitsPerChannel: 32, mReserved: 0)
    }

    // MARK: - Changes

    /// The defaults and the device list, for as long as the app runs; and the mic permission, which can be turned on
    /// in System Settings while the app runs.
    private func installListeners() {
        guard systemListeners.isEmpty else { return }
        systemListeners = AudioDevices.listen(
            to: AudioDevices.system,
            [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice,
             kAudioHardwarePropertyDevices]) { [weak self] in self?.devicesChanged("system devices changed") }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActive() }
        })
    }

    /// The devices in use: one going away, or changing rate or data source (headphones plugged into an Intel Mac).
    private func listenToDevices(_ ids: [AudioObjectID]) {
        for id in Set(ids) {
            deviceListeners += AudioDevices.listen(
                to: id, [kAudioDevicePropertyDeviceIsAlive, kAudioDevicePropertyNominalSampleRate,
                         kAudioDevicePropertyDataSource, kAudioDevicePropertyStreamConfiguration]) { [weak self] in
                self?.devicesChanged("device \(id) changed")
            }
        }
    }

    /// A default changed, a device came or went, or one in use changed. Starts over only if that changes the plan;
    /// then the takes end where they are rather than carry on across the gap.
    private func devicesChanged(_ reason: String) {
        if let planned, let now = currentPlan(), now.sameDevices(as: planned) { return }
        core.finishTakes()
        restart(reason)
    }

    /// The plan for the devices there are now and the user's choices; refreshes the settings' device lists too.
    private func currentPlan() -> DevicePlan? {
        let devices = AudioDevices.allInfo()
        let defaultOutput = AudioDevices.defaultOutput, defaultInput = AudioDevices.defaultInput
        settings.refresh(devices: devices, defaultOutput: defaultOutput, defaultInput: defaultInput)
        return DevicePlan.make(devices: devices, defaultOutput: defaultOutput, defaultInput: defaultInput,
                               micGranted: micGranted, output: settings.output, input: settings.input)
    }

    /// Tells the core whether the mic hears the output (echo cancel and the duck then apply): Settings' Listening On.
    private func applyListening() {
        guard let running else { return }
        core.setMuteOnMicOverdub(running.micHearsOutput(settings.listeningOn))
    }

    /// A device or the buffer size was chosen in Settings.
    private func settingsChanged() {
        core.finishTakes()
        restart("settings changed")
    }

    private func becameActive() {
        let granted = AVAudioApplication.shared.recordPermission == .granted
        let failed = if case .failed = status { true } else { false }
        guard granted != micGranted || failed else { return }
        micGranted = granted
        settings.micGranted = granted
        restart("became active, mic \(granted ? "granted" : "not granted")")
    }

    private func setStatus(_ s: AudioEngine.Status) {
        status = s
        report(s)
    }

    // MARK: - Real-time callbacks
    // Built in a nonisolated function so the closures are never main-actor isolated; they capture nothing (C function
    // pointers), finding the context through the refCon.

    nonisolated private static func installCallbacks(unit: AudioUnit, io: IOContext, input: Bool) throws {
        let refCon = Unmanaged.passUnretained(io).toOpaque()
        var render = AURenderCallbackStruct(inputProc: { refCon, _, timestamp, _, frames, ioData in
            let io = Unmanaged<IOContext>.fromOpaque(refCon).takeUnretainedValue()
            guard let handle = io.handle, let ioData else { return noErr }
            let buffers = UnsafeMutableAudioBufferListPointer(ioData)
            guard buffers.count > 0, let left = buffers[0].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            let right = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
            let sampleTime = timestamp.pointee.mFlags.contains(.sampleTimeValid) ? timestamp.pointee.mSampleTime : nil
            RealtimeIO.render(handle, sampleTime: sampleTime, frames: frames, left: left, right: right)
            return noErr
        }, inputProcRefCon: refCon)
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                                       &render, UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "set the output callback")
        guard input else { return }
        var capture = AURenderCallbackStruct(inputProc: { refCon, flags, timestamp, _, frames, _ in
            let io = Unmanaged<IOContext>.fromOpaque(refCon).takeUnretainedValue()
            guard let unit = io.unit, let handle = io.handle, frames <= UInt32(IOContext.capacity) else { return noErr }
            let list = io.list
            list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: frames * 4, mData: io.left)
            if io.inputChannels > 1 {
                list[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: frames * 4, mData: io.right)
            }
            list.unsafeMutablePointer.pointee.mNumberBuffers = UInt32(io.inputChannels)
            let error = AudioUnitRender(unit, flags, timestamp, 1, frames, list.unsafeMutablePointer)
            guard error == noErr else { return error }
            RealtimeIO.input(handle, frames: frames, left: io.left, right: io.inputChannels > 1 ? io.right : nil)
            return noErr
        }, inputProcRefCon: refCon)
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
                                       &capture, UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "set the input callback")
    }
}

/// What the I/O callbacks read: set on the main thread only while the unit is stopped. The input buffers are
/// allocated once, for the largest slice the unit is allowed.
final class IOContext: @unchecked Sendable {
    static let capacity = 4096
    var unit: AudioUnit?
    var handle: RealtimeHandle?
    var inputChannels = 0
    let left = UnsafeMutablePointer<Float>.allocate(capacity: IOContext.capacity)
    let right = UnsafeMutablePointer<Float>.allocate(capacity: IOContext.capacity)
    let list = AudioBufferList.allocate(maximumBuffers: 2)
}

enum HALError: LocalizedError {
    case call(String, OSStatus)

    var errorDescription: String? {
        switch self {
        case .call(let what, let status): "Couldn't \(what) (Core Audio error \(status))."
        }
    }
}

nonisolated private func check(_ status: OSStatus, _ what: String) throws {
    if status != noErr { throw HALError.call(what, status) }
}
#endif
