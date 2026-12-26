import AppKit
import Foundation
import IOKit.pwr_mgt

enum SceneReadResult: Equatable, Sendable {
    case value(SceneValue, targetID: String? = nil)
    case unavailable
    case failed
}

/// Injectable output-audio boundary for per-device scene mute snapshots and restores.
struct SceneAudioAccess: Sendable {
    enum DefaultSnapshot: Equatable, Sendable {
        case device(uid: String, state: AudioMuteState)
        case none
        case unstable
    }

    var currentDeviceUID: @Sendable () -> String?
    var muteState: @Sendable (String) -> AudioMuteState
    var setMuted: @Sendable (Bool, String) -> MuteWrite

    static let live = SceneAudioAccess(
        currentDeviceUID: {
            AudioOutput.deviceUID(AudioOutput.currentDeviceID())
        },
        muteState: { uid in
            AudioOutput.outputMuteState(deviceUID: uid)
        },
        setMuted: { muted, uid in
            AudioOutput.setOutputMuted(muted, deviceUID: uid)
        }
    )

    /// Captures the default output device's stable UID and mute state together,
    /// retrying if the default moves mid-read.
    func snapshotDefault() -> DefaultSnapshot {
        for _ in 0..<3 {
            guard let uid = currentDeviceUID() else { return .none }
            let state = muteState(uid)
            if currentDeviceUID() == uid {
                return .device(uid: uid, state: state)
            }
        }
        return .unstable
    }
}

/// Injectable system boundary for reading, writing, and verifying reversible scene settings.
struct SceneEffects: Sendable {
    var isAvailable: @MainActor @Sendable (SceneSettingKey) -> Bool
    var snapshot: @Sendable (SceneSettingKey) async -> SceneReadResult
    var read: @Sendable (SceneSettingKey, String?) async -> SceneValue?
    var write: @Sendable (SceneSettingKey, SceneValue, String?, Bool) async -> Bool
    var reloadFinder: @Sendable () async -> Bool
    var power: @MainActor @Sendable (String) -> PowerAssertion? = { _ in
        PowerAssertion(types: KeepAwakeMode.both.assertionTypes)
    }

    init(
        isAvailable: @escaping @MainActor @Sendable (SceneSettingKey) -> Bool,
        snapshot: @escaping @Sendable (SceneSettingKey) async -> SceneReadResult,
        read: @escaping @Sendable (SceneSettingKey, String?) async -> SceneValue?,
        write: @escaping @Sendable (SceneSettingKey, SceneValue, String?, Bool) async -> Bool,
        reloadFinder: @escaping @Sendable () async -> Bool,
        power: @escaping @MainActor @Sendable (String) -> PowerAssertion? = { _ in
            PowerAssertion(types: KeepAwakeMode.both.assertionTypes)
        }
    ) {
        self.isAvailable = isAvailable
        self.snapshot = snapshot
        self.read = read
        self.write = write
        self.reloadFinder = reloadFinder
        self.power = power
    }

    init(
        isAvailable: @escaping @MainActor @Sendable (SceneSettingKey) -> Bool,
        read: @escaping @Sendable (SceneSettingKey) async -> SceneValue?,
        write: @escaping @Sendable (SceneSettingKey, SceneValue, Bool) async -> Bool,
        reloadFinder: @escaping @Sendable () async -> Bool,
        power: @escaping @MainActor @Sendable (String) -> PowerAssertion? = { _ in
            PowerAssertion(types: KeepAwakeMode.both.assertionTypes)
        }
    ) {
        self.isAvailable = isAvailable
        self.snapshot = { key in
            if let value = await read(key) {
                return .value(value, targetID: nil)
            }
            return .failed
        }
        self.read = { key, _ in await read(key) }
        self.write = { key, value, _, reload in await write(key, value, reload) }
        self.reloadFinder = reloadFinder
        self.power = power
    }

    static let live = makeLive()

    static func makeLive(audio: SceneAudioAccess = .live) -> SceneEffects {
        SceneEffects(
            isAvailable: { key in
                switch key {
                case .nightShift: NightShift.isAvailable
                case .trueTone: TrueTone.isAvailable
                default: true
                }
            },
            snapshot: { key in
                await LiveSceneBridge.snapshot(key, audio: audio)
            },
            read: { key, targetID in
                await LiveSceneBridge.read(key, targetID: targetID, audio: audio)
            },
            write: { key, value, targetID, reload in
                await LiveSceneBridge.write(key, value: value, targetID: targetID, reload: reload, audio: audio)
            },
            reloadFinder: {
                await LiveSceneBridge.reloadProcess(bundleID: "com.apple.finder", name: "Finder")
            }
        )
    }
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

    static func snapshot(_ key: SceneSettingKey, audio: SceneAudioAccess = .live) async -> SceneReadResult {
        if key == .mute {
            return await offMain {
                switch audio.snapshotDefault() {
                case .none:
                    return .unavailable
                case .unstable:
                    return .failed
                case .device(_, .unavailable), .device(_, .mixed):
                    return .unavailable
                case .device(let uid, .allMuted):
                    return .value(.bool(true), targetID: uid)
                case .device(let uid, .allUnmuted):
                    return .value(.bool(false), targetID: uid)
                }
            }
        }
        guard let value = await read(key, targetID: nil, audio: audio) else { return .failed }
        return .value(value, targetID: nil)
    }

    static func read(
        _ key: SceneSettingKey,
        targetID: String? = nil,
        audio: SceneAudioAccess = .live
    ) async -> SceneValue? {
        switch key {
        case .darkMode:
            return await offMain { .bool(Appearance.isDark()) }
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
            guard let uid = targetID, !uid.isEmpty else { return nil }
            return await offMain {
                switch audio.muteState(uid) {
                case .allMuted: .bool(true)
                case .allUnmuted: .bool(false)
                case .unavailable, .mixed: nil
                }
            }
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

    static func write(
        _ key: SceneSettingKey,
        value: SceneValue,
        targetID: String? = nil,
        reload: Bool,
        audio: SceneAudioAccess = .live
    ) async -> Bool {
        switch (key, value) {
        case (.darkMode, .bool(let dark)):
            if Appearance.hasNativeWrite, await offMain({ Appearance.setDark(dark) }) {
                return true
            }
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
            guard let uid = targetID, !uid.isEmpty else { return false }
            return await offMain {
                let result = audio.setMuted(muted, uid)
                /// A partial channel write can leave a mixed state, which has no
                /// Boolean readback. Undo it here while the exact UID is known.
                if result == .partial, audio.muteState(uid) == .mixed {
                    _ = audio.setMuted(!muted, uid)
                }
                return result == .complete
            }
        case (.airDrop, .string(let mode)):
            guard SystemController.airDropModes.contains(mode) else { return false }
            let wrote = await Shell.execute(
                "/usr/bin/defaults",
                ["write", "com.apple.sharingd", "DiscoverableMode", "-string", mode],
                timeout: 5
            ).success
            guard wrote else { return false }
            return reload ? await SystemPreferences.reloadSharingDaemon() : true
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
}
