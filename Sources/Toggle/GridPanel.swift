import SwiftUI

struct GridPanel: View {
    @ObservedObject var controller: SystemController
    @ObservedObject var panel: TogglePanelModel
    var runs: [ToggleRun]
    var isInteractive: Bool
    var blocked: Bool
    var a11yFocus: AccessibilityFocusState<PanelTarget?>.Binding

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        AdaptiveGlassContainer(spacing: 8) {
            VStack(spacing: 8) {
                ForEach(Array(runs.enumerated()), id: \.element.id) { index, run in
                    sectionCard(run, occurrence: occurrence(at: index))
                }
            }
        }
    }

    private func occurrence(at index: Int) -> Int {
        let section = runs[index].section
        return runs.prefix(index).filter { $0.section == section }.count
    }

    private func sectionCard(_ run: ToggleRun, occurrence: Int) -> some View {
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
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func sectionHeader(_ run: ToggleRun, collapsed: Bool, occurrence: Int) -> some View {
        Button {
            guard isInteractive else { return }
            panel.toggleCollapsed(run.section)
        } label: {
            HStack(spacing: 8) {
                Text(run.section.title.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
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
                }
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlassHighlightStyle())
        .help(run.section.title)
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
        return Button {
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
        .buttonStyle(GlassHighlightStyle())
        .disabled(isInteractive && (blocked || !enabled))
        .opacity(enabled ? 1 : 0.4)
        .help(ToggleActions.help(id, controller: controller))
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
    func makeBody(configuration: Configuration) -> some View {
        GlassHighlightLabel(configuration: configuration)
    }
}

private struct GlassHighlightLabel: View {
    var configuration: ButtonStyleConfiguration
    @State private var hovering = false

    var body: some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : (hovering ? 0.07 : 0)))
            }
            .onHover { hovering = $0 }
            .focusEffectDisabled()
    }
}
