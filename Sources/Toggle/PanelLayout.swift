import CoreGraphics
import Foundation

struct DropdownInteraction: Equatable {
    var expandedID: ToggleID?

    mutating func toggle(_ id: ToggleID) {
        expandedID = expandedID == id ? nil : id
    }

    /// Closes on this call, before the caller starts any asynchronous work.
    mutating func closeForPick(_ id: ToggleID) -> Bool {
        guard expandedID == id else { return false }
        expandedID = nil
        return true
    }
}

struct PanelMeasurement: Equatable {
    var height: CGFloat = 1

    mutating func replace(with measured: CGFloat) {
        guard measured.isFinite, measured > 1 else { return }
        height = measured
    }

    func viewport(maxHeight: CGFloat) -> CGFloat {
        guard maxHeight.isFinite, maxHeight > 0 else { return height }
        return min(height, maxHeight)
    }
}

enum PanelVisibility: Equatable {
    case appeared
    case becameVisible
    case hidden
}

enum PanelRefreshPolicy {
    static func shouldRefresh(_ event: PanelVisibility, isInteractive: Bool) -> Bool {
        guard isInteractive else { return false }
        switch event {
        case .appeared, .becameVisible: return true
        case .hidden: return false
        }
    }
}

enum PanelScrollTarget {
    static func row(_ id: ToggleID) -> String {
        "row-\(id.rawValue)"
    }

    static func option(_ id: ToggleID, index: Int) -> String {
        "option-\(id.rawValue)-\(index)"
    }

    static func sectionRow(_ section: ToggleSection, index: Int) -> String {
        "section-\(section.rawValue)-\(index)"
    }

    /// The open choice, or the focused row, so keyboard movement stays on screen.
    static func visible(expandedID: ToggleID?, highlight: Int, focused: PanelTarget?) -> String? {
        if let expandedID {
            return option(expandedID, index: max(highlight, 0))
        }
        switch focused {
        case .tile(let id):
            return row(id)
        case .section(let section, let index):
            return sectionRow(section, index: index)
        case nil:
            return nil
        }
    }
}

enum RowSwitch {
    /// A quiet refresh leaves the switch usable. Another in-flight action, or an
    /// unavailable toggle, disables the live control. A preview does not gray it.
    static func showsDisabled(isInteractive: Bool, blocked: Bool, available: Bool) -> Bool {
        isInteractive && (blocked || !available)
    }

    static func acceptsHit(isInteractive: Bool, blocked: Bool, available: Bool) -> Bool {
        isInteractive && !blocked && available
    }
}

enum PanelChrome {
    static let identifier = "toggle-panel"
}

enum ActionGate {
    /// Only serialize edits that could invalidate one another's reads or
    /// restart a service another edit is using.
    static func accepts(_ key: String, while busy: Set<String>) -> Bool {
        guard !busy.isEmpty else { return true }
        return !busy.contains { resource(for: $0) == resource(for: key) }
    }

    private static func resource(for key: String) -> String {
        switch key {
        case "audio", "mute", "audioInput", "micMute", "airPods", "bluetooth": "sound"
        case "desktopIcons", "hiddenFiles", "fileExtensions", "presentation", "eject", "emptyTrash": "finder"
        case "wifi", "airDrop": "sharing"
        default: key
        }
    }
}

extension ToggleID {
    var actionKey: String {
        switch self {
        case .hideDesktopIcons: "desktopIcons"
        case .lowPowerMode: "lowPower"
        case .dockAutohide: "dock"
        case .ejectAllDisks: "eject"
        default: rawValue
        }
    }

    static func control(for key: String) -> ToggleID? {
        switch key {
        case "audio": .mute
        case "audioInput": .micMute
        default: allCases.first { $0.actionKey == key }
        }
    }
}

enum PanelPreviewLayout {
    static func scale(natural: CGSize, available: CGSize) -> CGFloat {
        guard natural.width.isFinite, natural.height.isFinite,
              available.width.isFinite, available.height.isFinite,
              natural.width > 0, natural.height > 0,
              available.width > 0, available.height > 0 else {
            return 1
        }
        let fit = min(available.width / natural.width, available.height / natural.height)
        return min(max(fit, 0.01), 1)
    }
}

enum GridTileLabel {
    static let lineLimit = 2
    static let minimumGap: CGFloat = 6
    static let columnSpacing: CGFloat = 2
    static let horizontalPadding: CGFloat = 3
    static let rowHeight: CGFloat = 28
    static let columns = 4
    static let defaultPanelWidth: CGFloat = 356
    static let panelContentPadding: CGFloat = 12
    static let cardHorizontalPadding: CGFloat = 4
    private static let nonBreakingHyphen = "\u{2011}"

    static func display(_ title: String) -> String {
        title.replacingOccurrences(of: "-", with: nonBreakingHyphen)
    }
}

enum ChevronMark {
    static let symbol = "chevron.down"
    static let pointSize: CGFloat = 13
    static let hitSide: CGFloat = 28
    static let trailingGap: CGFloat = 2

    static func menuRotation(isOpen: Bool) -> Double {
        isOpen ? 180 : 0
    }

    static func disclosureRotation(isOpen: Bool) -> Double {
        isOpen ? 0 : -90
    }
}

enum AutomationAccess: Equatable, Sendable {
    case allowed
    case needsApproval

    var title: String {
        switch self {
        case .allowed: "Allowed"
        case .needsApproval: "Needs approval"
        }
    }

    static let allowedStatus: Int32 = 0
    /// `errAEEventNotPermitted`
    static let notPermittedStatus: Int32 = -1743
    /// `errAEEventWouldRequireUserConsent`
    static let consentRequiredStatus: Int32 = -1744

    static func from(status: Int32) -> AutomationAccess {
        status == allowedStatus ? .allowed : .needsApproval
    }
}
