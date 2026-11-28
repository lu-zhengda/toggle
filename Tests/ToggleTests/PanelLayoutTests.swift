import CoreGraphics
import XCTest
@testable import Toggle

final class PanelLayoutTests: XCTestCase {
    func testPickClosesBeforeAnyAwait() {
        var menu = DropdownInteraction()
        menu.toggle(.keepAwake)
        XCTAssertEqual(menu.expandedID, .keepAwake)
        let closed = menu.closeForPick(.keepAwake)
        XCTAssertTrue(closed)
        XCTAssertNil(menu.expandedID)
        XCTAssertEqual(menu.awaitsBeforeClose, 0)
        XCTAssertFalse(menu.closeForPick(.keepAwake))

        let sample = DropdownTiming.measure()
        XCTAssertEqual(sample.awaitsBeforeClose, 0)
        XCTAssertLessThan(sample.expandNanoseconds, 1_000_000)
        XCTAssertLessThan(sample.pickNanoseconds, 1_000_000)
        print(
            "dropdown timing expand=\(sample.expandNanoseconds)ns pick=\(sample.pickNanoseconds)ns awaits=\(sample.awaitsBeforeClose)"
        )
    }

    func testShorterPanelReplacesThePreviousHeight() {
        var measurement = PanelMeasurement(height: 640)
        measurement.replace(with: 420)
        XCTAssertEqual(measurement.height, 420)
        measurement.replace(with: .nan)
        XCTAssertEqual(measurement.height, 420)
        XCTAssertEqual(measurement.viewport(maxHeight: 520), 420)
        XCTAssertEqual(measurement.viewport(maxHeight: 300), 300)
    }

    func testPanelRefreshesWhenItOpens() {
        XCTAssertTrue(PanelRefreshPolicy.shouldRefresh(.appeared, isInteractive: true))
        XCTAssertTrue(PanelRefreshPolicy.shouldRefresh(.becameVisible, isInteractive: true))
        XCTAssertFalse(PanelRefreshPolicy.shouldRefresh(.hidden, isInteractive: true))
        XCTAssertFalse(PanelRefreshPolicy.shouldRefresh(.becameVisible, isInteractive: false))
    }

    func testOpenDropdownIsTheScrollTarget() {
        XCTAssertNil(PanelScrollTarget.visible(expandedID: nil, highlight: 0, focused: nil))
        XCTAssertEqual(
            PanelScrollTarget.visible(expandedID: .keepAwake, highlight: 2, focused: .tile(.wifi)),
            "option-keepAwake-2"
        )
        XCTAssertEqual(
            PanelScrollTarget.visible(expandedID: nil, highlight: 0, focused: .tile(.mute)),
            "row-mute"
        )
        XCTAssertEqual(
            PanelScrollTarget.visible(
                expandedID: nil,
                highlight: 0,
                focused: .section(.connectivity, 1)
            ),
            "section-connectivity-1"
        )
    }

    func testBusyPickIsKeptUntilTheControllerAcceptsIt() {
        let first = DeferredPick(id: .mute, optionID: "42")
        let second = DeferredPick(id: .airDrop, optionID: "Off")
        XCTAssertEqual(PickQueue.enqueue(first, onto: [], acceptsActions: false), [first])
        XCTAssertEqual(PickQueue.enqueue(second, onto: [first], acceptsActions: false), [first, second])
        XCTAssertEqual(PickQueue.enqueue(first, onto: [], acceptsActions: true), [])
        XCTAssertEqual(PickQueue.enqueue(second, onto: [first], acceptsActions: true), [first, second])
        XCTAssertFalse(ActionGate.accepts(isRefreshing: true, busyCount: 0))
        XCTAssertFalse(ActionGate.accepts(isRefreshing: false, busyCount: 1))
        XCTAssertTrue(ActionGate.accepts(isRefreshing: false, busyCount: 0))
    }

    func testAutomationNeedsEveryTarget() {
        XCTAssertEqual(AutomationPermission.resolve([0, 0]), AutomationAccess.allowedStatus)
        XCTAssertEqual(
            AutomationAccess.from(status: AutomationPermission.resolve([0, AutomationAccess.notPermittedStatus])),
            .needsApproval
        )
        XCTAssertEqual(AutomationPermission.bundleIdentifiers, ["com.apple.systemevents", "com.apple.finder"])
    }

    func testPreviewScaleFitsTheWholePanel() {
        let scale = PanelPreviewLayout.scale(
            natural: CGSize(width: 340, height: 800),
            available: CGSize(width: 260, height: 520)
        )
        XCTAssertEqual(scale, 520.0 / 800.0, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(340 * scale, 260)
        XCTAssertLessThanOrEqual(800 * scale, 520.01)
        XCTAssertEqual(
            PanelPreviewLayout.scale(
                natural: CGSize(width: 100, height: 80),
                available: CGSize(width: 260, height: 520)
            ),
            1,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            PanelPreviewLayout.scale(natural: CGSize(width: 340, height: 800), available: .zero),
            1,
            accuracy: 0.0001
        )
    }

    func testGridLabelsStayOnOneConsistentRow() {
        XCTAssertEqual(GridTileLabel.lineLimit, 1)
        XCTAssertGreaterThan(GridTileLabel.minimumScaleFactor, 0.4)
        XCTAssertLessThan(GridTileLabel.minimumScaleFactor, 1)
        XCTAssertGreaterThanOrEqual(GridTileLabel.rowHeight, 12)
        XCTAssertLessThan(GridTileLabel.rowHeight, 22)
    }

    func testDarkModeGlyphIsAMoonInBothStates() {
        XCTAssertEqual(ToggleID.darkMode.symbol(isOn: true), .system("moon.fill"))
        XCTAssertEqual(ToggleID.darkMode.symbol(isOn: false), .system("moon"))
    }

    func testAutomationPillMapsConsent() {
        XCTAssertEqual(AutomationAccess.from(status: AutomationAccess.allowedStatus), .allowed)
        XCTAssertEqual(AutomationAccess.from(status: AutomationAccess.allowedStatus).title, "Allowed")
        XCTAssertEqual(
            AutomationAccess.from(status: AutomationAccess.notPermittedStatus),
            .needsApproval
        )
        XCTAssertEqual(
            AutomationAccess.from(status: AutomationAccess.consentRequiredStatus).title,
            "Needs approval"
        )
        XCTAssertEqual(AutomationAccess.from(status: -1).title, "Needs approval")
    }

    func testSettingsKeepsOneLabelWhereTheHeaderRepeatedTheRow() throws {
        let source = try String(contentsOf: settingsSource(), encoding: .utf8)
        XCTAssertTrue(source.contains("title: \"Updates\""))
        XCTAssertFalse(source.contains("Text(\"Updates\")"))
        XCTAssertTrue(source.contains("title: \"Default view\""))
        XCTAssertFalse(source.contains("Text(\"Default view\")"))
        XCTAssertTrue(source.contains("Picker(\"Default view\""))
        XCTAssertTrue(source.contains("title: \"Durations\""))
        XCTAssertFalse(source.contains("Durations in the Keep Awake menu"))
    }

    private func settingsSource() throws -> URL {
        var url = URL(fileURLWithPath: #filePath)
        while url.path != "/" {
            let candidate = url.appendingPathComponent("Sources/Toggle/SettingsView.swift")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            url.deleteLastPathComponent()
        }
        struct MissingSettings: Error {}
        throw MissingSettings()
    }
}
