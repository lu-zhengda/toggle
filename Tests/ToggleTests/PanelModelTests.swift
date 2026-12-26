import XCTest
@testable import Toggle

final class PanelModelTests: XCTestCase {
    func testCountdownDoesNotSkipAMinuteJustAboveTheBoundary() throws {
        let now = Date(timeIntervalSinceReferenceDate: 0)
        let deadline = now.addingTimeInterval(60.0005)
        XCTAssertEqual(KeepAwakeMenu.remainingMinutes(until: deadline, now: now), 2)
        let delay = try XCTUnwrap(KeepAwakeMenu.nextDisplayChange(until: deadline, now: now))
        XCTAssertEqual(delay, 0.0005, accuracy: 0.000001)
    }

    func testActionsJoinTheSharedOrderAndCanBeHidden() throws {
        XCTAssertEqual(ToggleSection.actions.title, "Actions")
        XCTAssertEqual(
            ToggleID.actionOrder,
            [.presentation, .screenSaver, .lockScreen, .sleepDisplay, .sleepNow, .clearClipboard, .ejectAllDisks, .emptyTrash]
        )
        XCTAssertEqual(Array(ToggleID.defaultOrder.suffix(ToggleID.actionOrder.count)), ToggleID.actionOrder)
        XCTAssertTrue(ToggleID.screenSaver.isMomentary)
        XCTAssertFalse(ToggleID.wifi.isMomentary)
        XCTAssertFalse(ToggleID.emptyTrash.hasDropdown)

        var state = TogglePanelState.standard
        state = state.moving(.emptyTrash, toIndexOf: .wifi).settingVisible(.clearClipboard, false)
        XCTAssertEqual(state.order.first, .emptyTrash)
        XCTAssertFalse(state.displayed(using: .all).contains(.clearClipboard))
        XCTAssertTrue(state.displayed(using: .all).contains(.screenSaver))

        let defaults = try freshDefaults()
        state.save(to: defaults)
        let loaded = TogglePanelState.load(from: defaults)
        XCTAssertEqual(loaded.order.first, .emptyTrash)
        XCTAssertTrue(loaded.hidden.contains(.clearClipboard))
        XCTAssertEqual(loaded.moreActions.first, .emptyTrash)
        XCTAssertEqual(loaded.panelRuns(using: .all).last?.section, .actions)
    }

    func testSavedOrderWithoutActionsGainsThemAtTheEnd() {
        let order = TogglePanelState.sanitizedOrder(["mute", "wifi"])
        XCTAssertEqual(Array(order.prefix(2)), [.mute, .wifi])
        XCTAssertEqual(Array(order.suffix(ToggleID.actionOrder.count)), ToggleID.actionOrder)
    }

    func testDefaultOrderCoversEveryToggleOnce() {
        XCTAssertEqual(ToggleID.defaultOrder.count, ToggleID.allCases.count)
        XCTAssertEqual(Set(ToggleID.defaultOrder), Set(ToggleID.allCases))
        XCTAssertEqual(ToggleID.lowPowerMode.gridTitle, "Low Power")
        XCTAssertTrue(ToggleID.mute.hasDropdown)
        XCTAssertFalse(ToggleID.wifi.hasDropdown)
    }

    func testLegacyKeepAwakeDefaultSurvivesWithoutNewPanelKeys() throws {
        let defaults = try freshDefaults()
        defaults.set(30, forKey: "defaultKeepAwakeMinutes")
        defaults.set("displaySleep", forKey: "keepAwakeMode")
        let state = TogglePanelState.load(from: defaults)
        XCTAssertEqual(state.viewMode, .grid)
        XCTAssertEqual(state.order, ToggleID.defaultOrder)
        XCTAssertTrue(state.hidden.isEmpty)
        XCTAssertEqual(state.collapsed, [.finderAndDock])
        XCTAssertEqual(state.keepAwakeMenu.defaultMinutes, 30)
        XCTAssertEqual(state.keepAwakeMenu.menuMinutes, KeepAwakeDuration.allMinutes)
        XCTAssertEqual(defaults.string(forKey: "keepAwakeMode"), "displaySleep")
    }

    func testFreshDefaultsUseGridFinderCollapsedAndEveryDuration() throws {
        let defaults = try freshDefaults()
        let state = TogglePanelState.load(from: defaults)
        XCTAssertEqual(state.viewMode, .grid)
        XCTAssertEqual(state.order, ToggleID.defaultOrder)
        XCTAssertTrue(state.hidden.isEmpty)
        XCTAssertEqual(state.collapsed, [.finderAndDock])
        XCTAssertEqual(state.keepAwakeMenu.menuMinutes, KeepAwakeDuration.allMinutes)
        XCTAssertEqual(state.keepAwakeMenu.defaultMinutes, 0)
    }

    func testOrderVisibilityViewModeAndCollapseRoundTrip() throws {
        let defaults = try freshDefaults()
        var state = TogglePanelState.standard
        state.viewMode = .list
        state = state.moving(.wifi, by: 1).settingVisible(.mute, false)
        state.collapsed = []
        state = state.settingKeepAwakeShown(15, false).settingKeepAwakeDefault(300)
        state.save(to: defaults)

        let loaded = TogglePanelState.load(from: defaults)
        XCTAssertEqual(loaded.viewMode, .list)
        XCTAssertEqual(Array(loaded.order.prefix(2)), [.bluetooth, .wifi])
        XCTAssertTrue(loaded.hidden.contains(.mute))
        XCTAssertTrue(loaded.collapsed.isEmpty)
        XCTAssertFalse(loaded.keepAwakeMenu.menuMinutes.contains(15))
        XCTAssertEqual(loaded.keepAwakeMenu.defaultMinutes, 300)
    }

    func testSanitizedOrderDropsUnknownAndDuplicatesAndAppendsMissing() {
        let order = TogglePanelState.sanitizedOrder(["mute", "nope", "mute", "wifi"])
        XCTAssertEqual(Array(order.prefix(2)), [.mute, .wifi])
        XCTAssertEqual(order.count, ToggleID.allCases.count)
        XCTAssertEqual(Set(order), Set(ToggleID.allCases))
    }

    func testInvalidViewModeFallsBackToGrid() throws {
        let defaults = try freshDefaults()
        defaults.set("tiles", forKey: "panelViewMode")
        XCTAssertEqual(TogglePanelState.load(from: defaults).viewMode, .grid)
    }

    func testMoveUpAtStartIsIgnoredAndMoveToIndexPlacesTheItem() {
        let start = TogglePanelState.standard
        XCTAssertEqual(start.moving(.wifi, by: -1).order, start.order)
        let moved = start.moving(.wifi, toIndexOf: .airPods)
        XCTAssertEqual(
            Array(moved.order.prefix(4)),
            [.bluetooth, .airDrop, .airPods, .wifi]
        )
        let fromEnd = start.moving(.airPods, toIndexOf: .wifi)
        XCTAssertEqual(fromEnd.order.first, .airPods)
    }

    func testIndexSetMoveMatchesRemovalBeforeInsertion() {
        let moved = TogglePanelState.standard.moving(from: IndexSet(integer: 0), to: 2)
        XCTAssertEqual(Array(moved.order.prefix(3)), [.bluetooth, .wifi, .airDrop])
    }

    func testRestoreOrderAndVisibilityKeepsViewModeAndCollapse() {
        var state = TogglePanelState.standard
        state.viewMode = .list
        state.collapsed = []
        state = state.moving(.dockAutohide, toIndexOf: .wifi).settingVisible(.stageManager, false)
        let restored = state.restoredOrderAndVisibility()
        XCTAssertEqual(restored.order, ToggleID.defaultOrder)
        XCTAssertTrue(restored.hidden.isEmpty)
        XCTAssertEqual(restored.viewMode, .list)
        XCTAssertTrue(restored.collapsed.isEmpty)
    }

    func testDisplayedHidesItemsAndOmitsEmptySections() {
        var state = TogglePanelState.standard
        state.hidden = [.stageManager, .hideDesktopIcons, .hiddenFiles, .fileExtensions, .dockAutohide]
        var availability = ToggleAvailability.all
        availability.airPodsAvailable = false
        availability.wifiAvailable = false
        let ids = state.displayed(using: availability)
        XCTAssertFalse(ids.contains(.airPods))
        XCTAssertFalse(ids.contains(.stageManager))
        XCTAssertTrue(ids.contains(.wifi))
        XCTAssertFalse(availability.isEnabled(.wifi))
        let runs = state.sectionRuns(in: ids)
        XCTAssertEqual(
            runs.map(\.section),
            [.connectivity, .displayAndSound, .focusAndPower, .actions]
        )
        XCTAssertEqual(runs[0].ids, [.wifi, .bluetooth, .airDrop])
        XCTAssertEqual(runs.last?.ids, ToggleID.actionOrder)
    }

    func testInterleavedOrderKeepsOneHeaderPerSection() {
        var state = TogglePanelState.standard
        state.order = [.darkMode, .wifi, .nightShift]
        let runs = state.sectionRuns(in: state.displayed(using: .all))
        XCTAssertEqual(
            runs.map(\.section),
            [.displayAndSound, .connectivity]
        )
    }

    func testKeepAwakeDefaultCannotBeHiddenAndEnablesOnSelection() {
        var menu = KeepAwakeMenuConfiguration.allEnabled(defaultMinutes: 60)
        menu = menu.settingShown(60, false)
        XCTAssertTrue(menu.enabled.contains(60))
        menu = menu.settingShown(15, false).settingDefault(300)
        XCTAssertFalse(menu.menuMinutes.contains(15))
        XCTAssertEqual(menu.defaultMinutes, 300)
        XCTAssertTrue(menu.menuMinutes.contains(300))
        XCTAssertEqual(menu.settingDefault(45).defaultMinutes, 300)
    }

    func testAirDropOptionsAndToggleMapping() {
        XCTAssertEqual(AirDropMenu.choices, ["Contacts Only", "Everyone", "Off"])
        let options = AirDropMenu.options(selected: "Everyone")
        XCTAssertEqual(options.first { $0.isSelected }?.id, "Everyone")
        XCTAssertEqual(AirDropMenu.toggledMode(current: "Off"), "Contacts Only")
        XCTAssertEqual(AirDropMenu.toggledMode(current: "Everyone"), "Off")
        let disabled = AirDropMenu.toggledMode(current: "Everyone")
        XCTAssertEqual(AirDropMenu.toggledMode(current: disabled), "Contacts Only")
        XCTAssertTrue(AirDropMenu.isOn("Contacts Only"))
        XCTAssertFalse(AirDropMenu.isOn("Off"))
    }

    func testKeepAwakeSelectionMappingAndValueText() {
        let options = KeepAwakeMenu.options(minutes: [15, 60, 0], isOn: true, chosenMinutes: 60)
        XCTAssertEqual(options.map(\.id), ["15", "60", "0"])
        XCTAssertEqual(options.first { $0.isSelected }?.title, "1 hour")
        let off = KeepAwakeMenu.options(minutes: [60, 0], isOn: false, chosenMinutes: 60)
        XCTAssertTrue(off.allSatisfy { !$0.isSelected })
        let indefinite = KeepAwakeMenu.options(minutes: [60, 0], isOn: true, chosenMinutes: nil)
        XCTAssertEqual(indefinite.first { $0.isSelected }?.id, "0")
        XCTAssertEqual(
            KeepAwakeMenu.valueText(isOn: true, remainingMinutes: 60, indefinite: false),
            "1 hr left"
        )
        XCTAssertEqual(
            KeepAwakeMenu.valueText(isOn: true, remainingMinutes: 61, indefinite: false),
            "1 hr 1 min left"
        )
        XCTAssertEqual(
            KeepAwakeMenu.valueText(isOn: true, remainingMinutes: 15, indefinite: false),
            "15 min left"
        )
        XCTAssertEqual(
            KeepAwakeMenu.valueText(isOn: true, remainingMinutes: nil, indefinite: true),
            "Indefinitely"
        )
        XCTAssertNil(KeepAwakeMenu.valueText(isOn: false, remainingMinutes: 60, indefinite: false))
        let now = Date(timeIntervalSinceReferenceDate: 0)
        XCTAssertEqual(
            KeepAwakeMenu.remainingMinutes(until: now.addingTimeInterval(3600), now: now),
            60
        )
        XCTAssertEqual(KeepAwakeMenu.remainingMinutes(until: now, now: now.addingTimeInterval(5)), 0)
        let deadline = now.addingTimeInterval(90)
        XCTAssertEqual(KeepAwakeMenu.remainingMinutes(until: deadline, now: now), 2)
        XCTAssertEqual(
            KeepAwakeMenu.remainingMinutes(until: deadline, now: now.addingTimeInterval(30)),
            1
        )
        XCTAssertEqual(KeepAwakeMenu.nextDisplayChange(until: deadline, now: now) ?? -1, 30, accuracy: 0.001)
        XCTAssertEqual(
            KeepAwakeMenu.nextDisplayChange(until: now.addingTimeInterval(120), now: now) ?? -1,
            60,
            accuracy: 0.001
        )
        XCTAssertNil(KeepAwakeMenu.nextDisplayChange(until: now, now: now.addingTimeInterval(1)))
        XCTAssertEqual(
            KeepAwakeMenu.accessibilityValue(isOn: true, remainingMinutes: 42, indefinite: false),
            "On, 42 minutes remaining"
        )
        XCTAssertEqual(
            KeepAwakeMenu.accessibilityValue(isOn: true, remainingMinutes: nil, indefinite: true),
            "On indefinitely"
        )
    }

    func testDeviceMenuMarksSelectionAndTrailingAction() {
        let devices = [
            DeviceChoice(id: "a", title: "Speakers"),
            DeviceChoice(id: "b", title: "Headphones"),
        ]
        let options = DeviceMenu.options(
            devices: devices,
            selectedID: "b",
            trailingAction: DeviceChoice(id: DeviceMenu.bluetoothSettingsID, title: "Bluetooth Settings…")
        )
        XCTAssertEqual(options.map(\.id), ["a", "b", DeviceMenu.bluetoothSettingsID])
        XCTAssertEqual(options.first { $0.isSelected }?.id, "b")
        XCTAssertEqual(options.last?.isAction, true)
        XCTAssertEqual(options.last?.isSelected, false)
    }

    func testGridHintTogglesWhileListHintOffersTheMenu() {
        XCTAssertEqual(ToggleActions.accessibilityHint(.airDrop), "Toggles AirDrop")
        XCTAssertEqual(
            ToggleActions.accessibilityHint(.mute, offersMenu: true),
            "Shows choices"
        )
        XCTAssertEqual(ToggleActions.accessibilityHint(.wifi, offersMenu: true), "Toggles Wi-Fi")
        XCTAssertEqual(ToggleActions.accessibilityHint(.doNotDisturb), "Toggles Do Not Disturb")
    }

    func testMenuHighlightClamps() {
        XCTAssertEqual(MenuKeyboard.highlight(current: 0, count: 3, delta: -1), 0)
        XCTAssertEqual(MenuKeyboard.highlight(current: 1, count: 3, delta: 1), 2)
        XCTAssertEqual(MenuKeyboard.highlight(current: 4, count: 3, delta: 1), 2)
    }

    func testGridFocusMovesAcrossRowsAndCollapsedSections() {
        let runs = [
            ToggleRun(section: .connectivity, ids: Array(ToggleID.defaultOrder.prefix(5))),
        ]
        let map = PanelFocusMap.grid(runs: runs, collapsed: [])
        XCTAssertEqual(map.rows[0], [.section(.connectivity, 0)])
        XCTAssertEqual(map.rows[1].count, 4)
        XCTAssertEqual(map.rows[2].count, 1)
        let firstTile = map.rows[1][0]
        XCTAssertEqual(map.moved(nil, direction: .down), .section(.connectivity, 0))
        XCTAssertEqual(map.moved(firstTile, direction: .right), map.rows[1][1])
        XCTAssertEqual(map.moved(map.rows[1][3], direction: .right), map.rows[2][0])
        XCTAssertEqual(map.moved(map.rows[1][1], direction: .down), map.rows[2][0])
        let collapsed = PanelFocusMap.grid(runs: runs, collapsed: [.connectivity])
        XCTAssertEqual(collapsed.rows, [[.section(.connectivity, 0)]])
    }

    func testSplitSectionHeadersKeepTheirOwnArrowPath() {
        let runs = [
            ToggleRun(section: .connectivity, ids: [.wifi]),
            ToggleRun(section: .displayAndSound, ids: [.darkMode]),
            ToggleRun(section: .connectivity, ids: [.bluetooth]),
        ]
        let map = PanelFocusMap.grid(runs: runs, collapsed: [])
        let secondHeader = PanelTarget.section(.connectivity, 1)
        XCTAssertEqual(map.rows[0], [.section(.connectivity, 0)])
        XCTAssertEqual(map.rows[4], [secondHeader])
        XCTAssertEqual(map.moved(secondHeader, direction: .down), .tile(.bluetooth))
    }

    func testListFocusUsesVerticalMovementOnly() {
        let ids: [ToggleID] = [.wifi, .bluetooth]
        let map = PanelFocusMap.list(ids: ids)
        XCTAssertEqual(map.moved(.tile(.wifi), direction: .down), .tile(.bluetooth))
        XCTAssertEqual(map.moved(.tile(.wifi), direction: .right), .tile(.wifi))
        XCTAssertEqual(map.moved(.tile(.bluetooth), direction: .down), .tile(.bluetooth))
    }

    @MainActor
    func testModelPersistsViewModeVisibilityAndDefaultDuration() throws {
        let defaults = try freshDefaults()
        let model = TogglePanelModel(defaults: defaults)
        model.viewMode = .list
        model.setVisible(.stageManager, false)
        model.setKeepAwakeDefault(60)
        model.toggleCollapsed(.finderAndDock)
        let reloaded = TogglePanelModel(defaults: defaults)
        XCTAssertEqual(reloaded.viewMode, .list)
        XCTAssertTrue(reloaded.state.hidden.contains(.stageManager))
        XCTAssertEqual(reloaded.state.keepAwakeMenu.defaultMinutes, 60)
        XCTAssertFalse(reloaded.state.collapsed.contains(.finderAndDock))
    }

    private func freshDefaults() throws -> UserDefaults {
        let suite = "TogglePanelTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}
