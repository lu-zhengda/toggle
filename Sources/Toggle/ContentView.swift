import AppKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var controller: SystemController
    @ObservedObject var panel: TogglePanelModel
    var isInteractive = true
    var maxScrollHeight: CGFloat = 520
    var openSettings: () -> Void = {}
    var frameStore: PanelFrameStore? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @FocusState private var panelFocused: Bool
    @AccessibilityFocusState private var a11yFocus: PanelTarget?
    @State private var current: PanelTarget?
    @State private var menu = DropdownInteraction()
    @State private var highlight = 0
    @State private var measurement = PanelMeasurement()
    @State private var panelSize = CGSize(width: 340, height: 1)
    @State private var pendingPicks: [DeferredPick] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            FittingScroll(
                maxHeight: maxScrollHeight,
                measurement: $measurement,
                scrollTarget: scrollTarget
            ) {
                Group {
                    if panel.viewMode == .grid {
                        GridPanel(
                            controller: controller,
                            panel: panel,
                            runs: runs,
                            isInteractive: isInteractive,
                            blocked: controlsBlocked,
                            a11yFocus: $a11yFocus,
                            frameStore: frameStore
                        )
                    } else {
                        ListPanel(
                            controller: controller,
                            panel: panel,
                            runs: runs,
                            isInteractive: isInteractive,
                            blocked: controlsBlocked,
                            expandedID: menu.expandedID,
                            highlight: highlight,
                            a11yFocus: $a11yFocus,
                            onToggleExpand: toggleExpanded,
                            onPick: pick,
                            frameStore: frameStore
                        )
                    }
                }
            }
            if showsStatus {
                status
            }
        }
        .padding(12)
        .frame(width: panel.viewMode == .list ? 320 : 340)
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
                PanelOpenNotifier(
                    onOpen: {
                        panel.notePanelOpened()
                        guard PanelRefreshPolicy.shouldRefresh(.becameVisible, isInteractive: true) else { return }
                        controller.refresh()
                    },
                    onClose: { panel.notePanelClosed() },
                    onResignKey: { panel.notePanelResignedKey() },
                    onHidden: { panel.notePanelHidden() },
                    onOccluded: { panel.notePanelOccluded() }
                )
            }
        }
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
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
        .onKeyPress(phases: .down) { press in
            handle(press)
        }
        .onAppear {
            guard PanelRefreshPolicy.shouldRefresh(.appeared, isInteractive: isInteractive) else { return }
            controller.refresh()
            panelFocused = true
        }
        .onChange(of: panel.viewMode) { _, _ in
            menu = DropdownInteraction()
            measurement = PanelMeasurement()
        }
        .onChange(of: controller.busyActions) { _, _ in
            deliverPendingPick()
        }
        .onChange(of: a11yFocus) { _, newValue in
            if let newValue { current = newValue }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("Toggle")
                .font(.callout.weight(.semibold))
            viewSwitch
            Spacer(minLength: 8)
            ForEach(HeaderChrome.actions, id: \.self) { action in
                headerButton(action)
            }
        }
    }

    private func headerButton(_ action: HeaderAction) -> some View {
        Button {
            HeaderDispatch.perform(
                action,
                openSettings: { openSettings() },
                terminate: { NSApp.terminate(nil) }
            )
        } label: {
            Image(systemName: action.symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(TileHighlightStyle(hovered: panel.hovered == .chrome(action)))
        .modifier(PanelHoverTrack(target: .chrome(action), panel: panel))
        .help(action.accessibilityLabel)
        .accessibilityLabel(action.accessibilityLabel)
        .modifier(CommandShortcut(enabled: isInteractive, key: KeyEquivalent(action.shortcut)))
        .disabled(!isInteractive)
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

    private var status: some View {
        HStack(spacing: 6) {
            if let caption = PanelChrome.refreshCaption {
                ProgressView().controlSize(.small)
                Text(caption)
            } else if !controller.busyActions.isEmpty {
                ProgressView().controlSize(.small)
                Text("Applying…")
            } else if let feedback = controller.feedback {
                Image(systemName: feedback.symbol)
                    .accessibilityHidden(true)
                Text(feedback.message)
                    .lineLimit(1)
                    .foregroundStyle(feedback.isError ? Color.red : Color.secondary)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var scrollTarget: String? {
        guard panel.viewMode == .list else { return nil }
        return PanelScrollTarget.visible(
            expandedID: menu.expandedID,
            highlight: highlight,
            focused: current
        )
    }

    private var showsStatus: Bool {
        PanelChrome.refreshCaption != nil || !controller.busyActions.isEmpty || controller.feedback != nil
    }

    private var controlsBlocked: Bool {
        PanelInteractivity.controlsBlocked(busyCount: controller.busyActions.count)
    }

    private var displayedIDs: [ToggleID] {
        panel.state.displayed(using: controller.toggleAvailability)
    }

    private var runs: [ToggleRun] {
        panel.state.sectionRuns(in: displayedIDs)
    }

    private var focusMap: PanelFocusMap {
        if panel.viewMode == .grid {
            return .grid(runs: runs, collapsed: panel.state.collapsed)
        }
        return .list(ids: displayedIDs)
    }

    private var expandedOptions: [DropdownOption] {
        guard let expandedID = menu.expandedID else { return [] }
        return ToggleActions.options(
            for: expandedID,
            controller: controller,
            menuMinutes: panel.state.keepAwakeMenu.menuMinutes
        )
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        guard isInteractive else { return .ignored }
        switch press.key {
        case .upArrow:
            if menu.expandedID != nil {
                highlight = MenuKeyboard.highlight(current: highlight, count: expandedOptions.count, delta: -1)
            } else {
                move(.up)
            }
            return .handled
        case .downArrow:
            if menu.expandedID != nil {
                highlight = MenuKeyboard.highlight(current: highlight, count: expandedOptions.count, delta: 1)
            } else {
                move(.down)
            }
            return .handled
        case .leftArrow:
            if menu.expandedID != nil {
                menu = DropdownInteraction()
                return .handled
            }
            guard panel.viewMode == .grid else { return .ignored }
            move(.left)
            return .handled
        case .rightArrow:
            if panel.viewMode == .list, menu.expandedID == nil, let id = focusedTile, id.hasDropdown {
                open(id)
                return .handled
            }
            guard panel.viewMode == .grid else { return .ignored }
            move(.right)
            return .handled
        case .escape:
            guard menu.expandedID != nil else { return .ignored }
            menu = DropdownInteraction()
            return .handled
        case .return:
            if menu.expandedID != nil {
                confirmHighlight()
                return .handled
            }
            if panel.viewMode == .list, let id = focusedTile, id.hasDropdown {
                open(id)
                return .handled
            }
            activateFocused()
            return .handled
        case .space:
            guard menu.expandedID == nil else { return .ignored }
            activateFocused()
            return .handled
        default:
            return .ignored
        }
    }

    private var focusedTile: ToggleID? {
        if case .tile(let id) = current { return id }
        return nil
    }

    private func move(_ direction: FocusDirection) {
        current = focusMap.moved(current, direction: direction)
        a11yFocus = current
    }

    private func open(_ id: ToggleID) {
        let options = ToggleActions.options(
            for: id,
            controller: controller,
            menuMinutes: panel.state.keepAwakeMenu.menuMinutes
        )
        guard !options.isEmpty else { return }
        if menu.expandedID != id {
            menu.toggle(id)
        }
        current = .tile(id)
        highlight = options.firstIndex { $0.isSelected } ?? 0
        a11yFocus = .tile(id)
    }

    private func toggleExpanded(_ id: ToggleID) {
        menu.toggle(id)
        guard menu.expandedID == id else { return }
        let options = ToggleActions.options(
            for: id,
            controller: controller,
            menuMinutes: panel.state.keepAwakeMenu.menuMinutes
        )
        highlight = options.firstIndex { $0.isSelected } ?? 0
        current = .tile(id)
        a11yFocus = .tile(id)
    }

    private func confirmHighlight() {
        guard let expandedID = menu.expandedID, expandedOptions.indices.contains(highlight) else { return }
        pick(expandedID, expandedOptions[highlight])
    }

    private func pick(_ id: ToggleID, _ option: DropdownOption) {
        guard menu.closeForPick(id) else { return }
        guard controller.toggleAvailability.isEnabled(id) else { return }
        let request = DeferredPick(id: id, optionID: option.id)
        let queued = PickQueue.enqueue(request, onto: pendingPicks, acceptsActions: acceptsActions)
        if queued.isEmpty {
            ToggleActions.apply(option, for: id, controller: controller)
        } else {
            pendingPicks = queued
        }
        current = .tile(id)
        a11yFocus = .tile(id)
    }

    private var acceptsActions: Bool {
        ActionGate.accepts(busyCount: controller.busyActions.count)
    }

    private func deliverPendingPick() {
        guard acceptsActions, !pendingPicks.isEmpty else { return }
        let pendingPick = pendingPicks.removeFirst()
        let options = ToggleActions.options(
            for: pendingPick.id,
            controller: controller,
            menuMinutes: panel.state.keepAwakeMenu.menuMinutes
        )
        guard let option = options.first(where: { $0.id == pendingPick.optionID }) else {
            deliverPendingPick()
            return
        }
        ToggleActions.apply(option, for: pendingPick.id, controller: controller)
        if acceptsActions {
            deliverPendingPick()
        }
    }

    private func activateFocused() {
        switch current {
        case .section(let section, _):
            panel.toggleCollapsed(section)
        case .tile(let id):
            guard controller.toggleAvailability.isEnabled(id), !controlsBlocked else { return }
            ToggleActions.trigger(id, controller: controller)
        case nil:
            current = focusMap.moved(nil, direction: .down)
            a11yFocus = current
        }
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
            .scrollIndicators(.hidden)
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
    static let defaultValue = CGSize(width: 340, height: 1)
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next.height > 1 {
            value = next
        }
    }
}
