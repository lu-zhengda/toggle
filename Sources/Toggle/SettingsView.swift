import SwiftUI

struct SettingsView: View {
    @ObservedObject var controller: SystemController
    @ObservedObject var panel: TogglePanelModel
    @State private var page: SettingsPage
    @State private var selectedID: ToggleID?
    @State private var showPreview = false
    @AppStorage(LinkRunner.enabledKey) private var linksEnabled = LinkRunner.defaultEnabled

    init(controller: SystemController, panel: TogglePanelModel, initialPage: SettingsPage = .toggles) {
        self.controller = controller
        self.panel = panel
        _page = State(initialValue: initialPage)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 930, minHeight: 560)
        .onAppear {
            Task { @MainActor in
                await Task.yield()
                showPreview = true
                refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.refreshSettings()
            controller.refresh()
        }
        .onChange(of: page) { _, newPage in
            if newPage == .general { controller.refreshSettings() }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(SettingsPage.allCases) { item in
                Button {
                    page = item
                } label: {
                    sidebarLabel(item)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(page == item ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, 16)
        .frame(width: 158)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.primary.opacity(0.04))
    }

    private func sidebarLabel(_ item: SettingsPage) -> some View {
        HStack(spacing: 10) {
            sidebarTile(item)
            Text(item.title)
                .font(.system(size: 13, weight: page == item ? .semibold : .regular))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background {
            if page == item {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.10))
            }
        }
    }

    private func sidebarTile(_ item: SettingsPage) -> some View {
        let color: Color = item == .toggles ? .blue : .gray
        return Image(systemName: item.symbol)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [color, color.opacity(0.72)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }
    }

    @ViewBuilder
    private var detail: some View {
        switch page {
        case .toggles:
            togglesPage
        case .general:
            generalPage
        }
    }

    private var togglesPage: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("Layout").font(.headline)
                    Spacer()
                    viewModePicker
                    layoutMenu
                }
                .frame(height: 28)
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(preview.groups) { group in
                            settingsGroup(group)
                        }
                    }
                    .padding(.trailing, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 10) {
                Text("Preview").font(.headline).frame(height: 28)
                previewPane
            }
            .frame(width: ContentView.width)
        }
        .padding(20)
    }

    private var viewModePicker: some View {
        Picker("Default view", selection: viewMode) {
            ForEach(PanelViewMode.allCases) { mode in
                Label(
                    mode == .grid ? "Grid" : "List",
                    systemImage: mode == .grid ? "square.grid.2x2" : "list.bullet"
                )
                .tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 140)
        .accessibilityLabel("Default view")
    }

    private var layoutMenu: some View {
        Menu {
            Button("Move Up") { moveSelected(by: -1) }
                .keyboardShortcut(.upArrow, modifiers: [.option, .command])
                .disabled(!canMoveSelection(-1))
            Button("Move Down") { moveSelected(by: 1) }
                .keyboardShortcut(.downArrow, modifiers: [.option, .command])
                .disabled(!canMoveSelection(1))
            Divider()
            Button("Restore Default Layout") { panel.restoreOrderAndVisibility() }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 28, height: 28)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .modifier(OptionHelp(title: "Layout Options"))
    }

    private func canMoveSelection(_ delta: Int) -> Bool {
        selectedID.flatMap { panel.state.neighbor(of: $0, by: delta) } != nil
    }

    private func moveSelected(by delta: Int) {
        guard let selectedID else { return }
        panel.moveRow(selectedID, by: delta)
    }

    private var preview: SettingsPreviewState {
        SettingsPreview.make(state: panel.state, availability: controller.toggleAvailability)
    }

    private func settingsGroup(_ group: SettingsGroup) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text(group.id.title).font(.callout.weight(.semibold))
                if group.id == .favorites {
                    Text("\(group.rows.count) of \(TogglePanelState.favoriteLimit)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if case .section(let section) = group.id {
                    if panel.viewMode == .grid {
                        let collapsed = panel.state.collapsed.contains(section)
                        Button {
                            panel.toggleCollapsed(section)
                        } label: {
                            Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .modifier(OptionHelp(title: "\(collapsed ? "Expand" : "Collapse") \(section.title) in Grid"))
                    }
                    sectionMove(section, offset: -1)
                    sectionMove(section, offset: 1)
                }
            }
            .frame(height: 24)
            .padding(.horizontal, 6)
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
            card {
                ForEach(group.rows) { row in
                    orderRow(row)
                    if row.id != group.rows.last?.id { hairline }
                }
                if group.id == .favorites, group.rows.count < TogglePanelState.favoriteLimit {
                    Menu {
                        ForEach(panel.state.pinnable) { id in
                            Button(id.title) { panel.pin(id) }
                        }
                    } label: {
                        Label("Add Favorite", systemImage: "plus.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .contentShape(Rectangle())
                    .dropDestination(for: String.self) { items, _ in
                        guard let raw = items.first, let id = ToggleID(rawValue: raw),
                              panel.state.pinnable.contains(id) else { return false }
                        panel.pin(id)
                        return true
                    }
                }
            }
        }
    }

    private func sectionMove(_ section: ToggleSection, offset: Int) -> some View {
        let sections = panel.state.editableSections
        let index = sections.firstIndex(of: section) ?? 0
        return Button {
            panel.moveSection(section, by: offset)
        } label: {
            Image(systemName: offset < 0 ? "arrow.up" : "arrow.down")
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .modifier(OptionHelp(title: "Move \(section.title) \(offset < 0 ? "Up" : "Down")"))
        .disabled(!sections.indices.contains(index + offset))
    }

    private func orderRow(_ row: SettingsOrderRow) -> some View {
        let id = row.id
        let available = controller.toggleAvailability.isEnabled(id)
        let visible = row.visible
        return HStack(spacing: 8) {
            if let index = panel.state.favorites.firstIndex(of: id) {
                Text("\(index + 1)").font(.caption.monospacedDigit().weight(.medium))
                    .frame(width: 14).foregroundStyle(.secondary)
            } else {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11))
                    .frame(width: 14)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            ToggleGlyph(symbol: id.symbol(isOn: false), size: 11)
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(visible && available ? id.activeTint : .gray, in: Circle())
                .accessibilityHidden(true)
            Text(id.title)
                .font(.system(size: 13))
                .lineLimit(1)
                .foregroundStyle(visible ? Color.primary : Color.secondary)
            Spacer(minLength: 0)
            if !available {
                Text("Unavailable").foregroundStyle(.secondary).font(.caption2).lineLimit(1)
            }
            if !id.inMoreMenu { PinButton(panel: panel, id: id) }
            Button {
                panel.setVisible(id, !visible)
            } label: {
                Image(systemName: VisibilityMark.symbol(isVisible: visible))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(visible ? Color.accentColor : Color.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(OptionHelp(title: visible ? "Hide \(id.title)" : "Show \(id.title)"))
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 36)
        .background(selectedID == id ? Color.accentColor.opacity(0.12) : Color.clear)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { selectedID = id })
        .draggable(id.rawValue)
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first, let source = ToggleID(rawValue: raw),
                  panel.moveRow(source, onto: id) else { return false }
            selectedID = source
            return true
        }
        .contextMenu {
            if !id.inMoreMenu {
                FavoriteCommands(panel: panel, id: id)
                Divider()
            }
            Button("Move Up") { panel.moveRow(id, by: -1) }
                .disabled(panel.state.neighbor(of: id, by: -1) == nil)
            Button("Move Down") { panel.moveRow(id, by: 1) }
                .disabled(panel.state.neighbor(of: id, by: 1) == nil)
            LinkCommands(id: id)
        }
        .accessibilityAction(named: "Move up") { panel.moveRow(id, by: -1) }
        .accessibilityAction(named: "Move down") { panel.moveRow(id, by: 1) }
    }

    private var previewPane: some View {
        Group {
            if showPreview {
                SettingsPanelPreview(controller: controller, panel: panel)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var generalPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("General").font(.headline)
                card {
                    launchRow
                    hairline
                    labeledRow(symbol: "keyboard", title: "Open Toggle") {
                        ShortcutRecorder(registration: .shared)
                    }
                    if controller.energy.isSupported {
                        hairline
                        labeledRow(symbol: controller.energy.symbol, title: controller.energy.title) {
                            EnergySwitch(monitor: controller.energy)
                        }
                    }
                    hairline
                    labeledRow(symbol: "link", title: "Links") {
                        Toggle("Links", isOn: $linksEnabled)
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .help("Allow toggle:// links")
                    }
                }
                Text("Permissions").font(.headline)
                card {
                    permissionRow(
                        symbol: "accessibility",
                        title: "Accessibility",
                        controls: "Do Not Disturb",
                        value: controller.accessibilityGranted ? "Granted" : "Needed",
                        granted: controller.accessibilityGranted,
                        action: controller.openAccessibilitySettings
                    )
                    hairline
                    permissionRow(
                        symbol: "gearshape.2",
                        title: "Automation",
                        controls: "Dark Mode, Mute, Finder",
                        value: controller.automationAccess.title,
                        granted: controller.automationAccess == .allowed,
                        action: controller.openAutomationSettings
                    )
                    if controller.bluetoothWarningSuppressed {
                        hairline
                        labeledRow(symbol: "dot.radiowaves.left.and.right", title: "Bluetooth warning") {
                            Button("Re-enable") { controller.resetBluetoothWarning() }
                                .buttonStyle(.borderless)
                        }
                    }
                }
                Text("Keep Awake").font(.headline)
                card {
                    labeledRow(symbol: "timer", title: "Default duration") {
                        Picker("Default duration", selection: Binding(
                            get: { panel.state.keepAwakeMenu.defaultMinutes },
                            set: { applyChip(.makeDefault, minutes: $0) }
                        )) {
                            ForEach(KeepAwakeDuration.allCases) { duration in
                                Text(duration.title).tag(duration.rawValue)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 154)
                    }
                    hairline
                    labeledRow(symbol: "list.bullet", title: "Timer menu") {
                        durationChips
                    }
                    hairline
                    labeledRow(symbol: "moon.zzz", title: "Prevent") {
                        Picker("Prevent", selection: $controller.keepAwakeMode) {
                            ForEach(KeepAwakeMode.allCases) { mode in
                                Text(KeepAwakePresentation.preventTitle(mode)).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 220)
                        .accessibilityLabel("Prevent")
                    }
                }
                Text("About").font(.headline)
                card {
                    labeledRow(symbol: "info.circle", title: "Version") {
                        Text(controller.appVersionLabel)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    hairline
                    Button {
                        if UpdateStatusLabel.opensRelease(controller.updateStatus) {
                            controller.openLatestReleasePage()
                        } else {
                            controller.checkForUpdates()
                        }
                    } label: {
                        labeledRow(symbol: "arrow.triangle.2.circlepath", title: "Updates") {
                            Text(UpdateStatusLabel.text(
                                status: controller.updateStatus,
                                isChecking: controller.isCheckingForUpdates
                            ))
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(controller.isCheckingForUpdates)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(24)
        }
    }

    private var launchRow: some View {
        labeledRow(symbol: "power", title: "Launch at Login") {
            if let status = controller.launchAtLoginStatus {
                Button {
                    controller.openLoginItemsSettings()
                } label: {
                    statusPill(status, tint: .orange)
                }
                .buttonStyle(.plain)
            }
            Toggle("Launch at Login", isOn: Binding(
                get: { controller.launchAtLogin },
                set: { controller.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.switch)
            .labelsHidden()
        }
    }

    private func permissionRow(
        symbol: String,
        title: String,
        controls: String,
        value: String,
        granted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            labeledRow(symbol: symbol, title: title) {
                Text(controls).font(.callout).foregroundStyle(.secondary)
                statusPill(value, tint: granted ? .green : .orange)
                Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .help("Open \(title) Settings for \(controls)")
        .accessibilityHint("Open \(title) Settings for \(controls)")
    }

    private var durationChips: some View {
        HStack(spacing: 8) {
            ForEach(KeepAwakeDuration.allCases) { duration in
                durationChip(duration)
            }
        }
    }

    private func durationChip(_ duration: KeepAwakeDuration) -> some View {
        let minutes = duration.rawValue
        let menu = panel.state.keepAwakeMenu
        let shown = menu.enabled.contains(minutes)
        let isDefault = menu.defaultMinutes == minutes
        return Button {
            applyChip(
                DurationChip.edit(minutes: minutes, menu: menu, prefersDefault: false),
                minutes: minutes
            )
        } label: {
            HStack(spacing: 4) {
                if isDefault {
                    Image(systemName: "star.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                }
                Text(KeepAwakePresentation.chipTitle(duration))
                    .font(.system(size: 12, weight: shown ? .semibold : .regular))
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background {
                Capsule().fill(shown ? Color.accentColor.opacity(0.18) : Color.clear)
            }
            .overlay {
                Capsule().strokeBorder(
                    shown ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.18),
                    lineWidth: 1
                )
            }
            .foregroundStyle(shown ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.plain)
        .help(isDefault ? "Default duration" : "\(shown ? "Hide" : "Show") \(duration.title) in Timer menu")
        .contextMenu {
            Button("Default") {
                applyChip(.makeDefault, minutes: minutes)
            }
        }
        .accessibilityLabel(duration.title)
        .accessibilityValue(isDefault ? "Default" : (shown ? "Shown" : "Hidden"))
    }

    private func applyChip(_ edit: DurationChipEdit, minutes: Int) {
        switch edit {
        case .shown(let shown):
            panel.setKeepAwakeShown(minutes, shown)
        case .makeDefault:
            panel.setKeepAwakeDefault(minutes)
            controller.defaultKeepAwakeMinutes = panel.state.keepAwakeMenu.defaultMinutes
        }
    }

    private func labeledRow<Trailing: View>(
        symbol: String,
        title: String,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            Text(title)
                .font(.system(size: 13))
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 40)
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            }
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 1)
            .padding(.leading, 14)
    }

    private var viewMode: Binding<PanelViewMode> {
        Binding(
            get: { panel.viewMode },
            set: { panel.viewMode = $0 }
        )
    }

    private func refresh() {
        controller.refreshSettings()
        controller.refresh()
        let minutes = panel.state.keepAwakeMenu.defaultMinutes
        if controller.defaultKeepAwakeMinutes != minutes {
            controller.defaultKeepAwakeMinutes = minutes
        }
    }

    private func statusPill(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(0.18)))
            .foregroundStyle(tint)
    }
}

struct SettingsPanelPreview: View {
    @ObservedObject var controller: SystemController
    @ObservedObject var panel: TogglePanelModel
    var frameStore: PanelFrameStore? = nil
    @State private var natural = PreviewSizeKey.defaultValue

    var body: some View {
        GeometryReader { geo in
            let scale = PanelPreviewLayout.scale(natural: natural, available: geo.size)
            ContentView(
                controller: controller,
                panel: panel,
                isInteractive: false,
                maxScrollHeight: 4000,
                frameStore: frameStore
            )
                .fixedSize()
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: PreviewSizeKey.self, value: proxy.size)
                    }
                }
                .scaleEffect(scale, anchor: .topLeading)
                .frame(
                    width: natural.width * scale,
                    height: natural.height * scale,
                    alignment: .topLeading
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onPreferenceChange(PreviewSizeKey.self) { size in
            guard size.width > 1, size.height > 1 else { return }
            guard abs(size.width - natural.width) > 1 || abs(size.height - natural.height) > 1 else { return }
            natural = size
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct PreviewSizeKey: PreferenceKey {
    static let defaultValue = CGSize(width: GridTileLabel.defaultPanelWidth, height: 592)
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next.width > 1, next.height > 1 {
            value = next
        }
    }
}
