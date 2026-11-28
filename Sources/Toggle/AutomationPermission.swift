import AppKit
import ApplicationServices

enum AutomationPermission {
    static let bundleIdentifiers = ["com.apple.systemevents", "com.apple.finder"]

    /// The first denial wins. Allowed only when every target is allowed.
    static func resolve(_ statuses: [Int32]) -> Int32 {
        statuses.first { $0 != AutomationAccess.allowedStatus } ?? AutomationAccess.allowedStatus
    }

    @MainActor
    static func status() -> Int32 {
        resolve(bundleIdentifiers.map(status(for:)))
    }

    @MainActor
    private static func status(for bundleIdentifier: String) -> Int32 {
        let descriptor = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
        return AEDeterminePermissionToAutomateTarget(
            descriptor.aeDesc,
            AEEventClass(typeWildCard),
            AEEventID(typeWildCard),
            false
        )
    }
}
