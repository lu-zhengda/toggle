import AppKit
import SwiftUI

struct GridPanel: View {
    @ObservedObject var controller: SystemController
    @ObservedObject var panel: TogglePanelModel
    var runs: [ToggleRun]
    var isInteractive: Bool
    var a11yFocus: AccessibilityFocusState<PanelTarget?>.Binding
    var frameStore: PanelFrameStore? = nil

    var focused: PanelTarget?
    var onActivate: (ToggleID) -> Void = { _ in }
    var onOpen: (ToggleID) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 2) {
            ForEach(Array(runs.enumerated()), id: \.element.id) { index, run in
                sectionCard(run, index: index, occurrence: occurrence(at: index))
            }
        }
    }

    private func occurrence(at index: Int) -> Int {
        let section = runs[index].section
        return runs.prefix(index).filter { $0.section == section }.count
    }

    private func sectionCard(_ run: ToggleRun, index: Int, occurrence: Int) -> some View {
        let collapsed = panel.state.collapsed.contains(run.section)
        return VStack(alignment: .leading, spacing: 2) {
            sectionHeader(run, collapsed: collapsed, occurrence: occurrence)
            if !collapsed {
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: GridTileLabel.columnSpacing),
                        count: min(run.ids.count, GridTileLabel.columns)
                    ),
                    spacing: 4
                ) {
                    ForEach(run.ids) { id in
                        tile(id)
                    }
                }
            }
        }
        .padding(.horizontal, GridTileLabel.cardHorizontalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .reportPanelFrame(PanelFrameID.card(index), to: frameStore)
    }

    private func sectionHeader(_ run: ToggleRun, collapsed: Bool, occurrence: Int) -> some View {
        let target = PanelHoverTarget.section(run.section, occurrence)
        return VStack(spacing: 0) {
            headerButton(run, collapsed: collapsed, occurrence: occurrence, target: target)
        }
        .reportPanelFrame(PanelFrameID.header(run.section, occurrence), to: frameStore)
    }

    private func headerButton(
        _ run: ToggleRun,
        collapsed: Bool,
        occurrence: Int,
        target: PanelHoverTarget
    ) -> some View {
        Button {
            guard isInteractive else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                panel.toggleCollapsed(run.section)
            }
        } label: {
            HStack(spacing: 8) {
                Text(run.section.title.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .reportPanelFrame(PanelFrameID.headerTitle(run.section, occurrence), to: frameStore)
                Spacer(minLength: 4)
                if collapsed {
                    HStack(spacing: 8) {
                        ForEach(run.ids) { id in
                            let on = ToggleActions.isOn(id, controller: controller) == true
                            ToggleGlyph(symbol: id.symbol(isOn: on), size: 12)
                                .foregroundStyle(on ? AnyShapeStyle(id.activeTint) : AnyShapeStyle(.secondary))
                                .accessibilityHidden(true)
                        }
                    }
                    .reportPanelFrame(PanelFrameID.headerIcons(run.section, occurrence), to: frameStore)
                }
                QuietChevron(isOpen: !collapsed, pointsUpWhenOpen: false, includesHitArea: false, emphasized: panel.hovered == target)
                .accessibilityHidden(true)
                .reportPanelFrame(PanelFrameID.chevron(run.section, occurrence), to: frameStore)
            }
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(FlatHeaderStyle())
        .panelFocus(focused == .section(run.section, occurrence))
        .modifier(PanelHoverTrack(target: target, panel: panel))
        .accessibilityIdentifier("section-header-\(run.section.rawValue)-\(occurrence)")
        .accessibilityLabel(run.section.title)
        .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
        .accessibilityHint("Shows or hides the section")
        .accessibilityFocused(a11yFocus, equals: .section(run.section, occurrence))
        .id(PanelScrollTarget.sectionRow(run.section, index: occurrence))
        .focusEffectDisabled()
    }

    private func tile(_ id: ToggleID) -> some View {
        GridTile(
            id: id, controller: controller, panel: panel,
            isInteractive: isInteractive,
            a11yFocus: a11yFocus, frameStore: frameStore,
            focused: focused == .tile(id),
            onActivate: onActivate, onOpen: onOpen
        )
    }
}

struct TileHighlightStyle: ButtonStyle {
    var hovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if configuration.isPressed || hovered {
                    HoverPlate(pressed: configuration.isPressed)
                }
            }
            .focusEffectDisabled()
    }
}

enum IconPlate {
    static let offOpacity = 0.09
}

enum HoverPlateMetrics {
    static let opacity = 0.08
    static let pressedOpacity = 0.12
    static let cornerRadius: CGFloat = 12
}

struct HoverPlate: View {
    var pressed: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: HoverPlateMetrics.cornerRadius, style: .continuous)
            .fill(Color.primary.opacity(pressed ? HoverPlateMetrics.pressedOpacity : HoverPlateMetrics.opacity))
    }
}

struct PanelHoverTrack: ViewModifier {
    var target: PanelHoverTarget
    var panel: TogglePanelModel

    func body(content: Content) -> some View {
        content.onContinuousHover { phase in
            switch phase {
            case .active:
                panel.pointerMoved(over: target, at: NSEvent.mouseLocation)
            case .ended:
                panel.pointerEnded(target)
            }
        }
    }
}

private struct FlatHeaderStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.panelHeaderPressed, configuration.isPressed)
            .focusEffectDisabled()
    }
}
