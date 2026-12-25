import CoreAudio
import Foundation

struct AudioDevice: Identifiable, Equatable, Sendable {
    let id: AudioDeviceID
    let name: String
}

enum AudioMuteState: Equatable, Sendable {
    case unavailable, mixed, allMuted, allUnmuted

    var muted: Bool { self == .allMuted }
    var supported: Bool { self != .unavailable }

    func confirms(_ target: Bool) -> Bool {
        self == (target ? .allMuted : .allUnmuted)
    }
}

/// How far a mute write got before it ended.
enum MuteWrite: Equatable, Sendable {
    /// No channel was touched, so the request can move to another device.
    case notAttempted
    /// At least one channel was tried, but not every channel accepted the value.
    case partial
    case complete
}

struct MuteChange: Equatable, Sendable {
    enum Result: Equatable, Sendable {
        case confirmed, failed
        /// Another device became the default before anything was written.
        case moved
        /// Another device became the default after a write was tried. The first
        /// device may have changed, so the request must not be repeated on the next.
        case interrupted
    }

    var state: AudioMuteState
    var result: Result
}

struct AudioSnapshot: Equatable, Sendable {
    var devices: [AudioDevice]
    var current: AudioDeviceID
    var mute: AudioMuteState
}

/// One direction of audio as the controller uses it. Tests substitute simulated devices.
struct AudioAccess: Sendable {
    var devices: @Sendable () -> [AudioDevice]
    var current: @Sendable () -> AudioDeviceID
    var select: @Sendable (AudioDeviceID) -> Bool
    var muteState: @Sendable (AudioDeviceID) -> AudioMuteState
    var setMuted: @Sendable (Bool, AudioDeviceID) -> MuteWrite

    static let output = AudioAccess(
        devices: { AudioOutput.outputDevices() },
        current: { AudioOutput.currentDeviceID() },
        select: { AudioOutput.setDevice($0) },
        muteState: { AudioOutput.outputMuteState(deviceID: $0) },
        setMuted: { AudioOutput.setOutputMuted($0, deviceID: $1) }
    )

    static let input = AudioAccess(
        devices: { AudioOutput.inputDevices() },
        current: { AudioOutput.currentInputDeviceID() },
        select: { AudioOutput.setInputDevice($0) },
        muteState: { AudioOutput.inputMuteState(deviceID: $0) },
        setMuted: { AudioOutput.setInputMuted($0, deviceID: $1) }
    )

    /// The mute state always belongs to the device it is reported with. If the
    /// default keeps changing, the state is unavailable rather than another device's.
    func snapshot() -> AudioSnapshot {
        for _ in 0..<3 {
            let device = current()
            let mute = muteState(device)
            let list = devices()
            if device == current() { return AudioSnapshot(devices: list, current: device, mute: mute) }
        }
        return AudioSnapshot(devices: devices(), current: current(), mute: .unavailable)
    }

    /// The mute state of the default device, even if the default moves during the read.
    func currentMuteState() -> AudioMuteState {
        for _ in 0..<3 {
            let device = current()
            let mute = muteState(device)
            if device == current() { return mute }
        }
        return .unavailable
    }

    /// Writes only to `device`, and only while it is readable and still the
    /// default after that read.
    func changeMute(to target: Bool, on device: AudioDeviceID) -> MuteChange {
        guard device != 0 else { return MuteChange(state: .unavailable, result: .failed) }
        guard device == current() else { return MuteChange(state: .unavailable, result: .moved) }
        let before = muteState(device)
        guard device == current() else { return MuteChange(state: .unavailable, result: .moved) }
        guard before.supported else { return MuteChange(state: .unavailable, result: .failed) }
        if before.confirms(target) { return MuteChange(state: before, result: .confirmed) }
        let written = setMuted(target, device)
        let after = muteState(device)
        guard device == current() else {
            return MuteChange(state: .unavailable, result: written == .notAttempted ? .moved : .interrupted)
        }
        return MuteChange(state: after, result: written == .complete && after.confirms(target) ? .confirmed : .failed)
    }
}

/// Reads and switches default audio output/input devices and mute states via CoreAudio.
enum AudioOutput {
    private static func address(
        _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    private static func allDeviceIDs() -> [AudioDeviceID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size
        ) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids
        ) == noErr else { return [] }
        return ids
    }

    private static func hasStreams(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var addr = address(kAudioDevicePropertyStreams, scope)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size > 0
    }

    private static func name(_ id: AudioDeviceID) -> String {
        var addr = address(kAudioObjectPropertyName)
        var cfName: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        let status = withUnsafeMutablePointer(to: &cfName) {
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, $0)
        }
        return status == noErr ? (cfName as String) : "Unknown"
    }

    static func outputDevices() -> [AudioDevice] {
        devices(for: kAudioObjectPropertyScopeOutput)
    }

    static func inputDevices() -> [AudioDevice] {
        devices(for: kAudioObjectPropertyScopeInput)
    }

    private static func devices(for scope: AudioObjectPropertyScope) -> [AudioDevice] {
        allDeviceIDs()
            .filter { hasStreams($0, scope: scope) }
            .map { AudioDevice(id: $0, name: name($0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func currentDeviceID() -> AudioDeviceID {
        defaultDevice(for: kAudioHardwarePropertyDefaultOutputDevice)
    }

    static func currentInputDeviceID() -> AudioDeviceID {
        defaultDevice(for: kAudioHardwarePropertyDefaultInputDevice)
    }

    private static func defaultDevice(for selector: AudioObjectPropertySelector) -> AudioDeviceID {
        var addr = address(selector)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device
        )
        return status == noErr ? device : 0
    }

    /// Sets default output and, when supported, mirrors the same device for alert sounds.
    @discardableResult
    static func setDevice(_ id: AudioDeviceID) -> Bool {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        var device = id
        let outputStatus = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
            UInt32(MemoryLayout<AudioDeviceID>.size), &device
        )

        var systemAddr = address(kAudioHardwarePropertyDefaultSystemOutputDevice)
        _ = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &systemAddr, 0, nil,
            UInt32(MemoryLayout<AudioDeviceID>.size), &device
        )
        return outputStatus == noErr
    }

    @discardableResult
    static func setInputDevice(_ id: AudioDeviceID) -> Bool {
        var addr = address(kAudioHardwarePropertyDefaultInputDevice)
        var device = id
        let status = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
            UInt32(MemoryLayout<AudioDeviceID>.size), &device
        )
        return status == noErr
    }

    static func deviceUID(_ id: AudioDeviceID) -> String? {
        guard id != 0 else { return nil }
        var addr = address(kAudioDevicePropertyDeviceUID)
        var cfUID: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &cfUID)
        guard status == noErr, let uid = cfUID?.takeRetainedValue() as String?, !uid.isEmpty else {
            return nil
        }
        return uid
    }

    static func outputDeviceID(forUID uid: String) -> AudioDeviceID? {
        guard !uid.isEmpty else { return nil }
        return allDeviceIDs().first {
            hasStreams($0, scope: kAudioObjectPropertyScopeOutput) && deviceUID($0) == uid
        }
    }

    static func outputMuteState(deviceID: AudioDeviceID = currentDeviceID()) -> AudioMuteState {
        muteState(deviceID: deviceID, scope: kAudioObjectPropertyScopeOutput)
    }

    /// Reads mute state for the specific output device identified by stable UID,
    /// even when another device is currently the default output.
    static func outputMuteState(deviceUID uid: String) -> AudioMuteState {
        guard let id = outputDeviceID(forUID: uid) else { return .unavailable }
        let state = outputMuteState(deviceID: id)
        return deviceUID(id) == uid ? state : .unavailable
    }

    static func inputMuteState(deviceID: AudioDeviceID = currentInputDeviceID()) -> AudioMuteState {
        muteState(deviceID: deviceID, scope: kAudioObjectPropertyScopeInput)
    }

    static func setOutputMuted(_ muted: Bool, deviceID: AudioDeviceID = currentDeviceID()) -> MuteWrite {
        setMute(muted, deviceID: deviceID, scope: kAudioObjectPropertyScopeOutput)
    }

    /// Writes mute only to the specific output device identified by stable UID,
    /// re-verifying the UID before every channel write so a recycled ID cannot
    /// touch another device.
    static func setOutputMuted(_ muted: Bool, deviceUID uid: String) -> MuteWrite {
        guard let id = outputDeviceID(forUID: uid) else { return .notAttempted }
        let addresses = muteAddresses(id, scope: kAudioObjectPropertyScopeOutput)
        guard !addresses.isEmpty else { return .notAttempted }
        return writeMute(
            addresses,
            isDefault: { deviceUID(id) == uid },
            write: { address in
                var addr = address
                var raw: UInt32 = muted ? 1 : 0
                return AudioObjectSetPropertyData(
                    id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &raw
                ) == noErr
            }
        )
    }

    static func setInputMuted(_ muted: Bool, deviceID: AudioDeviceID = currentInputDeviceID()) -> MuteWrite {
        setMute(muted, deviceID: deviceID, scope: kAudioObjectPropertyScopeInput)
    }

    /// A stream can carry several interleaved channels. Count channels across
    /// all buffers, including those beyond a stereo pair.
    private static func channelCount(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> UInt32 {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr,
              size >= MemoryLayout<AudioBufferList>.size else { return 0 }
        let storage = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { storage.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, storage) == noErr,
              size >= MemoryLayout<AudioBufferList>.size else { return 0 }
        let buffers = UnsafeMutableAudioBufferListPointer(storage.assumingMemoryBound(to: AudioBufferList.self))
        guard buffers.count <= 1 + (Int(size) - MemoryLayout<AudioBufferList>.size) / MemoryLayout<AudioBuffer>.stride
        else { return 0 }
        return buffers.reduce(0) { $0 + $1.mNumberChannels }
    }

    static func muteElements(
        channelCount: () -> UInt32, settable: (AudioObjectPropertyElement) -> Bool
    ) -> [AudioObjectPropertyElement] {
        if settable(kAudioObjectPropertyElementMain) { return [kAudioObjectPropertyElementMain] }
        let count = channelCount()
        guard count > 0, (1...count).allSatisfy(settable) else { return [] }
        return Array(1...count)
    }

    static func muteAddresses(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> [AudioObjectPropertyAddress] {
        guard id != 0 else { return [] }
        let elements = muteElements(channelCount: { channelCount(id, scope: scope) }) { element in
            var addr = address(kAudioDevicePropertyMute, scope, element: element)
            var settable: DarwinBoolean = false
            return AudioObjectHasProperty(id, &addr)
                && AudioObjectIsPropertySettable(id, &addr, &settable) == noErr && settable.boolValue
        }
        return elements.map { address(kAudioDevicePropertyMute, scope, element: $0) }
    }

    static func readMute(
        _ addresses: [AudioObjectPropertyAddress], read: (AudioObjectPropertyAddress) -> Bool?
    ) -> AudioMuteState {
        guard !addresses.isEmpty else { return .unavailable }
        var state: AudioMuteState?
        for addr in addresses {
            guard let muted = read(addr) else { return .unavailable }
            let current: AudioMuteState = muted ? .allMuted : .allUnmuted
            state = state == nil || state == current ? current : .mixed
        }
        return state ?? .unavailable
    }

    private static func muteState(deviceID id: AudioDeviceID, scope: AudioObjectPropertyScope) -> AudioMuteState {
        readMute(muteAddresses(id, scope: scope)) { address in
            var addr = address
            var raw: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &raw) == noErr,
                  size == MemoryLayout<UInt32>.size else { return nil }
            return raw != 0
        }
    }

    /// Checks the default again before every channel, because it can move
    /// between two writes. Channels after that point are left alone.
    static func writeMute(
        _ addresses: [AudioObjectPropertyAddress],
        isDefault: () -> Bool,
        write: (AudioObjectPropertyAddress) -> Bool
    ) -> MuteWrite {
        var result = MuteWrite.notAttempted
        for addr in addresses {
            guard isDefault() else { return result == .notAttempted ? .notAttempted : .partial }
            let accepted = write(addr)
            result = accepted && result != .partial ? .complete : .partial
        }
        return result
    }

    private static func setMute(
        _ muted: Bool, deviceID id: AudioDeviceID, scope: AudioObjectPropertyScope
    ) -> MuteWrite {
        let isInput = scope == kAudioObjectPropertyScopeInput
        return writeMute(
            muteAddresses(id, scope: scope),
            isDefault: { id == (isInput ? currentInputDeviceID() : currentDeviceID()) },
            write: { address in
                var addr = address
                var raw: UInt32 = muted ? 1 : 0
                return AudioObjectSetPropertyData(
                    id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &raw
                ) == noErr
            }
        )
    }
}
