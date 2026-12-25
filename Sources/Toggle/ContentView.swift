import AppKit
import SwiftUI

struct ContentView: View {
    static let width = GridTileLabel.defaultPanelWidth
    @ObservedObject var controller: SystemController
    @ObservedObject var panel: TogglePanelModel
    @ObservedObject var scenes: SceneController = .preview
    var isInteractive = true
    var maxScrollHeight: CGFloat = 520
    var openSettings: () -> Void = {}
    var dismissPanel: (() -> Void)?
    var frameStore: PanelFrameStore?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @FocusState private var panelFocused: Bool
    @AccessibilityFocusState private var a11yFocus: PanelTarget?
    @State private var current: PanelTarget?
    @State private var preferredColumn: Int?
    @State private var menu = DropdownInteraction()
    @State private var editing = false
    @State private var sceneRoute: ScenePanelRoute?
    @State private var energy = EnergyNavigation()
    @State private var highlight = 0
    @State private var measurement = PanelMeasurement()
    @State private var panelSize = PanelSizeKey.defaultValue

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if editing {
                HStack {
                    Text("Favorites").font(.headline)
                    Spacer()
                    Button("Done") { closeEditor() }
                        .keyboardShortcut(.defaultAction)
                }
                .frame(height: 32)
                .padding(.horizontal, 4)
                FavoritesEditor(panel: panel, availability: controller.toggleAvailability)
            } else if let route = sceneRoute {
                sceneView(route)
            } else if energy.isOpen {
                EnergyPage(
                    controller: controller, monitor: controller.energy,
                    isInteractive: isInteractive, focused: energy.target, onBack: closeEnergy
                )
            } else if let id = standaloneOptions {
                choices(for: id)
            } else {
                header
                SceneStrip(
                    scenes: scenes,
                    isInteractive: isInteractive,
                    temporaryConflicts: Set(controller.temporary.keys),
                    onOpenDrawer: { openSceneRoute(.list) },
                    onOpenActiveOptions: { openSceneRoute(.activeOptions) },
                    onEditScene: { openSceneRoute(.editor(SceneEditorDraft(scene: $0))) },
                    onNewScene: { openSceneRoute(.editor(.blank())) }
                )
                if !panel.state.favorites.isEmpty {
                    VStack(spacing: 2) {
                        favorites
                        Divider().padding(.horizontal, 6)
                    }
                }
                content
            }
            if let feedback = controller.feedback, !editing, sceneRoute == nil,
               feedback.isError || feedback.control?.inMoreMenu == true {
                FeedbackRow(controller: controller, feedback: feedback)
            } else if let sceneFeedback = scenes.feedback, !editing, sceneRoute == nil,
                      sceneFeedback.isError || scenes.active == nil {
                SceneFeedbackRow(scenes: scenes, feedback: sceneFeedback)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 12)
        .frame(width: Self.width)
        .reportPanelRoot(to: frameStore)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: PanelSizeKey.self, value: proxy.size)
            }
        }
        .onPreferenceChange(PanelSizeKey.self) { panelSize = $0 }
        .background {
            if isInteractive {
                PanelWindowSizer(size: panelSize)
                PanelCorners()
                EnergyPresence(monitor: controller.energy)
                PanelOpenNotifier(
                    onOpen: {
                        panel.notePanelOpened()
                        panelFocused = true
                        controller.energy.setVisible(true)
                        guard PanelRefreshPolicy.shouldRefresh(.becameVisible, isInteractive: true) else { return }
                        controller.refresh()
                    },
                    onClose: { panel.notePanelClosed(); resetNavigation(); controller.energy.setVisible(false) },
                    onResignKey: { panel.notePanelResignedKey() },
                    onHidden: { panel.notePanelHidden(); resetNavigation(); controller.energy.setVisible(false) },
                    onOccluded: { panel.notePanelOccluded() }
                )
            }
        }
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: PanelSurface.cornerRadius, style: .continuous))
        .overlay {
            if !isInteractive {
                RoundedRectangle(cornerRadius: PanelSurface.cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .background(alignment: .topLeading) {
            PanelIdentityMarker()
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier(PanelChrome.identifier)
        .onContinuousHover { phase in
            guard case .active = phase else { return }
            panel.notePointerLocation(NSEvent.mouseLocation)
        }
        .focusable(isInteractive)
        .focused($panelFocused)
        .focusEffectDisabled()
        .onKeyPress(phases: [.down, .repeat]) { handle($0) }
        .onAppear {
            guard PanelRefreshPolicy.shouldRefresh(.appeared, isInteractive: isInteractive) else { return }
            controller.refresh()
            controller.energy.setVisible(true)
            panelFocused = true
        }
        .onChange(of: panel.viewMode) { _, _ in
            resetNavigation()
            measurement = PanelMeasurement()
        }
        .onChange(of: panel.state.favorites) { _, _ in
            current = nil
            preferredColumn = nil
            menu = DropdownInteraction()
        }
        .onChange(of: a11yFocus) { _, newValue in
            if let newValue { current = newValue }
        }
        .onChange(of: expandedOptions.map(\.id)) { _, ids in
            if ids.isEmpty { closeMenu() }
            highlight = min(highlight, max(0, ids.count - 1))
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text("Toggle")
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 4)
            viewSwitch
            Spacer(minLength: 8)
            EnergyChip(monitor: controller.energy, interactive: isInteractive, action: openEnergy)
            ForEach(HeaderAction.allCases, id: \.self) { action in
                headerButton(action)
            }
            MoreMenu(controller: controller, panel: panel, scenes: scenes, interactive: isInteractive)
        }
    }

    private func headerButton(_ action: HeaderAction) -> some View {
        Button {
            guard isInteractive else { return }
            switch action {
            case .favorites:
                resetNavigation()
                editing = true
            case .settings:
                openSettings()
            }
        } label: {
            Image(systemName: action.symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(TileHighlightStyle(hovered: panel.hovered == .chrome(action)))
        .modifier(PanelHoverTrack(target: .chrome(action), panel: panel))
        .help(action.accessibilityLabel)
        .accessibilityLabel(action.accessibilityLabel)
        .modifier(CommandShortcut(enabled: isInteractive, key: KeyEquivalent(action.shortcut)))
    }

    private var favorites: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: TogglePanelState.favoriteLimit),
            spacing: 0
        ) {
            ForEach(Array(panel.state.favorites.enumerated()), id: \.element) { index, id in
                GridTile(
                    id: id, controller: controller, panel: panel,
                    isInteractive: isInteractive,
                    a11yFocus: $a11yFocus, frameStore: frameStore,
                    focused: current == .tile(id),
                    onActivate: activate, onOpen: open
                )
                .draggable(id.rawValue)
                .dropDestination(for: String.self) { items, _ in
                    guard isInteractive, let raw = items.first, let source = ToggleID(rawValue: raw),
                          panel.state.favorites.contains(source) else { return false }
                    panel.pin(source, at: index)
                    return true
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Favorites")
    }

    @ViewBuilder
    private var content: some View {
        if runs.isEmpty {
            if panel.state.favorites.isEmpty {
                Button("Show Controls…", action: openSettings)
                    .frame(maxWidth: .infinity, minHeight: 60)
            }
        } else {
            FittingScroll(
                maxHeight: maxScrollHeight - (panel.state.favorites.isEmpty ? 0 : 80),
                measurement: $measurement,
                scrollTarget: scrollTarget
            ) {
                if panel.viewMode == .grid {
                    GridPanel(
                        controller: controller, panel: panel, runs: runs, isInteractive: isInteractive,
                        a11yFocus: $a11yFocus, frameStore: frameStore,
                        focused: current, onActivate: activate, onOpen: open
                    )
                } else {
                    ListPanel(
                        controller: controller, panel: panel, runs: runs, isInteractive: isInteractive,
                        expandedID: menu.expandedID, highlight: highlight, a11yFocus: $a11yFocus,
                        onToggleExpand: toggleExpanded, onPick: pick, frameStore: frameStore,
                        focused: current, onActivate: activate
                    )
                }
            }
        }
    }

    private func choices(for id: ToggleID) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: closeMenu) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(OptionHelp(title: "Back"))
                Text(id == .mute ? "Audio Output" : id == .micMute ? "Audio Input" : id.title).font(.headline)
                Spacer(minLength: 0)
                if let value = ToggleActions.subtitle(id, controller: controller) {
                    Text(value).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                PinButton(panel: panel, id: id)
            }
            .frame(height: 32)
            FittingScroll(
                maxHeight: maxScrollHeight, measurement: $measurement,
                scrollTarget: PanelScrollTarget.option(id, index: highlight)
            ) {
                PanelOptions(id: id, options: expandedOptions, highlight: highlight, onPick: pick)
                    .disabled(!controller.canPerform(id))
            }
        }
    }

    private var standaloneOptions: ToggleID? {
        guard let id = menu.expandedID else { return nil }
        return panel.viewMode == .grid || panel.state.favorites.contains(id) ? id : nil
    }

    private var scrollTarget: String? {
        if let focusedTile, panel.state.favorites.contains(focusedTile) { return nil }
        return PanelScrollTarget.visible(expandedID: menu.expandedID, highlight: highlight, focused: current)
    }

    private var runs: [ToggleRun] {
        panel.state.panelRuns(using: controller.toggleAvailability)
    }

    private var focusMap: PanelFocusMap {
        let map: PanelFocusMap = panel.viewMode == .grid
            ? .grid(runs: runs, collapsed: panel.state.collapsed)
            : .list(ids: runs.flatMap(\.ids))
        return map.includingFavorites(panel.state.favorites)
    }

    private var expandedOptions: [DropdownOption] {
        guard let id = menu.expandedID else { return [] }
        return ToggleActions.options(
            for: id, controller: controller, menuMinutes: panel.state.keepAwakeMenu.menuMinutes
        )
    }

    private var focusedTile: ToggleID? {
        if case .tile(let id) = current { return id }
        return nil
    }

    private func activate(_ id: ToggleID) {
        guard isInteractive, controller.canPerform(id) else { return }
        if ToggleActions.needsChoice(id, controller: controller) {
            open(id)
        } else {
            ToggleActions.trigger(id, controller: controller)
        }
    }

    private func open(_ id: ToggleID) {
        guard isInteractive, controller.canPerform(id), id.hasDropdown else { return }
        menu.expandedID = id
        current = .tile(id)
        preferredColumn = nil
        highlight = expandedOptions.firstIndex { $0.isSelected } ?? 0
        panelFocused = true
    }

    private func toggleExpanded(_ id: ToggleID) {
        if menu.expandedID == id { closeMenu() } else { open(id) }
    }

    private func closeMenu() {
        guard let id = menu.expandedID else { return }
        menu = DropdownInteraction()
        current = .tile(id)
        a11yFocus = current
        panelFocused = true
    }

    private func openEnergy() {
        resetNavigation()
        energy.isOpen = true
        panelFocused = true
    }

    private func closeEnergy() {
        energy = EnergyNavigation()
        panelFocused = true
    }

    private func resetNavigation() {
        menu = DropdownInteraction()
        editing = false
        sceneRoute = nil
        energy = EnergyNavigation()
        current = nil
        preferredColumn = nil
        highlight = 0
    }

    private func openSceneRoute(_ route: ScenePanelRoute) {
        menu = DropdownInteraction()
        editing = false
        energy = EnergyNavigation()
        sceneRoute = route
    }

    private func closeSceneRoute() {
        if case .editor = sceneRoute {
            sceneRoute = .list
        } else {
            sceneRoute = nil
            panelFocused = true
        }
    }

    @ViewBuilder
    private func sceneView(_ route: ScenePanelRoute) -> some View {
        switch route {
        case .list:
            SceneDrawerView(
                scenes: scenes,
                temporaryConflicts: Set(controller.temporary.keys),
                onBack: { closeSceneRoute() },
                onNew: { openSceneRoute(.editor(.blank())) },
                onEdit: { openSceneRoute(.editor(SceneEditorDraft(scene: $0))) }
            )
        case .activeOptions:
            if let active = scenes.active {
                ActiveSceneOptionsView(
                    scenes: scenes,
                    active: active,
                    onBack: { closeSceneRoute() },
                    onEdit: { openSceneRoute(.editor(SceneEditorDraft(scene: $0))) }
                )
            } else {
                SceneDrawerView(
                    scenes: scenes,
                    temporaryConflicts: Set(controller.temporary.keys),
                    onBack: { closeSceneRoute() },
                    onNew: { openSceneRoute(.editor(.blank())) },
                    onEdit: { openSceneRoute(.editor(SceneEditorDraft(scene: $0))) }
                )
            }
        case .editor(let draft):
            SceneEditorView(
                scenes: scenes,
                draft: draft,
                onCancel: { closeSceneRoute() },
                onSave: { saved in
                    scenes.saveScene(saved)
                    sceneRoute = .list
                },
                onDelete: { id in
                    scenes.deleteScene(id: id)
                    sceneRoute = .list
                }
            )
        }
    }

    private func closeEditor() {
        resetNavigation()
        panelFocused = true
    }

    private func pick(_ id: ToggleID, _ option: DropdownOption) {
        guard isInteractive, controller.canPerform(id), expandedOptions.contains(option),
              menu.closeForPick(id) else { return }
        current = .tile(id)
        a11yFocus = current
        panelFocused = true
        if option.id != SessionMenu.stop, option.id != SessionMenu.keep,
           let conflict = scenes.temporaryTimerConflict(for: id) {
            scenes.reportConflict(conflict)
            return
        }
        ToggleActions.apply(option, for: id, controller: controller)
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard isInteractive else { return .ignored }
        if press.phase == .repeat, ![KeyEquivalent.upArrow, .downArrow, .leftArrow, .rightArrow].contains(press.key) {
            return .handled
        }
        if editing {
            guard press.key == .escape else { return .ignored }
            closeEditor()
            return .handled
        }
        if sceneRoute != nil {
            guard press.key == .escape else { return .ignored }
            closeSceneRoute()
            return .handled
        }
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        if energy.isOpen {
            return energy.handle(press.key, controller: controller) ? .handled : .ignored
        }
        if menu.expandedID == nil, let number = Int(press.characters), number > 0,
           panel.state.favorites.indices.contains(number - 1) {
            let id = panel.state.favorites[number - 1]
            current = .tile(id)
            preferredColumn = nil
            activate(id)
            return .handled
        }
        switch press.key {
        case .upArrow, .downArrow:
            let up = press.key == .upArrow
            if menu.expandedID != nil {
                highlight = MenuKeyboard.highlight(current: highlight, count: expandedOptions.count, delta: up ? -1 : 1)
            } else {
                move(up ? .up : .down)
            }
        case .leftArrow, .escape:
            if menu.expandedID != nil {
                closeMenu()
            } else if press.key == .leftArrow {
                move(.left)
            } else if let dismissPanel {
                dismissPanel()
            } else { return .ignored }
        case .rightArrow:
            if panel.viewMode == .list, let id = focusedTile, id.hasDropdown,
               !panel.state.favorites.contains(id) {
                open(id)
            } else if menu.expandedID == nil {
                move(.right)
            }
        case .return, .space:
            if let id = menu.expandedID, expandedOptions.indices.contains(highlight) {
                pick(id, expandedOptions[highlight])
            } else if press.key == .return, let id = focusedTile, id.hasDropdown {
                open(id)
            } else if let current, focusMap.rows.contains(where: { $0.contains(current) }) {
                switch current {
                case .section(let section, _): panel.toggleCollapsed(section)
                case .tile(let id): activate(id)
                }
            } else {
                move(.down)
            }
        default: return .ignored
        }
        return .handled
    }

    private func move(_ direction: FocusDirection) {
        let map = focusMap
        switch direction {
        case .up, .down: preferredColumn = preferredColumn ?? map.column(of: current)
        case .left, .right: preferredColumn = nil
        }
        current = map.moved(current, direction: direction, preferredColumn: preferredColumn)
        a11yFocus = current
    }

    private var viewSwitch: some View {
        HStack(spacing: 0) {
            modeButton(.grid, symbol: "square.grid.2x2", key: "1")
            modeButton(.list, symbol: "list.bullet", key: "2")
        }
        .padding(2)
        .adaptiveGlass(in: Capsule())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: panel.viewMode)
        .accessibilityIdentifier(PanelFrameID.viewSwitch)
        .reportPanelFrame(PanelFrameID.viewSwitch, to: frameStore)
    }

    private func modeButton(_ mode: PanelViewMode, symbol: String, key: KeyEquivalent) -> some View {
        let title = mode == .grid ? "Grid" : "List"
        let selected = panel.viewMode == mode
        return Button {
            panel.viewMode = mode
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 28, height: 28)
                .background {
                    if selected {
                        Capsule()
                            .fill(Color.accentColor.opacity(reduceTransparency ? 0.35 : 0.22))
                    }
                }
                .contentShape(Capsule())
                .reportPanelFrame(PanelFrameID.mode(mode), to: frameStore)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(PanelFrameID.mode(mode))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .modifier(CommandShortcut(enabled: isInteractive, key: key))
    }

}

struct PanelIdentityMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> MarkerView {
        let view = MarkerView(frame: .zero)
        view.identifier = NSUserInterfaceItemIdentifier(PanelChrome.identifier)
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        return view
    }

    func updateNSView(_ nsView: MarkerView, context: Context) {
        nsView.identifier = NSUserInterfaceItemIdentifier(PanelChrome.identifier)
    }

    final class MarkerView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private struct CommandShortcut: ViewModifier {
    var enabled: Bool
    var key: KeyEquivalent

    func body(content: Content) -> some View {
        if enabled {
            content.keyboardShortcut(key, modifiers: .command)
        } else {
            content
        }
    }
}

private struct FittingScroll<Content: View>: View {
    var maxHeight: CGFloat
    @Binding var measurement: PanelMeasurement
    var scrollTarget: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content()
                    .fixedSize(horizontal: false, vertical: true)
                    .background {
                        GeometryReader { geo in
                            Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
                        }
                    }
            }
            .scrollIndicators(.automatic)
            .scrollBounceBehavior(.basedOnSize)
            .onPreferenceChange(ContentHeightKey.self) { measured in
                var next = measurement
                next.replace(with: measured)
                if next != measurement {
                    measurement = next
                }
            }
            .frame(height: measurement.viewport(maxHeight: maxHeight))
            .task(id: scrollTarget) {
                guard let scrollTarget else { return }
                await Task.yield()
                proxy.scrollTo(scrollTarget, anchor: nil)
            }
        }
    }
}

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 1
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct PanelSizeKey: PreferenceKey {
    static let defaultValue = CGSize(width: GridTileLabel.defaultPanelWidth, height: 1)
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next.height > 1 {
            value = next
        }
    }
}
