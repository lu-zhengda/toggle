import SwiftUI

enum PanelFrameSpace {
    static let name = "togglePanel"
}

final class PanelFrameStore {
    private(set) var frames: [String: CGRect] = [:]

    func update(_ id: String, _ frame: CGRect) {
        guard frame.width > 1, frame.height > 1 else { return }
        frames[id] = frame
    }

    func replace(_ frames: [String: CGRect]) {
        for (id, frame) in frames {
            update(id, frame)
        }
    }
}

enum PanelFrameID {
    static func card(_ index: Int) -> String { "card-\(index)" }

    static func header(_ section: ToggleSection, _ occurrence: Int) -> String {
        "header-\(section.rawValue)-\(occurrence)"
    }

    static func headerTitle(_ section: ToggleSection, _ occurrence: Int) -> String {
        "header-title-\(section.rawValue)-\(occurrence)"
    }

    static func chevron(_ section: ToggleSection, _ occurrence: Int) -> String {
        "chevron-\(section.rawValue)-\(occurrence)"
    }

    static func headerIcons(_ section: ToggleSection, _ occurrence: Int) -> String {
        "header-icons-\(section.rawValue)-\(occurrence)"
    }

    static func cell(_ id: ToggleID) -> String { "cell-\(id.rawValue)" }
}

private struct PanelFrameKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] { [:] }

    static func reduce(
        value: inout [String: Anchor<CGRect>],
        nextValue: () -> [String: Anchor<CGRect>]
    ) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    @ViewBuilder
    func reportPanelFrame(_ id: String, to store: PanelFrameStore?) -> some View {
        if store == nil {
            self
        } else {
            anchorPreference(key: PanelFrameKey.self, value: .bounds) { [id: $0] }
        }
    }

    func resolvePanelFrames(into store: PanelFrameStore?) -> some View {
        overlayPreferenceValue(PanelFrameKey.self) { anchors in
            GeometryReader { proxy in
                let frames = anchors.mapValues { proxy[$0] }
                PanelFrameCommit(frames: frames, store: store)
            }
        }
    }
}

private struct PanelFrameCommit: View {
    var frames: [String: CGRect]
    var store: PanelFrameStore?

    var body: some View {
        let _ = store?.replace(frames)
        return Color.clear.allowsHitTesting(false)
    }
}
