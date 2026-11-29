import AppKit
import CoreGraphics
import SwiftUI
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
        XCTAssertTrue(ActionGate.accepts(busyCount: 0))
        XCTAssertFalse(ActionGate.accepts(busyCount: 1))
        XCTAssertFalse(PanelInteractivity.controlsBlocked(busyCount: 0))
        XCTAssertTrue(PanelInteractivity.controlsBlocked(busyCount: 1))
        XCTAssertNil(PanelChrome.refreshCaption)
    }

    func testListSwitchDisablesWhileAnotherActionIsInFlight() throws {
        XCTAssertFalse(RowSwitch.showsDisabled(isInteractive: true, blocked: false, available: true))
        XCTAssertTrue(RowSwitch.showsDisabled(isInteractive: true, blocked: true, available: true))
        XCTAssertTrue(RowSwitch.showsDisabled(isInteractive: true, blocked: false, available: false))
        XCTAssertFalse(RowSwitch.showsDisabled(isInteractive: false, blocked: true, available: true))
        XCTAssertTrue(RowSwitch.acceptsHit(isInteractive: true, blocked: false, available: true))
        XCTAssertFalse(RowSwitch.acceptsHit(isInteractive: true, blocked: true, available: true))
        XCTAssertFalse(RowSwitch.acceptsHit(isInteractive: true, blocked: false, available: false))
        XCTAssertFalse(RowSwitch.acceptsHit(isInteractive: false, blocked: false, available: true))
        let list = try sourceText("Sources/Toggle/ListPanel.swift")
        XCTAssertTrue(list.contains("RowSwitch.showsDisabled"))
        XCTAssertTrue(list.contains("RowSwitch.acceptsHit"))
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

    func testGridLabelsWrapInsideTheCell() {
        XCTAssertEqual(GridTileLabel.lineLimit, 2)
        XCTAssertGreaterThanOrEqual(GridTileLabel.minimumGap, 6)
        XCTAssertGreaterThanOrEqual(
            GridTileLabel.columnSpacing + GridTileLabel.horizontalPadding * 2,
            GridTileLabel.minimumGap
        )
        XCTAssertEqual(GridTileLabel.columns, 4)
        XCTAssertGreaterThanOrEqual(GridTileLabel.rowHeight, 24)
        XCTAssertLessThan(GridTileLabel.rowHeight, 40)
    }

    @MainActor
    func testGridLabelLineBreaksOnlyAtSpaces() throws {
        let frames = try laidOutGridLabelFrames()
        let sample = try XCTUnwrap(frames[PanelFrameID.label(.dockAutohide)])
        let upper = GridTileLabel.layoutWidth(near: sample)
        XCTAssertGreaterThan(upper, 40)
        let fonts = [GridTileLabel.gridFont(emphasized: false), GridTileLabel.gridFont(emphasized: true)]
        let plainDock = ToggleID.dockAutohide.gridTitle
        let dock = GridTileLabel.display(plainDock)
        for font in fonts {
            for id in ToggleID.defaultOrder {
                let text = GridTileLabel.display(id.gridTitle)
                XCTAssertTrue(
                    GridTileLabel.wrapsOnlyAtSpaces(
                        text,
                        font: font,
                        width: upper,
                        lineLimit: GridTileLabel.lineLimit
                    ),
                    id.rawValue
                )
            }
            let width = try XCTUnwrap(
                GridTileLabel.widthShowingLines(
                    ["Dock", "Auto\u{2011}hide"],
                    in: dock,
                    font: font,
                    lineLimit: GridTileLabel.lineLimit,
                    noWiderThan: upper
                ),
                ToggleID.dockAutohide.rawValue
            )
            XCTAssertEqual(
                GridTileLabel.laidOutLines(
                    dock,
                    font: font,
                    width: width,
                    lineLimit: GridTileLabel.lineLimit
                ),
                ["Dock", "Auto\u{2011}hide"],
                ToggleID.dockAutohide.rawValue
            )
            XCTAssertEqual(
                GridTileLabel.laidOutLines(
                    plainDock,
                    font: font,
                    width: width,
                    lineLimit: GridTileLabel.lineLimit
                ),
                ["Dock Auto-", "hide"],
                ToggleID.dockAutohide.rawValue
            )
        }
    }

    @MainActor
    func testGridLabelsKeepAGapAtDefaultWidth() throws {
        _ = NSApplication.shared
        let panel = TogglePanelModel(defaults: try freshDefaults())
        if panel.state.collapsed.contains(.finderAndDock) {
            panel.toggleCollapsed(.finderAndDock)
        }
        XCTAssertTrue(panel.state.collapsed.isEmpty)
        let runs = panel.state.sectionRuns(in: ToggleID.defaultOrder)
        XCTAssertEqual(runs.flatMap(\.ids), ToggleID.defaultOrder)
        let store = PanelFrameStore()
        let root = GridLabelHost(
            controller: SystemController(),
            panel: panel,
            runs: runs,
            store: store
        )
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: 340, height: 1600)
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 1600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()
        let frames = store.localFrames().filter { $0.key.hasPrefix("label-") }
        XCTAssertEqual(Set(frames.keys), Set(ToggleID.defaultOrder.map(PanelFrameID.label)))
        var rows: [[CGRect]] = []
        for frame in frames.values {
            if let index = rows.firstIndex(where: { row in
                row.contains { $0.maxY > frame.minY + 1 && frame.maxY > $0.minY + 1 }
            }) {
                rows[index].append(frame)
            } else {
                rows.append([frame])
            }
        }
        XCTAssertGreaterThanOrEqual(rows.count, 4)
        for row in rows {
            let ordered = row.sorted { $0.minX < $1.minX }
            XCTAssertLessThanOrEqual(ordered.count, GridTileLabel.columns)
            for pair in zip(ordered, ordered.dropFirst()) {
                XCTAssertGreaterThanOrEqual(pair.1.minX - pair.0.maxX, GridTileLabel.minimumGap)
                XCTAssertFalse(pair.0.intersects(pair.1))
            }
        }
        let disturb = try XCTUnwrap(frames[PanelFrameID.label(.doNotDisturb)])
        let stage = try XCTUnwrap(frames[PanelFrameID.label(.stageManager)])
        XCTAssertGreaterThan(disturb.maxY, stage.minY + 1)
        XCTAssertGreaterThan(stage.maxY, disturb.minY + 1)
        XCTAssertGreaterThanOrEqual(stage.minX - disturb.maxX, GridTileLabel.minimumGap)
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

    @MainActor
    func testHeaderGearOpensSettingsAndPowerQuits() {
        XCTAssertEqual(HeaderChrome.actions, [.settings, .quit])
        XCTAssertEqual(HeaderCommand.allCases, [.openSettings, .terminate])
        XCTAssertEqual(HeaderAction.settings.symbol, "gearshape")
        XCTAssertEqual(HeaderAction.quit.symbol, "power")
        XCTAssertEqual(HeaderAction.settings.accessibilityLabel, "Settings")
        XCTAssertEqual(HeaderAction.quit.accessibilityLabel, "Quit Toggle")
        XCTAssertEqual(HeaderAction.settings.shortcut, ",")
        XCTAssertEqual(HeaderAction.quit.shortcut, "q")
        XCTAssertEqual(HeaderAction.settings.command, .openSettings)
        XCTAssertEqual(HeaderAction.quit.command, .terminate)

        var opened = false
        var terminated = false
        HeaderDispatch.perform(.settings, openSettings: { opened = true }, terminate: { terminated = true })
        XCTAssertTrue(opened)
        XCTAssertFalse(terminated)
        opened = false
        HeaderDispatch.perform(.quit, openSettings: { opened = true }, terminate: { terminated = true })
        XCTAssertFalse(opened)
        XCTAssertTrue(terminated)
    }

    func testHeaderSourceHasDirectButtonsAndNoMenu() throws {
        let source = try sourceText("Sources/Toggle/ContentView.swift")
        XCTAssertFalse(source.contains("Menu {"))
        XCTAssertFalse(source.contains("gearshape.fill"))
        XCTAssertFalse(source.contains("Settings…"))
        XCTAssertTrue(source.contains("HeaderDispatch.perform"))
        guard let headerStart = source.range(of: "private var header"),
              let headerEnd = source.range(of: "private func headerButton") else {
            XCTFail("missing header")
            return
        }
        let header = source[headerStart.lowerBound..<headerEnd.lowerBound]
        guard let viewSwitch = header.range(of: "viewSwitch"),
              let spacer = header.range(of: "Spacer"),
              let actions = header.range(of: "HeaderChrome.actions") else {
            XCTFail("header is missing the view switch or the direct actions")
            return
        }
        XCTAssertLessThan(viewSwitch.lowerBound, spacer.lowerBound)
        XCTAssertLessThan(spacer.lowerBound, actions.lowerBound)
    }

    func testChevronIsSmallBesideTheSwitchAndShared() throws {
        XCTAssertEqual(ChevronMark.symbol, "chevron.down")
        XCTAssertGreaterThanOrEqual(ChevronMark.pointSize, 12)
        XCTAssertLessThanOrEqual(ChevronMark.pointSize, 14)
        XCTAssertGreaterThanOrEqual(ChevronMark.hitSide, 28)
        XCTAssertGreaterThan(ChevronMark.hitSide, ChevronMark.pointSize + ChevronMark.trailingGap)
        XCTAssertGreaterThan(ChevronMark.trailingGap, 0)
        XCTAssertLessThan(ChevronMark.trailingGap, 6)
        XCTAssertEqual(ChevronMark.menuRotation(isOpen: false), 0)
        XCTAssertEqual(ChevronMark.menuRotation(isOpen: true), 180)
        XCTAssertEqual(ChevronMark.disclosureRotation(isOpen: true), 0)
        XCTAssertEqual(ChevronMark.disclosureRotation(isOpen: false), -90)

        let list = try sourceText("Sources/Toggle/ListPanel.swift")
        let grid = try sourceText("Sources/Toggle/GridPanel.swift")
        XCTAssertTrue(list.contains("QuietChevron(isOpen: expanded)"))
        XCTAssertTrue(
            grid.contains(
                "QuietChevron(isOpen: !collapsed, pointsUpWhenOpen: false, includesHitArea: false, emphasized:"
            )
        )
        XCTAssertFalse(list.contains("adaptiveGlass(in: Circle())\n        }\n        .buttonStyle"))
        XCTAssertFalse(list.contains("caption2.weight(.bold)"))
        XCTAssertFalse(grid.contains("chevron.right"))
        XCTAssertFalse(grid.contains("caption2.weight(.bold)"))
        guard let chevron = list.range(of: "chevron(id, expanded: expanded)"),
              let toggle = list.range(of: "Toggle(id.title, isOn:") else {
            XCTFail("row is missing the chevron or the switch")
            return
        }
        XCTAssertLessThan(chevron.lowerBound, toggle.lowerBound)
    }

    func testSettingsKeepsOneLabelWhereTheHeaderRepeatedTheRow() throws {
        let source = try String(contentsOf: settingsSource(), encoding: .utf8)
        XCTAssertTrue(source.contains("title: \"Updates\""))
        XCTAssertFalse(source.contains("Text(\"Updates\")"))
        XCTAssertTrue(source.contains("Picker(\"Default view\""))
        XCTAssertTrue(source.contains(".accessibilityLabel(\"Default view\")"))
        XCTAssertFalse(source.contains("Text(\"Default view\")"))
        XCTAssertFalse(source.contains("title: \"Durations\""))
        XCTAssertFalse(source.contains("Text(\"Durations\")"))
        XCTAssertTrue(source.contains("Text(\"Keep Awake\")"))
        XCTAssertTrue(source.contains("Button(\"Move Up\")"))
        XCTAssertTrue(source.contains("Button(\"Move Down\")"))
        XCTAssertTrue(source.contains("Button(\"Restore Default\")"))
        XCTAssertTrue(source.contains(".keyboardShortcut(.upArrow, modifiers: [.option, .command])"))
        XCTAssertTrue(source.contains(".keyboardShortcut(.downArrow, modifiers: [.option, .command])"))
    }

    @MainActor
    private func laidOutGridLabelFrames() throws -> [String: CGRect] {
        _ = NSApplication.shared
        let panel = TogglePanelModel(defaults: try freshDefaults())
        if panel.state.collapsed.contains(.finderAndDock) {
            panel.toggleCollapsed(.finderAndDock)
        }
        let runs = panel.state.sectionRuns(in: ToggleID.defaultOrder)
        let store = PanelFrameStore()
        let host = NSHostingView(
            rootView: GridLabelHost(
                controller: SystemController(),
                panel: panel,
                runs: runs,
                store: store
            )
        )
        host.frame = NSRect(x: 0, y: 0, width: 340, height: 1600)
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 1600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()
        return store.localFrames()
    }

    private func freshDefaults() throws -> UserDefaults {
        let suite = "TogglePanelLayoutTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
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

    private func sourceText(_ relativePath: String) throws -> String {
        var url = URL(fileURLWithPath: #filePath)
        while url.path != "/" {
            let candidate = url.appendingPathComponent(relativePath)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return try String(contentsOf: candidate, encoding: .utf8)
            }
            url.deleteLastPathComponent()
        }
        struct MissingSource: Error {}
        throw MissingSource()
    }
}

private struct GridLabelHost: View {
    @ObservedObject var controller: SystemController
    @ObservedObject var panel: TogglePanelModel
    var runs: [ToggleRun]
    var store: PanelFrameStore
    @AccessibilityFocusState private var focus: PanelTarget?

    var body: some View {
        GridPanel(
            controller: controller,
            panel: panel,
            runs: runs,
            isInteractive: false,
            blocked: false,
            a11yFocus: $focus,
            frameStore: store
        )
        .padding(12)
        .frame(width: 340, height: 1600, alignment: .top)
        .coordinateSpace(name: PanelFrameSpace.name)
        .reportPanelRoot(to: store)
    }
}
