#if os(macOS)
import CoreAudio
import Foundation

/// The Core Audio HAL calls the driver makes: reading devices, setting a few of their properties, making the private
/// aggregate and listening for changes. Main thread.
enum AudioDevices {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    // MARK: - Reading

    static func all() -> [AudioObjectID] {
        var address = Self.address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static var defaultOutput: AudioObjectID { value(system, kAudioHardwarePropertyDefaultOutputDevice, default: 0) }
    static var defaultInput: AudioObjectID { value(system, kAudioHardwarePropertyDefaultInputDevice, default: 0) }

    static func info(_ id: AudioObjectID) -> DeviceInfo {
        let input = kAudioObjectPropertyScopeInput, output = kAudioObjectPropertyScopeOutput
        let outputChannels = channels(id, scope: output)
        let source: UInt32? = outputChannels > 0
            ? optionalValue(id, kAudioDevicePropertyDataSource, scope: output) : nil
        return DeviceInfo(
            id: id,
            uid: string(id, kAudioDevicePropertyDeviceUID) ?? "",
            name: string(id, kAudioObjectPropertyName) ?? "",
            transport: value(id, kAudioDevicePropertyTransportType, default: 0),
            outputDataSource: source,
            inputChannels: channels(id, scope: input),
            outputChannels: outputChannels,
            nominalRate: value(id, kAudioDevicePropertyNominalSampleRate, default: 0),
            outputLatency: latency(id, scope: output),
            inputLatency: latency(id, scope: input))
    }

    /// The stream channels on one side of a device.
    static func channels(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var address = Self.address(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Device latency + safety offset + the first stream's latency, on one side.
    private static func latency(_ id: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        guard channels(id, scope: scope) > 0 else { return 0 }
        let device: UInt32 = value(id, kAudioDevicePropertyLatency, scope: scope, default: 0)
        let safety: UInt32 = value(id, kAudioDevicePropertySafetyOffset, scope: scope, default: 0)
        var address = Self.address(kAudioDevicePropertyStreams, scope: scope)
        var size: UInt32 = 0
        var stream: UInt32 = 0
        if AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 {
            var streams = [AudioStreamID](repeating: 0, count: Int(size) / MemoryLayout<AudioStreamID>.size)
            if AudioObjectGetPropertyData(id, &address, 0, nil, &size, &streams) == noErr, let first = streams.first {
                stream = value(first, kAudioStreamPropertyLatency, default: 0)
            }
        }
        return Int(device) + Int(safety) + Int(stream)
    }

    // MARK: - Setting

    /// Asks for `frames` per I/O cycle, within what the device allows. Returns what it runs at.
    @discardableResult
    static func setBufferFrames(_ id: AudioObjectID, _ frames: UInt32) -> UInt32 {
        let range: AudioValueRange = value(id, kAudioDevicePropertyBufferFrameSizeRange, default: AudioValueRange())
        var wanted = frames
        if range.mMaximum > 0 { wanted = UInt32(min(max(Double(frames), range.mMinimum), range.mMaximum)) }
        var address = Self.address(kAudioDevicePropertyBufferFrameSize)
        AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &wanted)
        return value(id, kAudioDevicePropertyBufferFrameSize, default: frames)
    }

    /// Sets a device's nominal sample rate; false if it refused.
    static func setNominalRate(_ id: AudioObjectID, _ rate: Double) -> Bool {
        var address = Self.address(kAudioDevicePropertyNominalSampleRate)
        var wanted = rate
        return AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Double>.size), &wanted) == noErr
    }

    // MARK: - Aggregate

    /// A private aggregate (seen by this process only) of `output`, as the clock, and `input`, drift compensated.
    static func makeAggregate(output: DeviceInfo, input: DeviceInfo) -> AudioObjectID? {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Spool",
            kAudioAggregateDeviceUIDKey: aggregatePrefix + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceMainSubDeviceKey: output.uid,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: output.uid, kAudioSubDeviceDriftCompensationKey: 0],
                [kAudioSubDeviceUIDKey: input.uid, kAudioSubDeviceDriftCompensationKey: 1],
            ],
        ]
        var id: AudioObjectID = 0
        guard AudioHardwareCreateAggregateDevice(description as CFDictionary, &id) == noErr, id != 0 else { return nil }
        return id
    }

    private static let aggregatePrefix = "com.mdq3.spool.aggregate."

    /// The devices there are, leaving out the aggregates this app makes (each run makes a new one).
    static func allInfo() -> [DeviceInfo] {
        all().map(info).filter { !$0.uid.hasPrefix(aggregatePrefix) }
    }

    static func destroyAggregate(_ id: AudioObjectID) {
        AudioHardwareDestroyAggregateDevice(id)
    }

    // MARK: - Listening

    /// Calls `changed` on the main queue whenever one of `selectors` changes on `object` (in any scope). Returns what
    /// `stopListening` needs.
    static func listen(to object: AudioObjectID, _ selectors: [AudioObjectPropertySelector],
                       changed: @escaping @MainActor () -> Void) -> [Listener] {
        selectors.map { selector in
            let block: AudioObjectPropertyListenerBlock = { _, _ in MainActor.assumeIsolated { changed() } }
            var address = Self.address(selector, scope: kAudioObjectPropertyScopeWildcard)
            AudioObjectAddPropertyListenerBlock(object, &address, .main, block)
            return Listener(object: object, selector: selector, block: block)
        }
    }

    static func stopListening(_ listeners: [Listener]) {
        for l in listeners {
            var address = Self.address(l.selector, scope: kAudioObjectPropertyScopeWildcard)
            AudioObjectRemovePropertyListenerBlock(l.object, &address, .main, l.block)
        }
    }

    struct Listener {
        let object: AudioObjectID
        let selector: AudioObjectPropertySelector
        let block: AudioObjectPropertyListenerBlock
    }

    // MARK: - Property helpers

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func value<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, default fallback: T) -> T {
        optionalValue(id, selector, scope: scope) ?? fallback
    }

    static func optionalValue<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                 scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var address = Self.address(selector, scope: scope)
        guard AudioObjectHasProperty(id, &address) else { return nil }
        var size = UInt32(MemoryLayout<T>.size)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return nil }
        return raw.load(as: T.self)
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = Self.address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
#endif
