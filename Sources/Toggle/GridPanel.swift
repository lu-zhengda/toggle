import AppKit
import SwiftUI

struct GridPanel: View {
    @ObservedObject var controller: SystemController
    @ObservedObject var panel: TogglePanelModel
    var runs: [ToggleRun]
    var isInteractive: Bool
    var blocked: Bool
    var a11yFocus: AccessibilityFocusState<PanelTarget?>.Binding
    var frameStore: PanelFrameStore? = nil

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 8) {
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
        return VStack(alignment: .leading, spacing: 8) {
            sectionHeader(run, collapsed: collapsed, occurrence: occurrence)
            if !collapsed {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 4),
                    spacing: 4
                ) {
                    ForEach(run.ids) { id in
                        tile(id)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { PanelCardBackground(cornerRadius: 20) }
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
            panel.toggleCollapsed(run.section)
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
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(FlatHeaderStyle())
        .modifier(PanelHoverTrack(target: target, panel: panel))
        .accessibilityLabel(run.section.title)
        .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
        .accessibilityHint("Shows or hides the section")
        .accessibilityFocused(a11yFocus, equals: .section(run.section, occurrence))
        .id(PanelScrollTarget.sectionRow(run.section, index: occurrence))
        .focusEffectDisabled()
    }

    private func tile(_ id: ToggleID) -> some View {
        let on = ToggleActions.isOn(id, controller: controller) == true
        let enabled = controller.toggleAvailability.isEnabled(id)
        let lit = on && !id.isMomentary
        let target = PanelHoverTarget.tile(id)
        return VStack(spacing: 0) {
            tileButton(id, on: on, enabled: enabled, lit: lit, target: target)
        }
        .reportPanelFrame(PanelFrameID.cell(id), to: frameStore)
    }

    private func tileButton(
        _ id: ToggleID,
        on: Bool,
        enabled: Bool,
        lit: Bool,
        target: PanelHoverTarget
    ) -> some View {
        Button {
            guard isInteractive, enabled, !blocked else { return }
            ToggleActions.trigger(id, controller: controller)
        } label: {
            VStack(spacing: 4) {
                ToggleGlyph(symbol: id.symbol(isOn: lit), size: 14)
                    .foregroundStyle(lit ? Color.white : Color.primary)
                    .frame(width: 38, height: 38)
                    .background {
                        Circle().fill(
                            lit
                                ? AnyShapeStyle(id.activeTint.gradient)
                                : AnyShapeStyle(Color.primary.opacity(0.09))
                        )
                    }
                    .overlay {
                        if contrast == .increased {
                            Circle().strokeBorder(
                                lit ? id.activeTint : Color.primary.opacity(0.55),
                                lineWidth: lit ? 2 : 1
                            )
                        }
                    }
                    .accessibilityHidden(true)
                Text(id.gridTitle)
                    .font(.caption2.weight(lit ? .semibold : .regular))
                    .multilineTextAlignment(.center)
                    .lineLimit(GridTileLabel.lineLimit)
                    .minimumScaleFactor(GridTileLabel.minimumScaleFactor)
                    .allowsTightening(true)
                    .frame(maxWidth: .infinity, minHeight: GridTileLabel.rowHeight, alignment: .center)
                    .foregroundStyle(.primary)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassHighlightStyle(hovered: panel.hovered == target))
        .modifier(PanelHoverTrack(target: target, panel: panel))
        .disabled(isInteractive && (blocked || !enabled))
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(id.title)
        .accessibilityValue(ToggleActions.accessibilityValue(id, controller: controller))
        .accessibilityHint(ToggleActions.accessibilityHint(id))
        .accessibilityAddTraits(lit ? .isSelected : [])
        .id(PanelScrollTarget.row(id))
        .accessibilityFocused(a11yFocus, equals: .tile(id))
        .focusEffectDisabled()
    }
}

struct GlassHighlightStyle: ButtonStyle {
    var hovered: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if configuration.isPressed || hovered {
                    highlight(pressed: configuration.isPressed)
                }
            }
            .focusEffectDisabled()
    }

    @ViewBuilder
    private func highlight(pressed: Bool) -> some View {
        if pressed {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.14))
        } else {
            HoverGlassTint()
        }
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

private struct HoverGlassTint: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        glass(in: shape)
    }

    @ViewBuilder
    private func glass(in shape: RoundedRectangle) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            shape.fill(Color.clear).glassEffect(.clear.interactive(), in: shape)
        } else {
            shape.fill(Color.white.opacity(0.05))
        }
        #else
        shape.fill(Color.white.opacity(0.05))
        #endif
    }
}
