import Foundation

/// Drops a settings snapshot that started before a newer refresh or edit.
struct SettingsRefresh: Equatable {
    private(set) var generation = 0

    mutating func begin() -> Int {
        generation += 1
        return generation
    }

    func accepts(_ generation: Int) -> Bool {
        self.generation == generation
    }
}

struct SettingsProbeResult: Sendable, Equatable {
    var launchEnabled: Bool
    var launchStatus: String?
    var accessibilityGranted: Bool
    var automationStatus: Int32
    var bluetoothWarningSuppressed: Bool
}

enum SettingsPage: String, CaseIterable, Hashable, Identifiable, Sendable {
    case toggles
    case general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .toggles: "Toggles"
        case .general: "General"
        }
    }

    var symbol: String {
        switch self {
        case .toggles: "switch.2"
        case .general: "gearshape.fill"
        }
    }
}

enum VisibilityMark {
    static func symbol(isVisible: Bool) -> String {
        isVisible ? "eye" : "eye.slash"
    }
}

enum DurationChipEdit: Equatable, Sendable {
    case shown(Bool)
    case makeDefault
}

enum DurationChip {
    static func edit(
        minutes: Int,
        menu: KeepAwakeMenuConfiguration,
        prefersDefault: Bool
    ) -> DurationChipEdit {
        if prefersDefault { return .makeDefault }
        if minutes == menu.defaultMinutes { return .shown(true) }
        return .shown(!menu.enabled.contains(minutes))
    }

    static func applying(
        _ edit: DurationChipEdit,
        minutes: Int,
        to state: TogglePanelState
    ) -> TogglePanelState {
        switch edit {
        case .shown(let shown):
            state.settingKeepAwakeShown(minutes, shown)
        case .makeDefault:
            state.settingKeepAwakeDefault(minutes)
        }
    }
}

enum KeepAwakePresentation {
    static func chipTitle(_ duration: KeepAwakeDuration) -> String {
        switch duration {
        case .fifteen: "15 min"
        case .thirty: "30 min"
        case .oneHour: "1 hr"
        case .twoHours: "2 hr"
        case .fiveHours: "5 hr"
        case .indefinite: "∞"
        }
    }

    static func preventTitle(_ mode: KeepAwakeMode) -> String {
        switch mode {
        case .systemSleep: "System"
        case .displaySleep: "Display"
        case .both: "Both"
        }
    }
}

enum UpdateStatusLabel {
    static func text(status: String?, isChecking: Bool) -> String {
        if isChecking { return "Checking…" }
        guard let status, !status.isEmpty else { return "Check" }
        if status.hasPrefix("Up to date") { return "Up to date" }
        return status
    }

    static func opensRelease(_ status: String?) -> Bool {
        status?.hasPrefix("Update available") == true
    }
}

struct SettingsOrderRow: Equatable, Sendable, Identifiable {
    var id: ToggleID
    var visible: Bool
    var shownInPreview: Bool
}

enum LayoutGroup: Hashable, Sendable {
    case favorites
    case section(ToggleSection)
    case more

    var title: String {
        switch self {
        case .favorites: "Favorites"
        case .section(let section): section.title
        case .more: "More Actions"
        }
    }
}

struct SettingsGroup: Identifiable, Equatable, Sendable {
    var id: LayoutGroup
    var rows: [SettingsOrderRow]
}

struct SettingsPreviewState: Equatable, Sendable {
    var viewMode: PanelViewMode
    var groups: [SettingsGroup]
    var visibleOrder: [ToggleID]
    var rows: [SettingsOrderRow] { groups.flatMap(\.rows) }
}

enum SettingsPreview {
    static func make(
        state: TogglePanelState,
        availability: ToggleAvailability
    ) -> SettingsPreviewState {
        let runs = state.panelRuns(using: availability).filter {
            state.viewMode == .list || !state.collapsed.contains($0.section)
        }
        let visibleOrder = state.favorites + runs.flatMap(\.ids)
        let visible = Set(visibleOrder)
        func group(_ key: LayoutGroup, _ ids: [ToggleID]) -> SettingsGroup {
            SettingsGroup(id: key, rows: ids.map { id in
                SettingsOrderRow(id: id, visible: state.isVisible(id), shownInPreview: visible.contains(id))
            })
        }
        var groups = [group(.favorites, state.favorites)]
        for run in state.catalogRuns {
            let ids = run.ids.filter { !state.favorites.contains($0) }
            if !ids.isEmpty { groups.append(group(.section(run.section), ids)) }
        }
        groups.append(group(.more, state.order.filter(\.inMoreMenu)))
        return SettingsPreviewState(
            viewMode: state.viewMode,
            groups: groups,
            visibleOrder: visibleOrder
        )
    }
}

extension TogglePanelState {
    var editableSections: [ToggleSection] {
        catalogRuns.filter { run in run.ids.contains { !favorites.contains($0) } }.map(\.section)
    }

    mutating func moveSection(_ section: ToggleSection, by offset: Int) {
        let sections = editableSections
        guard let index = sections.firstIndex(of: section), sections.indices.contains(index + offset) else { return }
        var runs = catalogRuns
        guard let from = runs.firstIndex(where: { $0.section == section }),
              let to = runs.firstIndex(where: { $0.section == sections[index + offset] }) else { return }
        runs.swapAt(from, to)
        order = runs.flatMap(\.ids) + order.filter(\.inMoreMenu)
    }

    func neighbor(of id: ToggleID, by delta: Int) -> ToggleID? {
        let ids: [ToggleID]
        if favorites.contains(id) {
            ids = favorites
        } else if id.inMoreMenu {
            ids = order.filter(\.inMoreMenu)
        } else {
            ids = pinnable.filter { $0.section == id.section }
        }
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + delta) else { return nil }
        return ids[index + delta]
    }

    mutating func moveRow(_ source: ToggleID, onto target: ToggleID) -> Bool {
        guard source != target else { return false }
        if let index = favorites.firstIndex(of: target), !source.inMoreMenu {
            pin(source, at: index)
            return true
        }
        guard source.section == target.section, source.inMoreMenu == target.inMoreMenu else { return false }
        favorites.removeAll { $0 == source }
        order = catalogRuns.flatMap(\.ids) + order.filter(\.inMoreMenu)
        self = moving(source, toIndexOf: target)
        return true
    }
}
