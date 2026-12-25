import Foundation

struct FocusStatus: Equatable, Sendable {
    let isActive: Bool
    let modeIdentifier: String?
    let modeName: String?

    var toggleTarget: String? {
        guard isActive else { return "Do Not Disturb" }
        guard let modeIdentifier, let modeName, !modeName.isEmpty else { return nil }
        if modeIdentifier != FocusModeParser.defaultModeID,
           modeName.caseInsensitiveCompare("Do Not Disturb") == .orderedSame { return nil }
        return modeName
    }

    func confirmsToggle(to result: FocusStatus?) -> Bool {
        guard let result else { return false }
        if isActive { return !result.isActive }
        return result.isActive && result.modeIdentifier == FocusModeParser.defaultModeID
    }

    /// Live subtitle for the Do Not Disturb tile: omit the default mode name
    /// so the tile does not repeat its own title.
    var subtitle: String? {
        guard isActive, let modeName, !modeName.isEmpty else { return nil }
        if modeName.caseInsensitiveCompare("Do Not Disturb") == .orderedSame {
            return nil
        }
        return modeName
    }
}

/// Parses macOS Focus database files (`Assertions.json` and `ModeConfigurations.json`)
/// to report live Focus / Do Not Disturb state without requiring Accessibility.
enum FocusModeParser {
    static let defaultModeID = "com.apple.donotdisturb.mode.default"

    /// Names a mode only when every active record agrees on it. Records that
    /// conflict or lack a mode leave an active Focus with no toggle target, as do
    /// configurations that give the mode different names. A malformed record
    /// list is unreadable rather than off.
    static func parse(assertionsData: Data, modesData: Data?) -> FocusStatus? {
        guard let root = try? JSONSerialization.jsonObject(with: assertionsData) as? [String: Any],
              let entries = root["data"] as? [[String: Any]] else {
            return nil
        }
        var identifiers = Set<String>()
        var isActive = false
        var isIdentified = true
        for entry in entries {
            guard let stored = entry["storeAssertionRecords"] else { continue }
            guard let records = stored as? [[String: Any]] else { return nil }
            for record in records {
                isActive = true
                guard let details = record["assertionDetails"] as? [String: Any],
                      let identifier = details["assertionDetailsModeIdentifier"] as? String,
                      !identifier.isEmpty else {
                    isIdentified = false
                    continue
                }
                identifiers.insert(identifier)
            }
        }
        guard isIdentified, identifiers.count == 1, let identifier = identifiers.first else {
            return FocusStatus(isActive: isActive, modeIdentifier: nil, modeName: nil)
        }
        let names = modesData.map(parseModeNames)?[identifier] ?? []
        return FocusStatus(
            isActive: true,
            modeIdentifier: identifier,
            modeName: names.count > 1 ? nil : names.first ?? fallbackName(for: identifier)
        )
    }

    /// Every distinct name each mode is given, so a conflict does not depend on order.
    private static func parseModeNames(_ data: Data) -> [String: Set<String>] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]] else {
            return [:]
        }
        var result: [String: Set<String>] = [:]
        for entry in entries {
            guard let configs = entry["modeConfigurations"] as? [String: [String: Any]] else { continue }
            for (identifier, config) in configs {
                guard let mode = config["mode"] as? [String: Any],
                      let name = mode["name"] as? String,
                      !name.isEmpty else { continue }
                result[identifier, default: []].insert(name)
            }
        }
        return result
    }

    private static func fallbackName(for identifier: String) -> String? {
        if identifier == defaultModeID { return "Do Not Disturb" }
        if identifier.contains("sleep") { return "Sleep" }
        if identifier.contains("reduce-interruptions") { return "Reduce Interruptions" }
        return nil
    }
}

enum FocusMode {
    /// Pass custom names as data, and refuse ambiguous or partial matches.
    static let toggleScript = """
    on run argv
        set modeTitle to item 1 of argv
        tell application "System Events"
            tell application process "ControlCenter"
                click (first menu bar item of menu bar 1 whose description contains "Control Center")
                delay 0.4
                try
                    set focusButtons to (every button of window 1 whose description contains "Focus" or description is modeTitle)
                    if (count of focusButtons) is not 1 then error "Focus unavailable"
                    click (first item of focusButtons)
                    delay 0.4
                    set matchesForMode to (every button of window 1 whose description is modeTitle)
                    if (count of matchesForMode) is not 1 then error "Mode unavailable"
                    click (first item of matchesForMode)
                on error errorMessage number errorNumber
                    key code 53
                    error errorMessage number errorNumber
                end try
                delay 0.2
                key code 53
            end tell
        end tell
    end run
    """

    static var databaseDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/DoNotDisturb/DB", isDirectory: true)
    }

    /// Reads the live Focus state when macOS allows access to the user's Focus DB.
    /// Returns `nil` if the files are absent or unreadable so the control degrades gracefully.
    static func currentState() -> FocusStatus? {
        let dir = databaseDirectory
        let assertionsURL = dir.appendingPathComponent("Assertions.json")
        guard let assertionsData = try? Data(contentsOf: assertionsURL) else {
            return nil
        }
        let modesData = try? Data(contentsOf: dir.appendingPathComponent("ModeConfigurations.json"))
        return FocusModeParser.parse(assertionsData: assertionsData, modesData: modesData)
    }
}
