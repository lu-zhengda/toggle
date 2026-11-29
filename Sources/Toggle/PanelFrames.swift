import SwiftUI

enum PanelFrameSpace {
    static let name = "togglePanel"
}

final class PanelFrameStore {
    private(set) var frames: [String: CGRect] = [:]
    private(set) var root: CGRect?

    func update(_ id: String, _ frame: CGRect) {
        guard frame.width > 1, frame.height > 1 else { return }
        frames[id] = frame
    }

    func updateRoot(_ frame: CGRect) {
        guard frame.width > 1, frame.height > 1 else { return }
        root = frame
    }

    func localFrames() -> [String: CGRect] {
        let origin = root?.origin ?? .zero
        return frames.mapValues { frame in
            CGRect(
                x: frame.minX - origin.x,
                y: frame.minY - origin.y,
                width: frame.width,
                height: frame.height
            )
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

    static func label(_ id: ToggleID) -> String { "label-\(id.rawValue)" }

    static func plate(_ id: ToggleID) -> String { "plate-\(id.rawValue)" }

    static let viewSwitch = "view-switch"

    static func mode(_ mode: PanelViewMode) -> String { "mode-\(mode.rawValue)" }
}

extension View {
    @ViewBuilder
    func reportPanelFrame(_ id: String, to store: PanelFrameStore?) -> some View {
        if let store {
            background { PanelFrameReader(id: id, store: store) }
        } else {
            self
        }
    }

    @ViewBuilder
    func reportPanelRoot(to store: PanelFrameStore?) -> some View {
        if let store {
            background { PanelRootReader(store: store) }
        } else {
            self
        }
    }
}

private struct PanelFrameReader: View {
    var id: String
    var store: PanelFrameStore

    var body: some View {
        GeometryReader { proxy in
            PanelFrameCommit(id: id, frame: proxy.frame(in: .global), store: store)
        }
        .allowsHitTesting(false)
    }
}

private struct PanelRootReader: View {
    var store: PanelFrameStore

    var body: some View {
        GeometryReader { proxy in
            PanelRootCommit(frame: proxy.frame(in: .global), store: store)
        }
        .allowsHitTesting(false)
    }
}

private struct PanelFrameCommit: View {
    var id: String
    var frame: CGRect
    var store: PanelFrameStore

    var body: some View {
        let _ = store.update(id, frame)
        return Color.clear.allowsHitTesting(false)
    }
}

private struct PanelRootCommit: View {
    var frame: CGRect
    var store: PanelFrameStore

    var body: some View {
        let _ = store.updateRoot(frame)
        return Color.clear.allowsHitTesting(false)
    }
}
