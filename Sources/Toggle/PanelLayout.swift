import CoreGraphics
import Foundation

struct DropdownInteraction: Equatable {
    var expandedID: ToggleID?
    private(set) var awaitsBeforeClose = 0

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

enum DropdownTiming {
    struct Sample: Equatable {
        var expandNanoseconds: UInt64
        var pickNanoseconds: UInt64
        var awaitsBeforeClose: Int
    }

    static func measure(iterations: Int = 50) -> Sample {
        var expandTotal: UInt64 = 0
        var pickTotal: UInt64 = 0
        let count = max(iterations, 1)
        for _ in 0..<count {
            var menu = DropdownInteraction()
            let expandStart = DispatchTime.now().uptimeNanoseconds
            menu.toggle(.keepAwake)
            expandTotal += DispatchTime.now().uptimeNanoseconds &- expandStart
            let pickStart = DispatchTime.now().uptimeNanoseconds
            _ = menu.closeForPick(.keepAwake)
            pickTotal += DispatchTime.now().uptimeNanoseconds &- pickStart
        }
        return Sample(
            expandNanoseconds: expandTotal / UInt64(count),
            pickNanoseconds: pickTotal / UInt64(count),
            awaitsBeforeClose: 0
        )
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
        case .appeared, .becameVisible: true
        case .hidden: false
        }
    }
}

enum PanelScrollTarget {
    static func dropdown(_ id: ToggleID) -> String {
        "dropdown-\(id.rawValue)"
    }

    /// Scroll the whole open menu, not one row, so every choice clears the strip.
    static func visible(expandedID: ToggleID?) -> String? {
        expandedID.map(dropdown)
    }
}

enum PanelChrome {
    static let stripSpacing: CGFloat = 8
    static let fallbackStripHeight: CGFloat = 44

    static func bottomInset(stripHeight: CGFloat, spacing: CGFloat = stripSpacing) -> CGFloat {
        let height = finite(stripHeight)
        let gap = finite(spacing)
        return max(height, 0) + max(gap, 0)
    }

    static func contentHeight(_ measured: CGFloat) -> CGFloat {
        max(finite(measured), 0)
    }

    /// `inset` is the resolved strip clearance. The viewport includes that zone
    /// so short panels still clear the strip, and long panels stay capped.
    static func fittedHeight(content: CGFloat, inset: CGFloat, maxHeight: CGFloat) -> CGFloat {
        let clearance = max(finite(inset), 0)
        let body = contentHeight(content) + clearance
        let limit = finite(maxHeight)
        if limit <= 0 { return max(body, clearance) }
        return min(body, max(limit, clearance))
    }

    private static func finite(_ value: CGFloat) -> CGFloat {
        value.isFinite ? value : 0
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
    static let lineLimit = 1
    static let minimumScaleFactor = 0.55
    static let rowHeight: CGFloat = 16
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
