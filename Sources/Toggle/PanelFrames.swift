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

extension View {
    @ViewBuilder
    func reportPanelFrame(_ id: String, to store: PanelFrameStore?) -> some View {
        if let store {
            background {
                PanelFrameReader(id: id, store: store)
            }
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
            let frame = proxy.frame(in: .named(PanelFrameSpace.name))
            Color.clear
                .allowsHitTesting(false)
                .background(PanelFrameWrite(id: id, frame: frame, store: store))
        }
        .allowsHitTesting(false)
    }
}

private struct PanelFrameWrite: View {
    var id: String
    var frame: CGRect
    var store: PanelFrameStore

    var body: some View {
        let _ = store.update(id, frame)
        return Color.clear.allowsHitTesting(false)
    }
}
