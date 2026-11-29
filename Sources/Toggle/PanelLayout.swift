import AppKit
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

struct DeferredPick: Equatable, Sendable {
    var id: ToggleID
    var optionID: String
}

enum PickQueue {
    /// Keeps every choice, in order, until the controller can accept the first one.
    static func enqueue(
        _ pick: DeferredPick,
        onto pending: [DeferredPick],
        acceptsActions: Bool
    ) -> [DeferredPick] {
        if acceptsActions, pending.isEmpty { return [] }
        return pending + [pick]
    }
}

enum PanelInteractivity {
    static func controlsBlocked(busyCount: Int) -> Bool {
        busyCount > 0
    }

    static func acceptsActions(busyCount: Int) -> Bool {
        busyCount == 0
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
    static let refreshCaption: String? = nil
    static let identifier = "toggle-panel"
}

enum ActionGate {
    static func accepts(busyCount: Int) -> Bool {
        PanelInteractivity.acceptsActions(busyCount: busyCount)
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
    static let defaultPanelWidth: CGFloat = 340
    static let panelContentPadding: CGFloat = 12
    static let cardHorizontalPadding: CGFloat = 10
    private static let nonBreakingHyphen = "\u{2011}"

    static func display(_ title: String) -> String {
        title.replacingOccurrences(of: "-", with: nonBreakingHyphen)
    }

    static func textWidth(panelWidth: CGFloat = defaultPanelWidth) -> CGFloat {
        let gridWidth = panelWidth - panelContentPadding * 2 - cardHorizontalPadding * 2
        let cellWidth = (gridWidth - columnSpacing * CGFloat(columns - 1)) / CGFloat(columns)
        return cellWidth
    }

    static func textWidth(in cellWidth: CGFloat) -> CGFloat {
        cellWidth
    }

    static func gridFont(emphasized: Bool) -> NSFont {
        let size = NSFont.preferredFont(forTextStyle: .caption2).pointSize
        return emphasized
            ? NSFont.systemFont(ofSize: size, weight: .semibold)
            : NSFont.systemFont(ofSize: size, weight: .regular)
    }

    static func laidOutLines(
        _ text: String,
        font: NSFont,
        width: CGFloat,
        lineLimit: Int
    ) -> [String] {
        let lines = lineFragments(for: text, font: font, width: width, lineLimit: lineLimit)
        return lines.map { fragment in
            fragment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .filter { !$0.isEmpty }
    }

    static func lineStarts(for text: String, font: NSFont, width: CGFloat, lineLimit: Int) -> [Int] {
        lineFragments(for: text, font: font, width: width, lineLimit: lineLimit).map(\.start)
    }

    static func layoutWidth(near labelFrame: CGRect) -> CGFloat {
        labelFrame.width - horizontalPadding * 2
    }

    static func widthShowingLines(
        _ expected: [String],
        in text: String,
        font: NSFont,
        lineLimit: Int,
        noWiderThan upper: CGFloat
    ) -> CGFloat? {
        guard upper > 1 else { return nil }
        var low: CGFloat = 1
        var high = upper
        var match: CGFloat?
        while high - low > 0.25 {
            let mid = (low + high) / 2
            let lines = laidOutLines(text, font: font, width: mid, lineLimit: lineLimit)
            if lines == expected {
                match = mid
                low = mid
            } else if lines.count < expected.count {
                high = mid
            } else {
                high = mid
            }
        }
        return match
    }

    private struct LineFragment {
        var start: Int
        var text: String
    }

    private static func lineFragments(
        for text: String,
        font: NSFont,
        width: CGFloat,
        lineLimit: Int
    ) -> [LineFragment] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.hyphenationFactor = 0
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph,
        ]
        let storage = NSTextStorage(string: text, attributes: attributes)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let lineHeight = font.ascender - font.descender + font.leading
        let height = lineHeight * CGFloat(max(lineLimit, 1))
        let container = NSTextContainer(size: CGSize(width: width, height: height))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = lineLimit
        container.lineBreakMode = .byTruncatingTail
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let glyphRange = layout.glyphRange(for: container)
        var fragments: [LineFragment] = []
        layout.enumerateLineFragments(forGlyphRange: glyphRange) { _, _, _, glyphRange, _ in
            let characterRange = layout.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            guard characterRange.length > 0 else { return }
            let piece = (text as NSString).substring(with: characterRange)
            fragments.append(LineFragment(start: characterRange.location, text: piece))
        }
        return fragments
    }

    static func wrapsOnlyAtSpaces(
        _ text: String,
        font: NSFont,
        width: CGFloat,
        lineLimit: Int
    ) -> Bool {
        let starts = lineStarts(for: text, font: font, width: width, lineLimit: lineLimit)
        let utf16 = text.utf16
        for start in starts.dropFirst() {
            guard start > 0, start <= utf16.count else { return false }
            let index = utf16.index(utf16.startIndex, offsetBy: start)
            let prior = utf16.index(before: index)
            if utf16[prior] != 32 {
                return false
            }
        }
        return true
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
