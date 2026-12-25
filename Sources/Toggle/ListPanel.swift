import SwiftUI

struct ListPanel: View {
    @ObservedObject var controller: SystemController
    @ObservedObject var panel: TogglePanelModel
    var runs: [ToggleRun]
    var isInteractive: Bool
    var expandedID: ToggleID?
    var highlight: Int
    var a11yFocus: AccessibilityFocusState<PanelTarget?>.Binding
    var onToggleExpand: (ToggleID) -> Void
    var onPick: (ToggleID, DropdownOption) -> Void
    var frameStore: PanelFrameStore? = nil
    var focused: PanelTarget?
    var onActivate: (ToggleID) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            ForEach(Array(runs.enumerated()), id: \.element.id) { index, run in
                sectionCard(run, index: index)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.16, bounce: 0.05), value: expandedID)
    }

    private func sectionCard(_ run: ToggleRun, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(run.section.title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .reportPanelFrame(PanelFrameID.headerTitle(run.section, index), to: frameStore)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .reportPanelFrame(PanelFrameID.header(run.section, index), to: frameStore)
            ForEach(run.ids) { id in
                row(id)
            }
        }
        .reportPanelFrame(PanelFrameID.card(index), to: frameStore)
    }

    private func row(_ id: ToggleID) -> some View {
        let on = ToggleActions.isOn(id, controller: controller)
        let enabled = controller.toggleAvailability.isEnabled(id)
        let expanded = expandedID == id
        let blocked = !controller.canPerform(id)
        let choose = ToggleActions.needsChoice(id, controller: controller)
        let options = ToggleActions.options(
            for: id,
            controller: controller,
            menuMinutes: panel.state.keepAwakeMenu.menuMinutes
        )
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    guard isInteractive, enabled, !blocked else { return }
                    if id.hasDropdown {
                        onToggleExpand(id)
                    } else {
                        onActivate(id)
                    }
                } label: {
                    HStack(spacing: 8) {
                        if controller.isBusy(id) {
                            ProgressView().controlSize(.small).frame(width: 28, height: 28)
                        } else {
                            icon(id, on: on == true)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(id.title)
                                .font(.callout.weight(on == true ? .semibold : .regular))
                                .foregroundStyle(.primary)
                                .reportPanelFrame(PanelFrameID.label(id), to: frameStore)
                            if let subtitle = ToggleActions.subtitle(id, controller: controller) {
                                Text(subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(TileHighlightStyle(hovered: panel.hovered == .tile(id)))
                .modifier(PanelHoverTrack(target: .tile(id), panel: panel))
                .disabled(isInteractive && (!enabled || blocked))
                .accessibilityLabel(id.title)
                .accessibilityValue(ToggleActions.accessibilityValue(id, controller: controller))
                .accessibilityHint(ToggleActions.accessibilityHint(id, offersMenu: id.hasDropdown))
                HStack(spacing: 0) {
                    if id.hasDropdown {
                        chevron(id, expanded: expanded)
                            .disabled(isInteractive && (!enabled || blocked))
                    }
                    if let on, !choose {
                        Toggle(id.title, isOn: Binding(
                            get: { on },
                            set: { newValue in
                                guard RowSwitch.acceptsHit(
                                    isInteractive: isInteractive,
                                    blocked: blocked,
                                    available: enabled
                                ), newValue != on else { return }
                                onActivate(id)
                            }
                        ))
                        .toggleStyle(PanelSwitchStyle())
                        .controlSize(.small)
                        .labelsHidden()
                        .disabled(RowSwitch.showsDisabled(
                            isInteractive: isInteractive,
                            blocked: blocked,
                            available: enabled
                        ))
                        .allowsHitTesting(RowSwitch.acceptsHit(
                            isInteractive: isInteractive,
                            blocked: blocked,
                            available: enabled
                        ))
                        .accessibilityLabel(id.title)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .opacity(enabled ? 1 : 0.5)
            .panelFocus(focused == .tile(id) && !expanded)
            .contextMenu {
                FavoriteCommands(panel: panel, id: id)
                LinkCommands(id: id)
            }
            if expanded {
                PanelOptions(id: id, options: options, highlight: highlight, onPick: onPick)
                    .disabled(!isInteractive || blocked)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .id(PanelScrollTarget.row(id))
        .accessibilityElement(children: .contain)
        .accessibilityFocused(a11yFocus, equals: .tile(id))
        .focusEffectDisabled()
        .modifier(OptionsAction(enabled: id.hasDropdown) { onToggleExpand(id) })
    }

    private func icon(_ id: ToggleID, on: Bool) -> some View {
        ToggleGlyph(symbol: id.symbol(isOn: on), size: 13)
            .foregroundStyle(on ? Color.white : Color.primary.opacity(0.8))
            .frame(width: 28, height: 28)
            .background(
                on ? id.activeTint : Color.primary.opacity(IconPlate.offOpacity),
                in: RoundedRectangle(cornerRadius: id.isMomentary ? 8 : 14, style: .circular)
            )
            .reportPanelFrame(PanelFrameID.plate(id), to: frameStore)
            .overlay(alignment: .bottomTrailing) {
                if controller.hasFailure(id) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .red)
                        .font(.system(size: 13, weight: .bold))
                        .offset(x: 2, y: 2)
                }
            }
            .accessibilityHidden(true)
    }

    private func chevron(_ id: ToggleID, expanded: Bool) -> some View {
        Button {
            guard isInteractive else { return }
            onToggleExpand(id)
        } label: {
            QuietChevron(isOpen: expanded)
                .accessibilityHidden(true)
        }
        .buttonStyle(.plain)
        .modifier(OptionHelp(title: "\(id.title) Options"))
        .accessibilityHint("Shows choices for \(id.title)")
    }

}

/// A compact, flat switch keeps the same contrast in the popover and preview.
struct PanelSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            Capsule()
                .fill(configuration.isOn ? Color.accentColor : Color.secondary.opacity(0.45))
                .frame(width: 34, height: 20)
                .overlay {
                    if contrast == .increased {
                        Capsule().strokeBorder(Color.primary.opacity(0.65), lineWidth: 1)
                    }
                }
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle().fill(.white).frame(width: 16, height: 16).padding(2)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isOn)
                .frame(width: 40, height: 28)
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

struct OptionHelp: ViewModifier {
    let title: String

    func body(content: Content) -> some View {
        content.help(title).accessibilityLabel(title)
    }
}

struct PanelOptions: View {
    let id: ToggleID
    let options: [DropdownOption]
    var highlight: Int
    let onPick: (ToggleID, DropdownOption) -> Void
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if id == .presentation, options.contains(where: { $0.id == "15" }) {
                HStack(spacing: 12) {
                    Label("Hide desktop icons", systemImage: "eye.slash")
                    Label("Prevent sleep", systemImage: "cup.and.saucer")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                if option.isAction, index > 0 {
                    Divider().padding(.horizontal, 8)
                }
                Button {
                    onPick(id, option)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.semibold))
                            .opacity(option.isSelected ? 1 : 0)
                            .accessibilityHidden(true)
                        Text(option.title)
                            .font(.callout)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .frame(minHeight: 28)
                    .background {
                        if (hovered.map { $0 == option.id } ?? (index == highlight)) || option.isSelected {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.accentColor.opacity(option.isSelected ? 0.16 : 0.08))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .onHover { inside in
                    if inside { hovered = option.id } else if hovered == option.id { hovered = nil }
                }
                .id(PanelScrollTarget.option(id, index: index))
                .buttonStyle(.plain)
                .accessibilityAddTraits(option.isSelected ? .isSelected : [])
            }
        }
        .padding(6)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }
}

private struct OptionsAction: ViewModifier {
    var enabled: Bool
    var action: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.accessibilityAction(named: "Options", action)
        } else {
            content
        }
    }
}
