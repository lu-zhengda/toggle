import SwiftUI

enum HeaderAction: Equatable, CaseIterable, Hashable {
    case favorites
    case settings

    var symbol: String {
        switch self {
        case .favorites: "pin"
        case .settings: "gearshape"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .favorites: "Edit Favorites"
        case .settings: "Settings"
        }
    }

    var shortcut: Character {
        switch self {
        case .favorites: "e"
        case .settings: ","
        }
    }
}

struct MoreMenu: View {
    @ObservedObject var controller: SystemController
    @ObservedObject var panel: TogglePanelModel
    @ObservedObject var scenes: SceneController = .preview
    let interactive: Bool

    var body: some View {
        Menu {
            if scenes.active != nil || !controller.temporary.isEmpty || controller.keepAwake {
                if let active = scenes.active {
                    Button(active.needsRetry ? "Retry Restore · \(active.sceneName)" : "Restore \(active.sceneName)") {
                        Task { await scenes.restoreActive() }
                    }
                    .disabled(scenes.isBusy)
                }
                if controller.keepAwake {
                    Button("End Keep Awake") { controller.setKeepAwake(false) }
                }
                ForEach(ToggleID.defaultOrder.filter { controller.temporary[$0] != nil }) { id in
                    Button(endTitle(id)) { _ = controller.endIfTemporary(id) }
                        .disabled(!controller.canPerform(id))
                }
                Divider()
            }
            ForEach(panel.state.moreActions) { id in
                Button(role: id == .emptyTrash ? .destructive : nil) {
                    guard interactive else { return }
                    ToggleActions.trigger(id, controller: controller)
                } label: {
                    Label { Text(id.title) } icon: { ToggleGlyph(symbol: id.symbol(isOn: false)) }
                }
                .disabled(!controller.canPerform(id))
            }
            if !panel.state.moreActions.isEmpty { Divider() }
            if interactive {
                Button("Quit Toggle") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        } label: {
            Group {
                if panel.state.moreActions.contains(where: controller.isBusy) {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 15, weight: .medium))
                }
            }
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 28, height: 28)
        .help("More Actions")
        .accessibilityLabel("More Actions")
    }

    private func endTitle(_ id: ToggleID) -> String {
        if controller.temporary[id]?.needsRetry == true { return "Retry Restore · \(id.title)" }
        return id == .presentation ? "End Presentation" : "Restore \(id.title)"
    }
}

struct FeedbackRow: View {
    @ObservedObject var controller: SystemController
    let feedback: ActionFeedback

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: feedback.symbol)
                .foregroundStyle(feedback.isError ? Color.orange : Color.secondary)
                .accessibilityHidden(true)
            Text(feedback.message)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if feedback.isError {
                if let id = feedback.control {
                    recovery(for: id)
                        .controlSize(.small)
                }
                Button(action: controller.dismissFeedback) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss error")
            }
        }
        .padding(.leading, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func recovery(for id: ToggleID) -> some View {
        if controller.temporary[id]?.needsRetry == true {
            Button("Retry Restore") { _ = controller.endIfTemporary(id) }
                .disabled(!controller.canPerform(id))
        } else {
            switch id {
            case .doNotDisturb, .bluetooth, .airPods, .wifi, .mute, .micMute, .lowPowerMode,
                 .darkMode, .ejectAllDisks, .emptyTrash, .trueTone, .nightShift:
                Button("Settings…") { controller.openSettings(for: id) }
                    .accessibilityLabel("Open Settings for \(id.title)")
            default:
                EmptyView()
            }
        }
    }
}
