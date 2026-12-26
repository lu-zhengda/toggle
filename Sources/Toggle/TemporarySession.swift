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
    var reloadPending: Bool?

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

struct PowerAssertionClient {
    var acquire: (String, String) -> IOPMAssertionID?
    var release: (IOPMAssertionID) -> Void

    static var live: PowerAssertionClient {
        PowerAssertionClient(
            acquire: { type, reason in
                var id: IOPMAssertionID = 0
                let result = IOPMAssertionCreateWithName(
                    type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id
                )
                return result == kIOReturnSuccess ? id : nil
            },
            release: { IOPMAssertionRelease($0) }
        )
    }
}

/// Owns one independent set of assertions. A mode that requests both
/// system and display sleep prevention cannot succeed with only one.
final class PowerAssertion {
    private let ids: [IOPMAssertionID]
    private let release: (IOPMAssertionID) -> Void

    init?(types: [String], reason: String = "Toggle Presentation", client: PowerAssertionClient = .live) {
        var acquired: [IOPMAssertionID] = []
        for type in types {
            guard let id = client.acquire(type, reason) else {
                acquired.forEach(client.release)
                return nil
            }
            acquired.append(id)
        }
        ids = acquired
        release = client.release
    }

    deinit { ids.forEach(release) }
}

/// Finder values use the same polarity as the controller. The desktop
/// preference is inverted at the system boundary, in both directions.
struct SessionEffects: Sendable {
    var read: @Sendable (ToggleID) async -> Bool?
    var write: @Sendable (ToggleID, Bool) async -> Bool
    var power: @MainActor @Sendable () -> PowerAssertion? = {
        PowerAssertion(types: KeepAwakeMode.both.assertionTypes)
    }

    var reloadFinder: @Sendable () async -> Bool = { true }

    func apply(_ id: ToggleID, _ value: Bool) async -> Bool {
        guard await write(id, value) else { return false }
        return id == .darkMode ? true : await reloadFinder()
    }

    static let live = SessionEffects(
        read: { id in
            if id == .darkMode { return Appearance.isDark() }
            return finderValue(id)
        },
        write: { id, value in
            if id == .darkMode {
                if Appearance.hasNativeWrite, Appearance.setDark(value) {
                    return true
                }
                let script = "tell application \"System Events\" to tell appearance preferences to set dark mode to \(value)"
                return await Shell.execute("/usr/bin/osascript", ["-e", script], timeout: 15).success
            }
            guard let key = finderKey(id) else { return false }
            let raw = value != (id == .hideDesktopIcons)
            let result = await Shell.execute("/usr/bin/defaults", [
                "write", "com.apple.finder", key, "-bool", raw ? "true" : "false",
            ], timeout: 5)
            return result.success
        },
        reloadFinder: {
            await SystemPreferences.reloadProcessIfRunning("Finder")
        }
    )

    /// Background refresh must not request Automation permission.
    static func probe(_ id: ToggleID) -> RefreshFinding {
        switch id {
        case .darkMode:
            return .darkMode(Appearance.isDark())
        case .hiddenFiles:
            return finderValue(id).map(RefreshFinding.hiddenFiles) ?? .unreadable
        case .hideDesktopIcons:
            return finderValue(id).map { .desktopIconsVisible(!$0) } ?? .unreadable
        default:
            return .unreadable
        }
    }

    static func finderValue(_ id: ToggleID, domain: String = "com.apple.finder") -> Bool? {
        guard let key = finderKey(id),
              let raw = SystemPreferences.readBool(domain: domain, key: key, defaultValue: id == .hideDesktopIcons)
        else { return nil }
        return raw != (id == .hideDesktopIcons)
    }

    private static func finderKey(_ id: ToggleID) -> String? {
        switch id {
        case .hideDesktopIcons: "CreateDesktop"
        case .hiddenFiles: "AppleShowAllFiles"
        default: nil
        }
    }
}
