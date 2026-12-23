import AppKit
import CoreAudio
import Foundation
import IOKit.pwr_mgt

/// Injectable system boundary for reading, writing, and verifying reversible scene settings.
struct SceneEffects: Sendable {
    var isAvailable: @MainActor @Sendable (SceneSettingKey) -> Bool
    var read: @Sendable (SceneSettingKey) async -> SceneValue?
    var write: @Sendable (SceneSettingKey, SceneValue, Bool) async -> Bool
    var reloadFinder: @Sendable () async -> Bool
    var power: @MainActor @Sendable (String) -> PowerAssertion? = { _ in
        PowerAssertion(types: KeepAwakeMode.both.assertionTypes)
    }

    static let live = SceneEffects(
        isAvailable: { key in
            switch key {
            case .nightShift: NightShift.isAvailable
            case .trueTone: TrueTone.isAvailable
            default: true
            }
        },
        read: { key in
            await LiveSceneBridge.read(key)
        },
        write: { key, value, reload in
            await LiveSceneBridge.write(key, value: value, reload: reload)
        },
        reloadFinder: {
            await LiveSceneBridge.reloadProcess(bundleID: "com.apple.finder", name: "Finder")
        }
    )
}

enum LiveSceneBridge {
    private static func offMain<Value: Sendable>(
        _ operation: @escaping @Sendable () -> Value
    ) async -> Value {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: operation())
            }
        }
    }

    static func read(_ key: SceneSettingKey) async -> SceneValue? {
        switch key {
        case .darkMode:
            return await offMain {
                CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
                let raw = CFPreferencesCopyAppValue(
                    "AppleInterfaceStyle" as CFString,
                    kCFPreferencesAnyApplication
                ) as? String
                return .bool(raw?.lowercased() == "dark")
            }
        case .hideDesktopIcons:
            return await offMain {
                guard let createDesktop = readBoolPreference(
                    domain: "com.apple.finder",
                    key: "CreateDesktop",
                    defaultValue: true
                ) else { return nil }
                return .bool(!createDesktop)
            }
        case .hiddenFiles:
            return await offMain {
                guard let shown = readBoolPreference(
                    domain: "com.apple.finder",
                    key: "AppleShowAllFiles",
                    defaultValue: false
                ) else { return nil }
                return .bool(shown)
            }
        case .fileExtensions:
            return await offMain {
                guard let shown = readBoolPreference(
                    domain: nil,
                    key: "AppleShowAllExtensions",
                    defaultValue: false
                ) else { return nil }
                return .bool(shown)
            }
        case .dockAutohide:
            return await offMain {
                guard let hidden = readBoolPreference(
                    domain: "com.apple.dock",
                    key: "autohide",
                    defaultValue: false
                ) else { return nil }
                return .bool(hidden)
            }
        case .stageManager:
            return await offMain {
                guard let enabled = readBoolPreference(
                    domain: "com.apple.WindowManager",
                    key: "GloballyEnabled",
                    defaultValue: false
                ) else { return nil }
                return .bool(enabled)
            }
        case .nightShift:
            guard NightShift.isAvailable else { return nil }
            return await offMain { .bool(NightShift.isEnabled()) }
        case .trueTone:
            guard TrueTone.isAvailable else { return nil }
            return await offMain { .bool(TrueTone.isEnabled()) }
        case .mute:
            if let coreAudio = await offMain({ readCoreAudioMute() }) {
                return .bool(coreAudio)
            }
            let result = await Shell.execute(
                "/usr/bin/osascript",
                ["-e", "output muted of (get volume settings)"],
                timeout: 10
            )
            guard result.success else { return nil }
            let raw = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard raw == "true" || raw == "false" else { return nil }
            return .bool(raw == "true")
        case .airDrop:
            return await offMain {
                CFPreferencesAppSynchronize("com.apple.sharingd" as CFString)
                let raw = CFPreferencesCopyAppValue(
                    "DiscoverableMode" as CFString,
                    "com.apple.sharingd" as CFString
                ) as? String
                let mode = raw.flatMap { SystemController.airDropModes.contains($0) ? $0 : nil } ?? "Off"
                return .string(mode)
            }
        case .keepAwake:
            return nil
        }
    }

    static func write(_ key: SceneSettingKey, value: SceneValue, reload: Bool) async -> Bool {
        switch (key, value) {
        case (.darkMode, .bool(let dark)):
            let script = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(dark)"
            return await Shell.execute("/usr/bin/osascript", ["-e", script], timeout: 15).success
        case (.hideDesktopIcons, .bool(let hide)):
            let raw = !hide
            let wrote = await Shell.execute(
                "/usr/bin/defaults",
                ["write", "com.apple.finder", "CreateDesktop", "-bool", raw ? "true" : "false"],
                timeout: 5
            ).success
            guard wrote else { return false }
            return reload ? await reloadProcess(bundleID: "com.apple.finder", name: "Finder") : true
        case (.hiddenFiles, .bool(let show)):
            let wrote = await Shell.execute(
                "/usr/bin/defaults",
                ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", show ? "true" : "false"],
                timeout: 5
            ).success
            guard wrote else { return false }
            return reload ? await reloadProcess(bundleID: "com.apple.finder", name: "Finder") : true
        case (.fileExtensions, .bool(let show)):
            let wrote = await Shell.execute(
                "/usr/bin/defaults",
                ["write", "-g", "AppleShowAllExtensions", "-bool", show ? "true" : "false"],
                timeout: 5
            ).success
            guard wrote else { return false }
            return reload ? await reloadProcess(bundleID: "com.apple.finder", name: "Finder") : true
        case (.dockAutohide, .bool(let hide)):
            let wrote = await Shell.execute(
                "/usr/bin/defaults",
                ["write", "com.apple.dock", "autohide", "-bool", hide ? "true" : "false"],
                timeout: 5
            ).success
            guard wrote else { return false }
            return reload ? await reloadProcess(bundleID: "com.apple.dock", name: "Dock") : true
        case (.stageManager, .bool(let enabled)):
            let wrote = await Shell.execute(
                "/usr/bin/defaults",
                ["write", "com.apple.WindowManager", "GloballyEnabled", "-bool", enabled ? "true" : "false"],
                timeout: 5
            ).success
            guard wrote else { return false }
            return reload ? await reloadProcess(bundleID: "com.apple.WindowManager", name: "WindowManager") : true
        case (.nightShift, .bool(let enabled)):
            guard NightShift.isAvailable else { return false }
            return await offMain { NightShift.setEnabled(enabled) }
        case (.trueTone, .bool(let enabled)):
            guard TrueTone.isAvailable else { return false }
            return await offMain { TrueTone.setEnabled(enabled) }
        case (.mute, .bool(let muted)):
            if await offMain({ writeCoreAudioMute(muted) }) {
                return true
            }
            return await Shell.execute(
                "/usr/bin/osascript",
                ["-e", "set volume output muted \(muted)"],
                timeout: 10
            ).success
        case (.airDrop, .string(let mode)):
            guard SystemController.airDropModes.contains(mode) else { return false }
            let wrote = await Shell.execute(
                "/usr/bin/defaults",
                ["write", "com.apple.sharingd", "DiscoverableMode", "-string", mode],
                timeout: 5
            ).success
            guard wrote else { return false }
            return reload ? await reloadDaemon(path: "/usr/libexec/sharingd", name: "sharingd") : true
        default:
            return false
        }
    }

    static func reloadProcess(bundleID: String, name: String) async -> Bool {
        let running = await MainActor.run {
            !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        }
        guard running else { return true }
        return await Shell.execute("/usr/bin/killall", [name], timeout: 5).success
    }

    static func reloadDaemon(path: String, name: String) async -> Bool {
        let result = await Shell.execute("/usr/bin/pkill", ["-f", path], timeout: 5)
        if result.success || result.terminationStatus == 1 { return true }
        return await Shell.execute("/usr/bin/killall", [name], timeout: 5).success
    }

    static func parseBoolPreference(_ raw: Any?, defaultValue: Bool) -> Bool? {
        guard let raw else { return defaultValue }
        if let flag = raw as? Bool { return flag }
        if let number = raw as? NSNumber { return number.boolValue }
        if let text = raw as? String {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard ["true", "false", "yes", "no", "1", "0"].contains(clean) else { return nil }
            return SystemParsing.bool(fromDefaultsOutput: clean)
        }
        return nil
    }

    private static func readBoolPreference(domain: String?, key: String, defaultValue: Bool) -> Bool? {
        let appID: CFString = domain.map { $0 as CFString } ?? kCFPreferencesAnyApplication
        CFPreferencesAppSynchronize(appID)
        let raw = CFPreferencesCopyAppValue(key as CFString, appID)
        return parseBoolPreference(raw, defaultValue: defaultValue)
    }

    private static func readCoreAudioMute() -> Bool? {
        let device = AudioOutput.currentDeviceID()
        guard device != 0 else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted)
        guard status == noErr else { return nil }
        return muted != 0
    }

    private static func writeCoreAudioMute(_ muted: Bool) -> Bool {
        let device = AudioOutput.currentDeviceID()
        guard device != 0 else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(device, &address) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(device, &address, &settable) == noErr,
              settable.boolValue else { return false }
        var raw: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectSetPropertyData(device, &address, 0, nil, size, &raw) == noErr
    }
}
