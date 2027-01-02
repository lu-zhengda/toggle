import XCTest
@testable import Toggle

final class SettingsPageTests: XCTestCase {
    @MainActor
    func testLayoutSelectionUsesExistingPreferenceAndUpdatesPreview() throws {
        let suite = "LayoutTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("list", forKey: "panelViewMode")
        let panel = TogglePanelModel(defaults: defaults)
        let settings = SettingsView(controller: SystemController(), panel: panel)
        XCTAssertEqual(settings.layoutSelection.wrappedValue, .list)
        for mode in [PanelViewMode.grid, .list] {
            settings.layoutSelection.wrappedValue = mode
            XCTAssertEqual(panel.viewMode, mode)
            XCTAssertEqual(SettingsPreview.make(state: panel.state, availability: .all).viewMode, mode)
            XCTAssertEqual(TogglePanelModel(defaults: defaults).viewMode, mode)
        }
    }

    func testSidebarIsTogglesThenGeneral() {
        XCTAssertEqual(SettingsPage.allCases.map(\.title), ["Toggles", "General"])
        XCTAssertEqual(SettingsPage.toggles.symbol, "switch.2")
        XCTAssertEqual(SettingsPage.general.symbol, "gearshape.fill")
        XCTAssertNil(SettingsPage(rawValue: "keepAwake"))
    }

    func testPreviewFollowsOrderVisibilityAndViewMode() {
        var state = TogglePanelState.standard
        state.viewMode = .list
        state = state.settingVisible(.wifi, false).moving(.bluetooth, toIndexOf: .wifi)
        var availability = ToggleAvailability.all
        availability.airPodsAvailable = false
        let preview = SettingsPreview.make(state: state, availability: availability)
        XCTAssertEqual(preview.viewMode, .list)
        XCTAssertEqual(preview.visibleOrder, state.favorites + state.panelRuns(using: availability).flatMap(\.ids))
        XCTAssertEqual(preview.visibleOrder.dropFirst(state.favorites.count).first, .bluetooth)
        XCTAssertFalse(preview.visibleOrder.contains(.wifi))
        XCTAssertFalse(preview.visibleOrder.contains(.airPods))
        XCTAssertEqual(preview.groups.first?.id, .favorites)
        XCTAssertEqual(preview.groups.last?.id, .more)
        XCTAssertEqual(preview.groups.first { $0.id == .section(.connectivity) }?.rows.first?.id, .bluetooth)
        let wifi = preview.rows.first { $0.id == .wifi }
        XCTAssertEqual(wifi?.visible, false)
        XCTAssertEqual(wifi?.shownInPreview, false)
        let airPods = preview.rows.first { $0.id == .airPods }
        XCTAssertEqual(airPods?.visible, true)
        XCTAssertEqual(airPods?.shownInPreview, false)
    }

    @MainActor
    func testEyeTogglePersistsVisibility() throws {
        let defaults = try freshDefaults()
        let model = TogglePanelModel(defaults: defaults)
        XCTAssertEqual(VisibilityMark.symbol(isVisible: true), "eye")
        model.setVisible(.wifi, false)
        XCTAssertEqual(
            VisibilityMark.symbol(isVisible: model.state.isVisible(.wifi)),
            "eye.slash"
        )
        let hidden = TogglePanelModel(defaults: defaults)
        XCTAssertFalse(hidden.state.isVisible(.wifi))
        hidden.setVisible(.wifi, true)
        XCTAssertTrue(TogglePanelModel(defaults: defaults).state.isVisible(.wifi))
        XCTAssertEqual(VisibilityMark.symbol(isVisible: true), "eye")
    }

    @MainActor
    func testReorderPersistsAcrossLaunch() throws {
        let defaults = try freshDefaults()
        let model = TogglePanelModel(defaults: defaults)
        model.move(from: IndexSet(integer: 0), to: 3)
        let expected = model.state.order
        XCTAssertEqual(expected.first, .bluetooth)
        XCTAssertEqual(TogglePanelModel(defaults: defaults).state.order, expected)
        let preview = SettingsPreview.make(state: model.state, availability: .all)
        XCTAssertEqual(preview.visibleOrder.dropFirst(model.state.favorites.count).first, .bluetooth)
        XCTAssertEqual(preview.rows.map(\.id), model.state.favorites + model.state.pinnable + model.state.moreActions)
    }

    func testDurationChipTogglesVisibilityAndKeepsTheDefault() {
        var state = TogglePanelState.standard
        state = state.settingKeepAwakeDefault(60)
        let hideQuarter = DurationChip.edit(
            minutes: 15,
            menu: state.keepAwakeMenu,
            prefersDefault: false
        )
        state = DurationChip.applying(hideQuarter, minutes: 15, to: state)
        XCTAssertFalse(state.keepAwakeMenu.enabled.contains(15))
        let hideDefault = DurationChip.edit(
            minutes: 60,
            menu: state.keepAwakeMenu,
            prefersDefault: false
        )
        state = DurationChip.applying(hideDefault, minutes: 60, to: state)
        XCTAssertTrue(state.keepAwakeMenu.enabled.contains(60))
        XCTAssertEqual(state.keepAwakeMenu.defaultMinutes, 60)
        let makeDefault = DurationChip.edit(
            minutes: 120,
            menu: state.keepAwakeMenu,
            prefersDefault: true
        )
        state = DurationChip.applying(makeDefault, minutes: 120, to: state)
        XCTAssertEqual(state.keepAwakeMenu.defaultMinutes, 120)
        XCTAssertTrue(state.keepAwakeMenu.menuMinutes.contains(120))
        XCTAssertEqual(
            KeepAwakeDuration.allCases.map(KeepAwakePresentation.chipTitle),
            ["15 min", "30 min", "1 hr", "2 hr", "5 hr", "∞"]
        )
        XCTAssertEqual(KeepAwakePresentation.preventTitle(.systemSleep), "System")
        XCTAssertEqual(KeepAwakePresentation.preventTitle(.displaySleep), "Display")
        XCTAssertEqual(KeepAwakePresentation.preventTitle(.both), "Both")
    }

    func testUpdateStatusLabelUsesShortLiveValues() {
        XCTAssertEqual(UpdateStatusLabel.text(status: nil, isChecking: false), "Check")
        XCTAssertEqual(UpdateStatusLabel.text(status: nil, isChecking: true), "Checking…")
        XCTAssertEqual(
            UpdateStatusLabel.text(status: "Up to date (1.5.1)", isChecking: false),
            "Up to date"
        )
        XCTAssertEqual(
            UpdateStatusLabel.text(status: "Update available: 1.5.2", isChecking: false),
            "Update available: 1.5.2"
        )
        XCTAssertEqual(
            UpdateStatusLabel.text(status: "Couldn't check", isChecking: false),
            "Couldn't check"
        )
        XCTAssertTrue(UpdateStatusLabel.opensRelease("Update available: 1.5.2"))
        XCTAssertFalse(UpdateStatusLabel.opensRelease("Up to date (1.5.1)"))
    }

    func testNewerSettingsReadReplacesAnOlderOne() {
        var refresh = SettingsRefresh()
        let first = refresh.begin()
        let edited = refresh.begin()
        XCTAssertFalse(refresh.accepts(first))
        XCTAssertTrue(refresh.accepts(edited))
        let next = refresh.begin()
        XCTAssertFalse(refresh.accepts(edited))
        XCTAssertTrue(refresh.accepts(next))
    }

    private func freshDefaults() throws -> UserDefaults {
        let suite = "ToggleSettingsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}
