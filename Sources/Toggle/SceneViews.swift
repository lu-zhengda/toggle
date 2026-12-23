import SwiftUI

enum ScenePanelRoute: Equatable {
    case list
    case activeOptions
    case editor(SceneEditorDraft)
}

struct SceneStrip: View {
    @ObservedObject var scenes: SceneController
    var isInteractive: Bool
    var temporaryConflicts: Set<ToggleID>
    var onOpenDrawer: () -> Void
    var onOpenActiveOptions: () -> Void
    var onEditScene: (ToggleScene) -> Void
    var onNewScene: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hoveredID: String?

    var body: some View {
        Group {
            if scenes.isBusy {
                busyBar
            } else if let active = scenes.active {
                activeBar(active)
            } else {
                idleStrip
            }
        }
        .frame(height: 24)
        .compositingGroup()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Scenes")
    }

    private var busyBar: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text(scenes.busyLabel ?? "Applying…")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.primary.opacity(IconPlate.offOpacity), in: Capsule())
    }

    private func activeBar(_ active: ActiveSceneSession) -> some View {
        let tint: Color = active.needsRetry ? .orange : active.tint.color
        let status = active.statusText(now: scenes.clock)
        return HStack(spacing: 4) {
            Button {
                guard isInteractive else { return }
                onOpenActiveOptions()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: active.needsRetry ? "exclamationmark.triangle.fill" : active.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint)
                        .accessibilityHidden(true)
                    Text(active.sceneName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("·")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(status)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(active.needsRetry ? Color.orange : Color.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 10)
                .padding(.trailing, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(active.sceneName), \(status)")
            .accessibilityHint("Shows scene options")
            .accessibilityIdentifier("active-scene-bar")

            Button {
                guard isInteractive else { return }
                Task { await scenes.restoreActive() }
            } label: {
                Image(systemName: active.needsRetry ? "arrow.clockwise" : "arrow.uturn.backward")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(OptionHelp(title: active.needsRetry ? "Retry Restore" : "Restore \(active.sceneName)"))
            .accessibilityIdentifier("active-scene-restore")
        }
        .background(tint.opacity(0.20), in: Capsule())
        .overlay {
            if contrast == .increased {
                Capsule().strokeBorder(tint.opacity(0.75), lineWidth: 1)
            }
        }
    }

    private var idleStrip: some View {
        HStack(spacing: 5) {
            let visible = Array(scenes.scenes.prefix(3))
            if visible.isEmpty {
                Button {
                    guard isInteractive else { return }
                    onNewScene()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                        Text("New Scene")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.primary.opacity(IconPlate.offOpacity), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            } else {
                ForEach(visible) { scene in
                    scenePill(scene)
                }
            }
            Button {
                guard isInteractive else { return }
                onOpenDrawer()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(
                        Color.primary.opacity(hoveredID == "__drawer" ? HoverPlateMetrics.opacity : 0),
                        in: Circle()
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { inside in
                hoveredID = inside ? "__drawer" : (hoveredID == "__drawer" ? nil : hoveredID)
            }
            .modifier(OptionHelp(title: "Scenes"))
            .accessibilityIdentifier("scenes-drawer-button")
        }
    }

    private func scenePill(_ scene: ToggleScene) -> some View {
        let hovered = hoveredID == scene.id
        return Button {
            guard isInteractive else { return }
            Task {
                await scenes.activate(scene, temporaryConflicts: temporaryConflicts)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: scene.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(scene.tint.color)
                    .accessibilityHidden(true)
                Text(scene.name)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                Color.primary.opacity(hovered ? HoverPlateMetrics.pressedOpacity : IconPlate.offOpacity),
                in: Capsule()
            )
            .overlay {
                if contrast == .increased {
                    Capsule().strokeBorder(Color.primary.opacity(0.45), lineWidth: 1)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hoveredID = inside ? scene.id : (hoveredID == scene.id ? nil : hoveredID)
        }
        .accessibilityLabel(scene.name)
        .accessibilityValue(ToggleScene.durationOptionTitle(scene.defaultMinutes))
        .accessibilityHint("Activates \(scene.name) scene")
        .accessibilityIdentifier("scene-pill-\(scene.id)")
        .contextMenu {
            Menu("Start for…") {
                ForEach(ToggleScene.allowedDurations, id: \.self) { minutes in
                    Button(ToggleScene.durationOptionTitle(minutes)) {
                        guard isInteractive else { return }
                        Task {
                            await scenes.activate(
                                scene,
                                minutes: minutes,
                                temporaryConflicts: temporaryConflicts
                            )
                        }
                    }
                }
            }
            Divider()
            Button("Edit Scene…") { onEditScene(scene) }
            Button("New Scene…") { onNewScene() }
        }
    }
}

struct SceneFeedbackRow: View {
    @ObservedObject var scenes: SceneController
    let feedback: SceneFeedback

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: feedback.symbol)
                .foregroundStyle(feedback.isError ? Color.orange : Color.secondary)
                .accessibilityHidden(true)
            Text(feedback.message)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if feedback.canRetry {
                Button("Retry") {
                    Task { await scenes.restoreActive() }
                }
                .controlSize(.small)
                .disabled(scenes.isBusy)
            }
            if feedback.isError {
                Button(action: scenes.dismissFeedback) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(OptionHelp(title: "Dismiss"))
            }
        }
        .padding(.leading, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .compositingGroup()
        .accessibilityElement(children: .contain)
    }
}

struct ActiveSceneOptionsView: View {
    @ObservedObject var scenes: SceneController
    let active: ActiveSceneSession
    var onBack: () -> Void
    var onEdit: (ToggleScene) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(OptionHelp(title: "Back"))
                Text(active.sceneName).font(.headline)
                Spacer(minLength: 0)
                Text(active.statusText(now: scenes.clock))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(active.needsRetry ? Color.orange : Color.secondary)
                    .lineLimit(1)
            }
            .frame(height: 32)

            if !active.entries.isEmpty || active.holdKeepAwake {
                summaryIcons
            }

            VStack(alignment: .leading, spacing: 2) {
                if !active.needsRetry {
                    ForEach(ToggleScene.allowedDurations, id: \.self) { minutes in
                        optionRow(
                            title: minutes == 0 ? "Keep active indefinitely" : "Set timer to \(ToggleScene.durationOptionTitle(minutes))",
                            selected: minutes == 0 && active.end == nil
                        ) {
                            scenes.updateDeadline(minutes: minutes)
                            onBack()
                        }
                    }
                    Divider().padding(.horizontal, 8).padding(.vertical, 4)
                }
                optionRow(
                    title: active.needsRetry ? "Retry Restore" : "Restore Now",
                    selected: false
                ) {
                    onBack()
                    Task { await scenes.restoreActive() }
                }
                optionRow(title: "Keep Current Settings", selected: false) {
                    scenes.keepChanges()
                    onBack()
                }
                if let scene = scenes.scene(withID: active.sceneID) {
                    Divider().padding(.horizontal, 8).padding(.vertical, 4)
                    optionRow(title: "Edit Scene…", selected: false) {
                        onEdit(scene)
                    }
                }
            }
            .padding(6)
            .adaptiveGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .compositingGroup()
    }

    private var summaryIcons: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(active.entries, id: \.key) { entry in
                    HStack(spacing: 4) {
                        ToggleGlyph(symbol: entry.key.symbol(for: entry.applied), size: 11)
                        Text(entry.key.valueLabel(entry.applied))
                            .font(.caption2)
                    }
                    .foregroundStyle(entry.needsRetry ? Color.orange : Color.secondary)
                }
                if active.holdKeepAwake {
                    HStack(spacing: 4) {
                        ToggleGlyph(symbol: SceneSettingKey.keepAwake.symbol(for: .bool(true)), size: 11)
                        Text("Awake").font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
        }
    }

    private func optionRow(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
                Text(title).font(.callout)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SceneDrawerView: View {
    @ObservedObject var scenes: SceneController
    var temporaryConflicts: Set<ToggleID>
    var onBack: () -> Void
    var onNew: () -> Void
    var onEdit: (ToggleScene) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button(action: onBack) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(OptionHelp(title: "Back"))
                Text("Scenes").font(.headline)
                Spacer(minLength: 0)
                Button(action: onNew) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(OptionHelp(title: "New Scene"))
                Menu {
                    Button("Restore Default Scenes") { scenes.restoreDefaultScenes() }
                        .disabled(scenes.active != nil)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .modifier(OptionHelp(title: "Scene Options"))
            }
            .frame(height: 32)

            ScrollView {
                VStack(spacing: 4) {
                    ForEach(scenes.scenes) { scene in
                        drawerRow(scene)
                    }
                }
            }
            .frame(maxHeight: 380)
        }
        .compositingGroup()
    }

    private func drawerRow(_ scene: ToggleScene) -> some View {
        let isActive = scenes.active?.sceneID == scene.id
        return HStack(spacing: 8) {
            Button {
                onBack()
                Task {
                    await scenes.activate(scene, temporaryConflicts: temporaryConflicts)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: scene.symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isActive ? Color.white : scene.tint.color)
                        .frame(width: 28, height: 28)
                        .background(
                            isActive ? scene.tint.color : scene.tint.color.opacity(0.16),
                            in: Circle()
                        )
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(scene.name)
                                .font(.callout.weight(isActive ? .semibold : .regular))
                                .foregroundStyle(.primary)
                            Text(isActive
                                ? (scenes.active?.statusText(now: scenes.clock) ?? "")
                                : ToggleScene.durationChipTitle(scene.defaultMinutes))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(isActive ? scene.tint.color : Color.secondary)
                        }
                        HStack(spacing: 6) {
                            ForEach(scene.rules) { rule in
                                ToggleGlyph(symbol: rule.key.symbol(for: rule.target), size: 10)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityHidden(true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 6)
                .padding(.leading, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(scenes.isBusy)

            Button {
                onEdit(scene)
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(OptionHelp(title: "Edit \(scene.name)"))
        }
        .padding(.trailing, 4)
        .background(
            isActive ? scene.tint.color.opacity(0.12) : Color.primary.opacity(0.04),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .contextMenu {
            Menu("Start for…") {
                ForEach(ToggleScene.allowedDurations, id: \.self) { minutes in
                    Button(ToggleScene.durationOptionTitle(minutes)) {
                        onBack()
                        Task {
                            await scenes.activate(
                                scene,
                                minutes: minutes,
                                temporaryConflicts: temporaryConflicts
                            )
                        }
                    }
                }
            }
            Divider()
            Button("Move Up") { scenes.moveScene(id: scene.id, by: -1) }
                .disabled(scenes.scenes.first?.id == scene.id)
            Button("Move Down") { scenes.moveScene(id: scene.id, by: 1) }
                .disabled(scenes.scenes.last?.id == scene.id)
            Divider()
            Button("Edit Scene…") { onEdit(scene) }
            if !isActive {
                Button("Delete Scene", role: .destructive) { scenes.deleteScene(id: scene.id) }
            }
        }
    }
}

struct SceneEditorView: View {
    @ObservedObject var scenes: SceneController
    @State var draft: SceneEditorDraft
    var onCancel: () -> Void
    var onSave: (ToggleScene) -> Void
    var onDelete: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button(action: onCancel) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(OptionHelp(title: "Back"))
                Text(draft.existingID == nil ? "New Scene" : "Edit Scene").font(.headline)
                Spacer(minLength: 0)
                Button("Save") {
                    guard let built = draft.buildScene() else { return }
                    onSave(built)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!draft.canSave)
            }
            .frame(height: 32)

            TextField("Name", text: $draft.name)
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 8) {
                ForEach(SceneTint.allCases) { tint in
                    Button {
                        draft.tint = tint
                    } label: {
                        Circle()
                            .fill(tint.color)
                            .frame(width: 18, height: 18)
                            .overlay {
                                if draft.tint == tint {
                                    Circle().strokeBorder(Color.white, lineWidth: 2).padding(2)
                                }
                            }
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .modifier(OptionHelp(title: tint.title))
                }
                Spacer(minLength: 0)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(ToggleScene.availableSymbols, id: \.self) { symbol in
                        let selected = draft.symbol == symbol
                        Button {
                            draft.symbol = symbol
                        } label: {
                            Image(systemName: symbol)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(selected ? Color.white : Color.primary)
                                .frame(width: 28, height: 28)
                                .background(
                                    selected ? draft.tint.color : Color.primary.opacity(IconPlate.offOpacity),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .modifier(OptionHelp(title: symbol))
                    }
                }
            }

            HStack(spacing: 4) {
                ForEach(ToggleScene.allowedDurations, id: \.self) { minutes in
                    let selected = draft.defaultMinutes == minutes
                    Button {
                        draft.defaultMinutes = minutes
                    } label: {
                        Text(ToggleScene.durationChipTitle(minutes))
                            .font(.caption.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.white : Color.secondary)
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .background(
                                Capsule().fill(selected ? draft.tint.color : Color.primary.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            ScrollView {
                VStack(spacing: 4) {
                    ForEach(SceneSettingKey.allCases) { key in
                        settingRow(key)
                    }
                    if let id = draft.existingID, scenes.active?.sceneID != id {
                        Divider().padding(.vertical, 4)
                        Button("Delete Scene", role: .destructive) {
                            onDelete(id)
                        }
                        .frame(maxWidth: .infinity, minHeight: 28)
                    }
                }
            }
            .frame(height: 230)
        }
        .compositingGroup()
    }

    private func settingRow(_ key: SceneSettingKey) -> some View {
        let selected = draft.targets[key]
        return HStack(spacing: 8) {
            ToggleGlyph(symbol: key.symbol(for: selected), size: 12)
                .foregroundStyle(selected != nil ? draft.tint.color : Color.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(key.title)
                .font(.callout)
                .foregroundStyle(selected != nil ? Color.primary : Color.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            HStack(spacing: 3) {
                ForEach(key.choices, id: \.self) { choice in
                    let active = selected == choice
                    Button {
                        if active {
                            draft.targets.removeValue(forKey: key)
                        } else {
                            draft.targets[key] = choice
                        }
                    } label: {
                        Text(key.valueLabel(choice))
                            .font(.caption2.weight(active ? .semibold : .regular))
                            .foregroundStyle(active ? Color.white : Color.secondary)
                            .padding(.horizontal, 7)
                            .frame(height: 22)
                            .background(
                                Capsule().fill(active ? draft.tint.color : Color.primary.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 28)
    }
}
