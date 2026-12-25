import SwiftUI

struct GridTile: View {
    let id: ToggleID
    @ObservedObject var controller: SystemController
    @ObservedObject var panel: TogglePanelModel
    var isInteractive: Bool
    var a11yFocus: AccessibilityFocusState<PanelTarget?>.Binding
    var frameStore: PanelFrameStore?
    var focused: Bool
    var onActivate: (ToggleID) -> Void
    var onOpen: (ToggleID) -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    private var lit: Bool { ToggleActions.isOn(id, controller: controller) == true }
    private var enabled: Bool { controller.toggleAvailability.isEnabled(id) }
    private var busy: Bool { controller.isBusy(id) }
    private var disabled: Bool { !isInteractive || !controller.canPerform(id) }
    private var choose: Bool { ToggleActions.needsChoice(id, controller: controller) }
    private var hovered: Bool { panel.hovered == .tile(id) }

    var body: some View {
        let value = ToggleActions.gridValue(id, controller: controller)
        ZStack(alignment: .top) {
            Button {
                guard !disabled else { return }
                onActivate(id)
            } label: {
                VStack(spacing: 3) {
                    plate
                    title(value: value)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(TileHighlightStyle(hovered: hovered))
            .modifier(PanelHoverTrack(target: .tile(id), panel: panel))
            .disabled(isInteractive && disabled)
            .accessibilityLabel(id.title)
            .accessibilityValue(ToggleActions.accessibilityValue(id, controller: controller))
            .accessibilityHint(choose && id == .airPods ? "Choose a device" : ToggleActions.accessibilityHint(id))
            .accessibilityAddTraits(lit ? .isSelected : [])
            .accessibilityIdentifier("control-\(id.rawValue)")
            .accessibilityFocused(a11yFocus, equals: .tile(id))
            .focusEffectDisabled()
            .contextMenu {
                if id.hasDropdown && enabled {
                    Button(optionsTitle) { onOpen(id) }
                    Divider()
                }
                FavoriteCommands(panel: panel, id: id)
                LinkCommands(id: id)
            }

            if id.hasDropdown {
                OptionsButton(title: optionsTitle, emphasized: hovered || focused) {
                    guard !disabled else { return }
                    onOpen(id)
                }
                .offset(x: 28)
                .disabled(isInteractive && disabled)
            }
        }
        .opacity(enabled ? 1 : 0.5)
        .panelFocus(focused)
        .id(PanelScrollTarget.row(id))
        .reportPanelFrame(PanelFrameID.cell(id), to: frameStore)
    }

    private var optionsTitle: String {
        switch id {
        case .mute: "Audio Output"
        case .micMute: "Audio Input"
        default: "\(id.title) Options"
        }
    }

    private var plate: some View {
        let shape = RoundedRectangle(cornerRadius: id.isMomentary ? 10 : 18, style: .circular)
        return ZStack {
            shape.fill(
                lit ? AnyShapeStyle(id.activeTint.gradient) : AnyShapeStyle(Color.primary.opacity(IconPlate.offOpacity))
            )
            if busy {
                ProgressView().controlSize(.small)
            } else {
                ToggleGlyph(symbol: id.symbol(isOn: lit), size: 15)
                    .foregroundStyle(lit ? Color.white : Color.primary)
            }
            if contrast == .increased {
                shape.strokeBorder(lit ? id.activeTint : Color.primary.opacity(0.55), lineWidth: lit ? 2 : 1)
            }
        }
        .frame(width: 36, height: 36)
        .compositingGroup()
        .reportPanelFrame(PanelFrameID.plate(id), to: frameStore)
        .overlay(alignment: .bottomTrailing) {
            if controller.hasFailure(id) {
                Image(systemName: "exclamationmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .red)
                    .font(.system(size: 14, weight: .bold))
                    .offset(x: 2, y: 2)
            } else if lit && !busy {
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(id.activeTint, .white)
                    .font(.system(size: 12, weight: .bold))
                    .offset(x: 1, y: 1)
            }
        }
        .accessibilityHidden(true)
    }

    private func title(value: String?) -> some View {
        VStack(spacing: 0) {
            Text(GridTileLabel.display(id.gridTitle))
                .font(.caption2.weight(lit ? .semibold : .regular))
                .lineLimit(value == nil ? GridTileLabel.lineLimit : 1)
                .minimumScaleFactor(0.89)
                .foregroundStyle(.primary)
            if let value {
                Text(value)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.92)
                    .truncationMode(.tail)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: GridTileLabel.rowHeight, alignment: .top)
        .reportPanelFrame(PanelFrameID.label(id), to: frameStore)
        .padding(.horizontal, GridTileLabel.horizontalPadding)
    }
}

struct OptionsButton: View {
    let title: String
    let emphasized: Bool
    var action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(emphasized || hovered ? .primary : .secondary)
                .frame(width: 17, height: 17)
                .background(.primary.opacity(hovered ? 0.14 : 0), in: Circle())
                .frame(width: 24, height: 36)
                .contentShape(Rectangle())
        }
        .onHover { hovered = $0 }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}

extension View {
    func panelFocus(_ visible: Bool) -> some View {
        overlay {
            if visible {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}
