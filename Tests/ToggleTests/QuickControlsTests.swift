import AppKit
import XCTest
@testable import Toggle

@MainActor
final class QuickControlsTests: XCTestCase {
    private func isolatedDefaults() throws -> UserDefaults {
        let suite = "Toggle.QuickControlsTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    func testFreshLayoutShowsEveryControlOnceWithFourStableFavorites() throws {
        let state = TogglePanelState.load(from: try isolatedDefaults())
        let sections = state.panelRuns(using: .all)
        let total = state.favorites + sections.flatMap(\.ids) + state.moreActions
        XCTAssertEqual(state.favorites, [.keepAwake, .mute, .airDrop, .hiddenFiles])
        XCTAssertEqual(state.moreActions, [.sleepNow, .clearClipboard, .ejectAllDisks, .emptyTrash])
        XCTAssertEqual(total.count, Set(total).count)
        XCTAssertEqual(Set(total), Set(ToggleID.allCases))
        XCTAssertEqual(sections.map(\.section), ToggleSection.allCases)
        XCTAssertTrue(sections.allSatisfy { $0.ids.count <= GridTileLabel.columns })
    }

    func testOlderCustomizedLayoutsAndExplicitlyEmptyFavoritesStayEmpty() throws {
        let defaults = try isolatedDefaults()
        var legacy = ToggleID.defaultOrder.filter { $0 != .presentation }.map(\.rawValue)
        defaults.set(legacy, forKey: "toggleOrder")
        XCTAssertEqual(TogglePanelState.load(from: defaults).favorites, TogglePanelState.starterFavorites)
        legacy.swapAt(0, 1)
        defaults.set(legacy, forKey: "toggleOrder")
        let customized = TogglePanelState.load(from: defaults)
        XCTAssertTrue(customized.favorites.isEmpty)
        XCTAssertEqual(customized.order.first, .bluetooth)
        XCTAssertEqual(customized.order.filter { $0 == .presentation }.count, 1)
        defaults.removeObject(forKey: "toggleOrder")
        defaults.set(["mute"], forKey: "toggleHidden")
        XCTAssertTrue(TogglePanelState.load(from: defaults).favorites.isEmpty)
        defaults.removeObject(forKey: "toggleHidden")
        let model = TogglePanelModel(defaults: defaults)
        for id in model.state.favorites { model.unpin(id) }
        XCTAssertTrue(TogglePanelModel(defaults: defaults).state.favorites.isEmpty)
    }

    func testInvalidSavedPinsAreRemovedWithoutMovingValidOnes() throws {
        let defaults = try isolatedDefaults()
        defaults.set(["darkMode"], forKey: "toggleHidden")
        defaults.set(
            ["unknown", "emptyTrash", "wifi", "wifi", "darkMode", "airPods", "mute", "trueTone", "nightShift"],
            forKey: "favoriteToggles"
        )
        let state = TogglePanelState.load(from: defaults)
        XCTAssertEqual(state.favorites, [.wifi, .airPods, .mute, .trueTone])
        var availability = ToggleAvailability.all
        availability.airPodsAvailable = false
        let preview = SettingsPreview.make(state: state, availability: availability)
        XCTAssertEqual(Array(preview.visibleOrder.prefix(4)), state.favorites)
        XCTAssertTrue(preview.rows.first { $0.id == .airPods }?.shownInPreview == true)
        XCTAssertFalse(availability.isEnabled(.airPods))
        XCTAssertFalse(state.panelRuns(using: availability).flatMap(\.ids).contains(.airPods))
    }

    func testPinSwapsReplacesUnhidesAndRejectsMoreActions() throws {
        let defaults = try isolatedDefaults()
        let model = TogglePanelModel(defaults: defaults)
        model.pin(.airDrop, at: 0)
        XCTAssertEqual(model.state.favorites, [.airDrop, .mute, .keepAwake, .hiddenFiles])
        model.setVisible(.nightShift, false)
        model.pin(.nightShift, at: 1)
        XCTAssertTrue(model.state.isVisible(.nightShift))
        XCTAssertTrue(model.state.pinnable.contains(.mute))
        model.pin(.emptyTrash, at: 0)
        model.pin(.sleepNow, at: 1)
        model.pin(.wifi, at: 4)
        XCTAssertEqual(model.state.favorites, [.airDrop, .nightShift, .keepAwake, .hiddenFiles])
        model.setVisible(.airDrop, false)
        XCTAssertEqual(TogglePanelModel(defaults: defaults).state.favorites, [.nightShift, .keepAwake, .hiddenFiles])
        model.restoreOrderAndVisibility()
        XCTAssertEqual(model.state.favorites, TogglePanelState.starterFavorites)
    }

    func testEditableGroupsMatchPreviewAndPersistOrder() throws {
        let defaults = try isolatedDefaults()
        let panel = TogglePanelModel(defaults: defaults)
        panel.moveSection(.displayAndSound, by: -1)
        panel.moveRow(.trueTone, by: -1)
        XCTAssertFalse(panel.moveRow(.nightShift, onto: .wifi))
        XCTAssertTrue(panel.moveRow(.wifi, onto: .mute))
        XCTAssertEqual(panel.state.favorites[1], .wifi)
        panel.moveRow(.clearClipboard, by: -1)
        XCTAssertEqual(panel.state.moreActions.first, .clearClipboard)
        let restored = TogglePanelModel(defaults: defaults)
        let state = restored.state
        let runs = state.panelRuns(using: .all)
        XCTAssertEqual(runs.first?.section, .displayAndSound)
        XCTAssertEqual(runs.first?.ids, [.darkMode, .trueTone, .nightShift, .mute, .micMute])
        let preview = SettingsPreview.make(state: state, availability: .all)
        XCTAssertEqual(preview.groups[1].id, .section(.displayAndSound))
        XCTAssertFalse(preview.visibleOrder.contains(.fileExtensions))
        XCTAssertFalse(preview.visibleOrder.contains(.emptyTrash))
        XCTAssertEqual(Set(preview.rows.map(\.id)), Set(ToggleID.allCases))
        XCTAssertEqual(preview.rows.count, ToggleID.allCases.count)
        restored.viewMode = .list
        XCTAssertTrue(SettingsPreview.make(state: restored.state, availability: .all).visibleOrder.contains(.fileExtensions))
    }

    func testFavoritesNavigateAcrossBothViewsWithoutDuplicates() {
        let state = TogglePanelState.standard
        let runs = state.panelRuns(using: .all)
        let grid = PanelFocusMap.grid(runs: runs, collapsed: state.collapsed).includingFavorites(state.favorites)
        let list = PanelFocusMap.list(ids: runs.flatMap(\.ids)).includingFavorites(state.favorites)
        for map in [grid, list] {
            XCTAssertEqual(map.moved(nil, direction: .right), .tile(.keepAwake))
            XCTAssertEqual(map.moved(.tile(.airDrop), direction: .left), .tile(.mute))
            XCTAssertEqual(map.moved(.tile(.keepAwake), direction: .right), .tile(.mute))
            XCTAssertEqual(map.rows.flatMap { $0 }.filter { $0 == .tile(.keepAwake) }.count, 1)
        }
        XCTAssertEqual(list.moved(.tile(.hiddenFiles), direction: .down), .tile(.wifi))
        XCTAssertEqual(grid.moved(.tile(.mute), direction: .down), .section(.connectivity, 0))
        let column = grid.column(of: .tile(.mute))
        XCTAssertEqual(
            grid.moved(.section(.connectivity, 0), direction: .down, preferredColumn: column),
            .tile(.bluetooth)
        )
    }

    func testLiveValuesRespectVisibilityAndUseCompactDurations() {
        let controller = SystemController()
        let now = Date()
        controller.hideDesktopIcons = false
        XCTAssertEqual(ToggleActions.isOn(.hideDesktopIcons, controller: controller), true)
        XCTAssertEqual(ToggleActions.accessibilityValue(.hideDesktopIcons, controller: controller), "Shown")
        controller.hideDesktopIcons = true
        XCTAssertEqual(ToggleActions.gridValue(.hideDesktopIcons, controller: controller), "Hidden")
        controller.airDropMode = "Contacts Only"
        XCTAssertEqual(ToggleActions.gridValue(.airDrop, controller: controller), "Contacts Only")
        XCTAssertEqual(ToggleActions.accessibilityValue(.airDrop, controller: controller), "Contacts Only")
        controller.audioDevices = [AudioDevice(id: 9, name: "Speakers")]
        controller.audioOutputID = 9
        XCTAssertEqual(ToggleActions.gridValue(.mute, controller: controller), "Speakers")
        XCTAssertEqual(ToggleActions.shortTime(until: now.addingTimeInterval(3601), now: now), "1h 1m")
        XCTAssertEqual(ToggleActions.shortTime(until: now.addingTimeInterval(3599), now: now), "1h left")
        XCTAssertEqual(ToggleActions.shortTime(until: now.addingTimeInterval(1), now: now), "1m left")
        XCTAssertEqual(ToggleActions.shortTime(until: now, now: now), "Ending…")
    }

    func testOnlyRelatedControlsAreBusyAndFailuresDoNotOverwriteOneAnother() {
        _ = NSApplication.shared
        let controller = SystemController()
        XCTAssertTrue(controller.beginAction("audio"))
        XCTAssertTrue(controller.isBusy(.mute))
        XCTAssertFalse(controller.canPerform(.mute))
        XCTAssertTrue(controller.canPerform(.hiddenFiles))
        XCTAssertTrue(controller.beginAction("hiddenFiles"))
        XCTAssertFalse(controller.canPerform(.presentation))
        XCTAssertTrue(controller.canPerform(.keepAwake))
        controller.finishAction("audio", success: false, successMessage: "", failureMessage: "Output failed")
        controller.finishAction("hiddenFiles", success: false, successMessage: "", failureMessage: "Finder failed")
        controller.showFeedback("Saved", symbol: "checkmark", control: .keepAwake)
        XCTAssertTrue(controller.hasFailure(.mute))
        XCTAssertTrue(controller.hasFailure(.hiddenFiles))
        XCTAssertEqual(controller.feedback?.control, .hiddenFiles)
        controller.dismissFeedback()
        XCTAssertEqual(controller.feedback?.control, .mute)
        XCTAssertTrue(controller.beginAction("mute"))
        XCTAssertNil(controller.feedback)
        controller.finishAction("mute", success: true, successMessage: "Done", failureMessage: "")
        XCTAssertTrue(controller.failures.isEmpty)
    }

    func testPresentationInvalidatesOldDesktopProbe() {
        var epoch = ProbeEpoch()
        let captured = epoch.captured("desktopIcons")
        epoch.invalidate(ProbeEpoch.keysRetired(byAction: "presentation"))
        XCTAssertFalse(epoch.accepts(key: "desktopIcons", captured: captured))
        XCTAssertEqual(epoch.captured("hiddenFiles"), 0)
    }

    func testPersistedShortcutCannotBypassRecorderRules() throws {
        let defaults = try isolatedDefaults()
        for json in [
            #"{"code":12,"modifiers":0,"key":"Q"}"#,
            #"{"code":12,"modifiers":256,"key":"Q"}"#,
            #"{"code":17,"modifiers":2048,"key":"Spacebar"}"#,
            #"{"code":65536,"modifiers":2048,"key":"T"}"#,
            #"{"code":17,"modifiers":2049,"key":"T"}"#,
        ] {
            defaults.set(Data(json.utf8), forKey: ShortcutRegistration.defaultsKey)
            XCTAssertNil(ShortcutRegistration(defaults: defaults).shortcut, json)
        }
    }

    func testShortcutNeedsModifiersAndCanBeRestoredOrClearedLocally() throws {
        XCTAssertNil(PanelShortcut(code: 17, flags: [], characters: "t"))
        XCTAssertNil(PanelShortcut(code: 12, flags: .command, characters: "q"))
        XCTAssertNil(PanelShortcut(code: 53, flags: .option, characters: "\u{1B}"))
        let choice = try XCTUnwrap(PanelShortcut(code: 17, flags: [.control, .option, .command], characters: "t"))
        XCTAssertEqual(choice.title, "⌃⌥⌘T")
        XCTAssertEqual(PanelShortcut(code: 49, flags: [.control], characters: " ")?.title, "⌃Space")
        let defaults = try isolatedDefaults()
        XCTAssertNil(ShortcutRegistration(defaults: defaults).shortcut)
        defaults.set(try JSONEncoder().encode(choice), forKey: ShortcutRegistration.defaultsKey)
        let recorder = ShortcutRegistration(defaults: defaults)
        XCTAssertEqual(recorder.shortcut, choice)
        recorder.clear()
        XCTAssertNil(ShortcutRegistration(defaults: defaults).shortcut)
    }
}
