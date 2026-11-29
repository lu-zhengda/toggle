import SwiftUI

struct SettingsView: View {
    @ObservedObject var controller: SystemController
    @ObservedObject var panel: TogglePanelModel
    @State private var page: SettingsPage = .toggles
    @State private var selectedID: ToggleID?
    @State private var showPreview = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 1040, minHeight: 720)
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
        .frame(width: 200)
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
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    viewModePicker
                    layoutMenu
                    Spacer(minLength: 0)
                }
                ScrollView {
                    orderCard
                }
                .scrollIndicators(.hidden)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            previewPane
        }
        .padding(24)
    }

    private var viewModePicker: some View {
        Picker("Default view", selection: viewMode) {
            ForEach(PanelViewMode.allCases) { mode in
                Label(
                    mode == .grid ? "Grid" : "List",
                    systemImage: mode == .grid ? "square.grid.2x2" : "list.bullet"
                )
                .labelStyle(.iconOnly)
                .tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 120)
        .accessibilityLabel("Default view")
    }

    private var layoutMenu: some View {
        Menu {
            Button("Move Up") { moveSelected(by: -1) }
                .keyboardShortcut(.upArrow, modifiers: [.option, .command])
                .disabled(selectedID == nil)
            Button("Move Down") { moveSelected(by: 1) }
                .keyboardShortcut(.downArrow, modifiers: [.option, .command])
                .disabled(selectedID == nil)
            Divider()
            Button("Restore Default") { panel.restoreOrderAndVisibility() }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Layout")
    }

    private func moveSelected(by delta: Int) {
        guard let selectedID else { return }
        if delta < 0 {
            panel.moveUp(selectedID)
        } else {
            panel.moveDown(selectedID)
        }
    }

    private var orderCard: some View {
        VStack(spacing: 0) {
            ForEach(preview.rows) { row in
                orderRow(row)
                if row.id != preview.rows.last?.id {
                    hairline
                }
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        }
    }

    private var preview: SettingsPreviewState {
        SettingsPreview.make(state: panel.state, availability: controller.toggleAvailability)
    }

    private func orderRow(_ row: SettingsOrderRow) -> some View {
        let id = row.id
        let visible = row.visible
        let available = controller.toggleAvailability.isDisplayed(id)
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            ZStack {
                Circle().fill(Color.gray.opacity(0.35))
                if visible {
                    Circle().fill(id.activeTint)
                }
            }
            .frame(width: 22, height: 22)
            .overlay {
                ToggleGlyph(symbol: id.symbol(isOn: false), size: 11)
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
            Text(id.title)
                .font(.system(size: 13))
                .lineLimit(1)
            if id.hasDropdown {
                Image(systemName: ChevronMark.symbol)
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 4)
            Button {
                panel.setVisible(id, !visible)
            } label: {
                Image(systemName: VisibilityMark.symbol(isVisible: visible))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(visible ? Color.accentColor : Color.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(visible ? "Hide \(id.title)" : "Show \(id.title)")
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .opacity(visible && available ? 1 : 0.45)
        .background(selectedID == id ? Color.accentColor.opacity(0.12) : Color.clear)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { selectedID = id })
        .draggable(id.rawValue)
        .dropDestination(for: String.self) { items, _ in
            guard let raw = items.first, let source = ToggleID(rawValue: raw) else { return false }
            panel.move(source, toIndexOf: id)
            selectedID = source
            return true
        }
        .contextMenu {
            Button("Move Up") { panel.moveUp(id) }
            Button("Move Down") { panel.moveDown(id) }
            Button("Restore Default") { panel.restoreOrderAndVisibility() }
        }
        .accessibilityAction(named: "Move up") { panel.moveUp(id) }
        .accessibilityAction(named: "Move down") { panel.moveDown(id) }
    }

    private var previewPane: some View {
        Group {
            if showPreview {
                SettingsPanelPreview(controller: controller, panel: panel)
            } else {
                Color.clear
            }
        }
        .frame(width: 280, height: 560)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var generalPage: some View {
        ScrollView {
            VStack(spacing: 16) {
                card {
                    launchRow
                    hairline
                    permissionRow(
                        symbol: "accessibility",
                        title: "Accessibility",
                        value: controller.accessibilityGranted ? "Granted" : "Needed",
                        granted: controller.accessibilityGranted,
                        action: controller.openAccessibilitySettings
                    )
                    hairline
                    permissionRow(
                        symbol: "gearshape.2",
                        title: "Automation",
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
                card {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: "cup.and.saucer.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(.brown)
                                .frame(width: 20)
                            Text("Keep Awake")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        durationChips
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
        .scrollIndicators(.hidden)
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
        value: String,
        granted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            labeledRow(symbol: symbol, title: title) {
                statusPill(value, tint: granted ? .green : .orange)
            }
        }
        .buttonStyle(.plain)
    }

    private var durationChips: some View {
        HStack(spacing: 8) {
            ForEach(KeepAwakeDuration.allCases) { duration in
                durationChip(duration)
            }
            Spacer(minLength: 0)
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
        .contextMenu {
            Button("Default") {
                applyChip(.makeDefault, minutes: minutes)
            }
        }
        .accessibilityLabel(KeepAwakePresentation.chipTitle(duration))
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
        if selectedID == nil { selectedID = panel.state.order.first }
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
    @State private var natural = CGSize(width: 340, height: 640)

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
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
    static let defaultValue = CGSize(width: 340, height: 640)
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next.width > 1, next.height > 1 {
            value = next
        }
    }
}
