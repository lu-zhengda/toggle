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

struct SettingsPreviewState: Equatable, Sendable {
    var viewMode: PanelViewMode
    var rows: [SettingsOrderRow]
    var visibleOrder: [ToggleID]
}

enum SettingsPreview {
    static func make(
        state: TogglePanelState,
        availability: ToggleAvailability
    ) -> SettingsPreviewState {
        let visibleOrder = state.displayed(using: availability)
        let visible = Set(visibleOrder)
        let rows = state.order.map { id in
            SettingsOrderRow(
                id: id,
                visible: state.isVisible(id),
                shownInPreview: visible.contains(id)
            )
        }
        return SettingsPreviewState(
            viewMode: state.viewMode,
            rows: rows,
            visibleOrder: visibleOrder
        )
    }
}
