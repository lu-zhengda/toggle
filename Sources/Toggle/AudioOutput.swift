import AudioToolbox
import CoreAudio
import Foundation

struct AudioDevice: Identifiable, Equatable, Sendable {
    let id: AudioDeviceID
    let name: String
}

struct AudioMuteState: Equatable, Sendable {
    let muted: Bool
    let supported: Bool
}

/// Reads and switches default audio output/input devices and mute states via CoreAudio.
enum AudioOutput {
    private static let volumeLock = NSLock()
    nonisolated(unsafe) private static var savedInputVolumes: [AudioDeviceID: Float32] = [:]
    nonisolated(unsafe) private static var savedOutputVolumes: [AudioDeviceID: Float32] = [:]

    private static let muteElements: [AudioObjectPropertyElement] = [
        kAudioObjectPropertyElementMain, 1, 2,
    ]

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

    static func outputMuteState(deviceID: AudioDeviceID = currentDeviceID()) -> AudioMuteState {
        muteState(deviceID: deviceID, scope: kAudioObjectPropertyScopeOutput)
    }

    static func inputMuteState(deviceID: AudioDeviceID = currentInputDeviceID()) -> AudioMuteState {
        muteState(deviceID: deviceID, scope: kAudioObjectPropertyScopeInput)
    }

    @discardableResult
    static func setOutputMuted(_ muted: Bool, deviceID: AudioDeviceID = currentDeviceID()) -> Bool {
        setMute(muted, deviceID: deviceID, scope: kAudioObjectPropertyScopeOutput)
    }

    @discardableResult
    static func setInputMuted(_ muted: Bool, deviceID: AudioDeviceID = currentInputDeviceID()) -> Bool {
        setMute(muted, deviceID: deviceID, scope: kAudioObjectPropertyScopeInput)
    }

    /// Pure volume-based mute fallback decision, kept testable without hardware.
    static func restoredVolume(saved: Float32?, fallback: Float32 = 0.75) -> Float32 {
        guard let saved, saved > 0.01 else { return fallback }
        return min(max(saved, 0.05), 1.0)
    }

    private static func settableMuteElements(
        _ id: AudioDeviceID,
        scope: AudioObjectPropertyScope
    ) -> [AudioObjectPropertyElement] {
        guard id != 0 else { return [] }
        var main = address(kAudioDevicePropertyMute, scope, element: kAudioObjectPropertyElementMain)
        if isPropertySettable(id, address: &main) {
            return [kAudioObjectPropertyElementMain]
        }
        return muteElements.dropFirst().filter { element in
            var addr = address(kAudioDevicePropertyMute, scope, element: element)
            return isPropertySettable(id, address: &addr)
        }
    }

    private static func isPropertySettable(
        _ id: AudioDeviceID,
        address: inout AudioObjectPropertyAddress
    ) -> Bool {
        guard AudioObjectHasProperty(id, &address) else { return false }
        var settable: DarwinBoolean = false
        let status = AudioObjectIsPropertySettable(id, &address, &settable)
        return status == noErr && settable.boolValue
    }

    private static func virtualVolume(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Float32? {
        guard id != 0 else { return nil }
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope)
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &volume) == noErr else { return nil }
        return volume
    }

    private static func canSetVirtualVolume(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        guard id != 0 else { return false }
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope)
        return isPropertySettable(id, address: &addr)
    }

    private static func setVirtualVolume(
        _ volume: Float32,
        deviceID id: AudioDeviceID,
        scope: AudioObjectPropertyScope
    ) -> Bool {
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope)
        var value = min(max(volume, 0), 1)
        return AudioObjectSetPropertyData(
            id, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &value
        ) == noErr
    }

    private static func muteState(
        deviceID id: AudioDeviceID,
        scope: AudioObjectPropertyScope
    ) -> AudioMuteState {
        guard id != 0 else { return AudioMuteState(muted: false, supported: false) }
        let elements = settableMuteElements(id, scope: scope)
        if !elements.isEmpty {
            let values = elements.compactMap { element -> Bool? in
                var addr = address(kAudioDevicePropertyMute, scope, element: element)
                var raw: UInt32 = 0
                var size = UInt32(MemoryLayout<UInt32>.size)
                guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &raw) == noErr else {
                    return nil
                }
                return raw != 0
            }
            if !values.isEmpty {
                return AudioMuteState(muted: values.allSatisfy { $0 }, supported: true)
            }
        }
        if canSetVirtualVolume(id, scope: scope), let volume = virtualVolume(id, scope: scope) {
            return AudioMuteState(muted: volume <= 0.001, supported: true)
        }
        return AudioMuteState(muted: false, supported: false)
    }

    private static func setMute(
        _ muted: Bool,
        deviceID id: AudioDeviceID,
        scope: AudioObjectPropertyScope
    ) -> Bool {
        guard id != 0 else { return false }
        let elements = settableMuteElements(id, scope: scope)
        if !elements.isEmpty {
            var allSucceeded = true
            var raw: UInt32 = muted ? 1 : 0
            for element in elements {
                var addr = address(kAudioDevicePropertyMute, scope, element: element)
                let status = AudioObjectSetPropertyData(
                    id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &raw
                )
                if status != noErr { allSucceeded = false }
            }
            if allSucceeded { return true }
        }
        guard canSetVirtualVolume(id, scope: scope) else { return false }
        if muted {
            if let current = virtualVolume(id, scope: scope), current > 0.01 {
                storeVolume(current, for: id, scope: scope)
            }
            return setVirtualVolume(0, deviceID: id, scope: scope)
        }
        let target = restoredVolume(saved: loadVolume(for: id, scope: scope))
        return setVirtualVolume(target, deviceID: id, scope: scope)
    }

    private static func storeVolume(
        _ volume: Float32,
        for id: AudioDeviceID,
        scope: AudioObjectPropertyScope
    ) {
        volumeLock.lock()
        if scope == kAudioObjectPropertyScopeInput {
            savedInputVolumes[id] = volume
        } else {
            savedOutputVolumes[id] = volume
        }
        volumeLock.unlock()
    }

    private static func loadVolume(
        for id: AudioDeviceID,
        scope: AudioObjectPropertyScope
    ) -> Float32? {
        volumeLock.lock()
        defer { volumeLock.unlock() }
        return scope == kAudioObjectPropertyScopeInput ? savedInputVolumes[id] : savedOutputVolumes[id]
    }
}
