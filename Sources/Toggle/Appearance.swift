import Foundation

/// Instant appearance bridge backed by SkyLight when available, falling back to
/// CFPreferences for reads and System Events AppleScript for writes.
enum Appearance {
    private typealias GetThemeFn = @convention(c) () -> Bool
    private typealias SetThemeFn = @convention(c) (Bool) -> Void

    nonisolated(unsafe) private static let handle = dlopen(
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
        RTLD_LAZY | RTLD_LOCAL
    )

    private static let getThemeFn: GetThemeFn? = {
        guard let handle,
              let symbol = dlsym(handle, "SLSGetAppearanceThemeLegacy") else { return nil }
        return unsafeBitCast(symbol, to: GetThemeFn.self)
    }()

    private static let setThemeFn: SetThemeFn? = {
        guard let handle,
              let symbol = dlsym(handle, "SLSSetAppearanceThemeLegacy") else { return nil }
        return unsafeBitCast(symbol, to: SetThemeFn.self)
    }()

    private static let queue = DispatchQueue(label: "toggle.appearance")

    static var hasNativeWrite: Bool { setThemeFn != nil && getThemeFn != nil }

    static func isDark() -> Bool {
        queue.sync {
            if let getThemeFn {
                return getThemeFn()
            }
            return SystemPreferences.readDarkMode()
        }
    }

    @discardableResult
    static func setDark(_ dark: Bool) -> Bool {
        queue.sync {
            guard let setThemeFn, let getThemeFn else { return false }
            setThemeFn(dark)
            for _ in 0..<15 {
                if getThemeFn() == dark { return true }
                Thread.sleep(forTimeInterval: 0.02)
            }
            return getThemeFn() == dark
        }
    }
}

/// Fast, in-process preference reads via CFPreferences that do not depend on
/// `defaults read` stderr wording across macOS releases.
enum SystemPreferences {
    static func readDarkMode() -> Bool {
        guard let value = CFPreferencesCopyAppValue(
            "AppleInterfaceStyle" as CFString,
            kCFPreferencesAnyApplication
        ) as? String else { return false }
        return value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "dark"
    }

    static func readBool(domain: String?, key: String, defaultValue: Bool = false) -> Bool? {
        let appID: CFString = domain.map { $0 as CFString } ?? kCFPreferencesAnyApplication
        let raw = CFPreferencesCopyAppValue(key as CFString, appID)
        return SystemParsing.boolPreference(raw, defaultValue: defaultValue)
    }

    static func readAirDrop(domain: String = "com.apple.sharingd") -> String? {
        let appID = domain as CFString
        guard CFPreferencesAppSynchronize(appID) else { return nil }
        guard let raw = CFPreferencesCopyAppValue("DiscoverableMode" as CFString, appID) else { return "Off" }
        guard let mode = raw as? String, SystemController.airDropModes.contains(mode) else { return nil }
        return mode
    }

    /// Only a completed lookup with no matches proves a restart is unnecessary.
    static func processAbsent(_ check: CommandResult) -> Bool {
        check.terminationStatus == 1 && check.launchError == nil && !check.timedOut
    }

    /// Restarts a user-owned process only when it is running. Returning `true`
    /// when Finder is closed avoids false failures after `defaults write`.
    static func reloadProcessIfRunning(_ name: String) async -> Bool {
        let check = await Shell.execute("/usr/bin/pgrep", ["-x", name], timeout: 5)
        guard check.success else { return processAbsent(check) }
        return await Shell.execute("/usr/bin/killall", [name], timeout: 5).success
    }

    /// Restarts only macOS's own `/usr/libexec/sharingd`, leaving any simulator
    /// daemons untouched.
    static func reloadSharingDaemon() async -> Bool {
        let uid = String(getuid())
        let check = await Shell.execute(
            "/usr/bin/pgrep",
            ["-u", uid, "-f", "^/usr/libexec/sharingd$"],
            timeout: 5
        )
        guard check.success else { return processAbsent(check) }
        return await Shell.execute(
            "/usr/bin/pkill",
            ["-u", uid, "-f", "^/usr/libexec/sharingd$"],
            timeout: 5
        ).success
    }
}
