import Foundation
import IOKit.pwr_mgt

/// Only settings with an independently readable state can be restored.
enum TemporarySetting: String, Codable, Sendable {
    case darkMode, hideDesktopIcons, hiddenFiles, presentation

    var id: ToggleID {
        switch self {
        case .darkMode: .darkMode
        case .hideDesktopIcons: .hideDesktopIcons
        case .hiddenFiles: .hiddenFiles
        case .presentation: .presentation
        }
    }

    var preference: ToggleID { self == .presentation ? .hideDesktopIcons : id }

    func actionTitle(target: Bool) -> String {
        switch self {
        case .darkMode: target ? "Dark Mode" : "Light Mode"
        case .hideDesktopIcons: target ? "Hide Icons" : "Show Icons"
        case .hiddenFiles: target ? "Show Hidden Files" : "Hide Hidden Files"
        case .presentation: "Present"
        }
    }
}

struct TemporarySession: Codable, Equatable, Sendable {
    let setting: TemporarySetting
    let original: Bool
    var applied: Bool
    var end: Date
    var needsRetry = false

    var id: ToggleID { setting.id }
    var shouldRestore: Bool { original != applied }

    init(setting: TemporarySetting, original: Bool, end: Date) {
        self.setting = setting
        self.original = original
        self.applied = setting == .presentation || !original
        self.end = end
    }

    static let storageKey = "temporaryChanges.v1"
}

enum SessionMenu {
    static let durations = [15, 30, 60, 120]
    static let tomorrow = "tomorrow"
    static let stop = "stop"
    static let keep = "keep"

    static func deadline(for choice: String, now: Date, calendar: Calendar = .current) -> Date? {
        if choice == tomorrow {
            guard let next = calendar.date(byAdding: .day, value: 1, to: now) else { return nil }
            return calendar.date(bySettingHour: 8, minute: 0, second: 0, of: next)
        }
        guard let minutes = Int(choice), durations.contains(minutes) else { return nil }
        return now.addingTimeInterval(TimeInterval(minutes * 60))
    }

    static func options(setting: TemporarySetting, active: TemporarySession?, current: Bool) -> [DropdownOption] {
        let target = active?.applied ?? !current
        let action = setting.actionTitle(target: target)
        var items: [DropdownOption] = []
        if active?.needsRetry != true {
            items = durations.map {
                let duration = KeepAwakeDuration.name(for: $0)
                return DropdownOption(id: String($0), title: "\(action) for \(duration)", isSelected: false)
            }
            if setting != .presentation {
                items.append(DropdownOption(id: tomorrow, title: "\(action) until 8 AM tomorrow", isSelected: false))
            }
        }
        if let active {
            let title = active.needsRetry ? "Retry Restore" : (setting == .presentation ? "End Presentation" : "Restore Now")
            items.append(DropdownOption(id: stop, title: title, isSelected: false, isAction: true))
            if setting != .presentation || active.needsRetry {
                items.append(DropdownOption(id: keep, title: "Keep Current Setting", isSelected: false))
            }
        }
        return items
    }
}

/// Presentation uses its own system and display assertions. The regular
/// Keep Awake mode, selected duration and deadline remain untouched.
final class PowerAssertion {
    private let ids: [IOPMAssertionID]

    init?(types: [String]) {
        var acquired: [IOPMAssertionID] = []
        for type in types {
            var id: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(
                type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Toggle Presentation" as CFString, &id
            )
            guard result == kIOReturnSuccess else {
                for held in acquired { IOPMAssertionRelease(held) }
                return nil
            }
            acquired.append(id)
        }
        ids = acquired
    }

    deinit {
        for held in ids { IOPMAssertionRelease(held) }
    }
}

/// Finder values use the same polarity as the controller. The desktop
/// preference is inverted at the system boundary, in both directions.
struct SessionEffects: Sendable {
    var read: @Sendable (ToggleID) async -> Bool?
    var write: @Sendable (ToggleID, Bool) async -> Bool
    var power: @MainActor @Sendable () -> PowerAssertion? = {
        PowerAssertion(types: KeepAwakeMode.both.assertionTypes)
    }

    static let live = SessionEffects(
        read: { id in
            if id == .darkMode {
                let result = await Shell.execute("/usr/bin/osascript", [
                    "-e", "tell application \"System Events\" to get dark mode of appearance preferences",
                ], timeout: 10)
                guard result.success else { return nil }
                return Bool(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            }
            guard let key = finderKey(id) else { return nil }
            let result = await Shell.execute("/usr/bin/defaults", ["read", "com.apple.finder", key], timeout: 5)
            return preferenceValue(id, from: result)
        },
        write: { id, value in
            if id == .darkMode {
                let script = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(value)"
                return await Shell.execute("/usr/bin/osascript", ["-e", script], timeout: 15).success
            }
            guard let key = finderKey(id) else { return false }
            let raw = value != (id == .hideDesktopIcons)
            let result = await Shell.execute("/usr/bin/defaults", [
                "write", "com.apple.finder", key, "-bool", raw ? "true" : "false",
            ], timeout: 5)
            guard result.success else { return false }
            return await Shell.execute("/usr/bin/killall", ["Finder"], timeout: 5).success
        }
    )

    /// Background refresh must not request Automation permission.
    static func probe(_ id: ToggleID) -> RefreshFinding {
        let result: CommandResult
        if id == .darkMode {
            result = Shell.readDefaults("-g", "AppleInterfaceStyle")
        } else if let key = finderKey(id) {
            result = Shell.readDefaults("com.apple.finder", key)
        } else {
            return .unreadable
        }
        guard let value = preferenceValue(id, from: result) else { return .unreadable }
        switch id {
        case .darkMode: return .darkMode(value)
        case .hiddenFiles: return .hiddenFiles(value)
        case .hideDesktopIcons: return .desktopIconsVisible(!value)
        default: return .unreadable
        }
    }

    static func preferenceValue(_ id: ToggleID, from result: CommandResult) -> Bool? {
        guard id == .darkMode || finderKey(id) != nil else { return nil }
        guard result.success else {
            if !result.timedOut, result.launchError == nil, result.terminationStatus == 1,
               result.stderr.contains("does not exist") { return false }
            return nil
        }
        let raw = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if id == .darkMode {
            guard raw == "dark" || raw == "light" else { return nil }
            return raw == "dark"
        }
        guard ["true", "false", "yes", "no", "1", "0"].contains(raw) else { return nil }
        return SystemParsing.bool(fromDefaultsOutput: raw) != (id == .hideDesktopIcons)
    }

    private static func finderKey(_ id: ToggleID) -> String? {
        switch id {
        case .hideDesktopIcons: "CreateDesktop"
        case .hiddenFiles: "AppleShowAllFiles"
        default: nil
        }
    }
}
