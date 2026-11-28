import AppKit
import ApplicationServices

enum AutomationPermission {
    @MainActor
    static func status() -> Int32 {
        let descriptor = NSAppleEventDescriptor(bundleIdentifier: "com.apple.systemevents")
        return AEDeterminePermissionToAutomateTarget(
            descriptor.aeDesc,
            AEEventClass(typeWildCard),
            AEEventID(typeWildCard),
            false
        )
    }
}
