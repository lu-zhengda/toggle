import SwiftUI

struct PanelScrollExtent: Equatable {
    var offset: CGFloat?
    var content: CGFloat?
    var viewport: CGFloat?

    /// True when only the offset moved. A change in content or viewport size is layout, not scrolling.
    func scrolled(from old: PanelScrollExtent) -> Bool {
        guard let offset, let before = old.offset, offset.isFinite, before.isFinite,
              content == old.content, viewport == old.viewport else { return false }
        return offset != before
    }
}

/// Where the scroll thumb sits inside its track, or nil when everything fits.
struct PanelScrollThumb: Equatable {
    static let minimumLength: CGFloat = 24

    var length: CGFloat
    var position: CGFloat

    init?(_ extent: PanelScrollExtent, track: CGFloat) {
        guard let offset = extent.offset, let content = extent.content, let viewport = extent.viewport,
              offset.isFinite, content.isFinite, viewport.isFinite, track.isFinite,
              viewport > 0, content - viewport > 1, track > Self.minimumLength else { return nil }
        length = min(track, max(Self.minimumLength, track * viewport / content))
        let progress = min(max(offset / (content - viewport), 0), 1)
        position = (track - length) * progress
    }
}

struct PanelScrollExtentKey: PreferenceKey {
    static let defaultValue = PanelScrollExtent()
    static func reduce(value: inout PanelScrollExtent, nextValue: () -> PanelScrollExtent) {
        let next = nextValue()
        value.offset = next.offset ?? value.offset
        value.content = next.content ?? value.content
        value.viewport = next.viewport ?? value.viewport
    }
}

/// The panel's vertical scroll view. The system scroll bar never shows, whatever the
/// Show scroll bars setting. A thin thumb in the panel's margin shows only while the
/// content moves, so it takes no width from the controls.
struct PanelScroll<Content: View>: View {
    @ViewBuilder var content: () -> Content

    @Namespace private var space

    var body: some View {
        ScrollView {
            content()
                .background {
                    GeometryReader { geo in
                        Color.clear.preference(
                            key: PanelScrollExtentKey.self,
                            value: PanelScrollExtent(
                                offset: -geo.frame(in: .named(space)).minY,
                                content: geo.size.height
                            )
                        )
                    }
                }
        }
        .coordinateSpace(name: space)
        .scrollIndicators(.never)
        .background {
            GeometryReader { geo in
                Color.clear.preference(
                    key: PanelScrollExtentKey.self,
                    value: PanelScrollExtent(viewport: geo.size.height)
                )
            }
        }
        .overlayPreferenceValue(PanelScrollExtentKey.self, alignment: .topTrailing) { extent in
            PanelScrollIndicator(extent: extent)
        }
    }
}

private struct PanelScrollIndicator: View {
    static let width: CGFloat = 3
    static let trackInset: CGFloat = 2
    static let gutterOffset: CGFloat = 7
    static let idleDelay: Duration = .milliseconds(800)

    var extent: PanelScrollExtent

    @State private var moves = 0
    @State private var visible = false

    var body: some View {
        let track = (extent.viewport ?? 0) - Self.trackInset * 2
        let thumb = PanelScrollThumb(extent, track: track)
        Capsule()
            .fill(Color.primary.opacity(0.32))
            .frame(width: Self.width, height: thumb?.length ?? 0)
            .offset(x: Self.gutterOffset, y: Self.trackInset + (thumb?.position ?? 0))
            .opacity(visible && thumb != nil ? 1 : 0)
            .animation(.easeOut(duration: visible ? 0.12 : 0.3), value: visible)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: extent) { old, new in
                if PanelScrollThumb(new, track: (new.viewport ?? 0) - Self.trackInset * 2) == nil {
                    visible = false
                } else if new.scrolled(from: old) {
                    moves &+= 1
                }
            }
            .task(id: moves) {
                guard moves > 0 else { return }
                visible = true
                try? await Task.sleep(for: Self.idleDelay)
                guard !Task.isCancelled else { return }
                visible = false
            }
    }
}
