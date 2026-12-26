import AppKit
import SwiftUI
import XCTest
@testable import Toggle

@MainActor
final class PanelChromeTests: XCTestCase {
    func testHoverIdentityClearsOnPanelLifecycle() throws {
        let panel = TogglePanelModel(defaults: try freshDefaults())
        let events: [(String, () -> Void)] = [
            ("close", { panel.notePanelClosed() }),
            ("open", { panel.notePanelOpened() }),
            ("resign", { panel.notePanelResignedKey() }),
        ]
        for (name, event) in events {
            panel.hover(.tile(.bluetooth))
            event()
            XCTAssertNil(panel.hovered, name)
            panel.hover(.section(.connectivity, 0))
            event()
            XCTAssertNil(panel.hovered, name)
        }
        panel.hover(.tile(.bluetooth))
        panel.hover(.tile(.wifi))
        XCTAssertEqual(panel.hovered, .tile(.wifi))
        panel.notePanelHidden()
        XCTAssertNil(panel.hovered)
        panel.hover(.section(.displayAndSound, 1))
        panel.notePanelOccluded()
        XCTAssertNil(panel.hovered)
    }

    func testPointerMotionPublishesOnlyWhenTheHoverTargetChanges() throws {
        let panel = TogglePanelModel(defaults: try freshDefaults())
        var changes = 0
        let subscription = panel.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }
        panel.notePanelOpened()
        for x in 0..<100 {
            panel.pointerMoved(over: .tile(.wifi), at: CGPoint(x: x, y: 6))
        }
        XCTAssertEqual(changes, 1)
        panel.notePanelClosed()
        panel.notePanelHidden()
        XCTAssertEqual(changes, 2)
    }

    func testPointerMoveArmsOneCellAtATime() throws {
        let panel = TogglePanelModel(defaults: try freshDefaults())
        panel.notePanelOpened()
        panel.pointerMoved(over: .tile(.bluetooth), at: CGPoint(x: 4, y: 4))
        XCTAssertNil(panel.hovered)
        panel.pointerMoved(over: .tile(.bluetooth), at: CGPoint(x: 9, y: 6))
        XCTAssertEqual(panel.hovered, .tile(.bluetooth))
        panel.pointerMoved(over: .tile(.wifi), at: CGPoint(x: 22, y: 6))
        XCTAssertEqual(panel.hovered, .tile(.wifi))
        panel.pointerEnded(.tile(.bluetooth))
        XCTAssertEqual(panel.hovered, .tile(.wifi))
        panel.pointerEnded(.tile(.wifi))
        XCTAssertNil(panel.hovered)
        panel.hover(.tile(.bluetooth))
        panel.notePanelClosed()
        panel.pointerMoved(over: .tile(.bluetooth), at: CGPoint(x: 40, y: 8))
        XCTAssertNil(panel.hovered)
    }

    func testHoverClearsWhenThePanelWindowChanges() throws {
        _ = NSApplication.shared
        let panel = TogglePanelModel(defaults: try freshDefaults())
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 584),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: HoverResetHarness(panel: panel))
        host.frame = NSRect(x: 0, y: 0, width: 340, height: 584)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()

        panel.hover(.tile(.bluetooth))
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        XCTAssertNil(panel.hovered)

        panel.hover(.tile(.bluetooth))
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertNil(panel.hovered)

        panel.hover(.tile(.bluetooth))
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertNil(panel.hovered)

        panel.hover(.section(.connectivity, 0))
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertNil(panel.hovered)

        window.orderOut(nil)
        panel.hover(.section(.connectivity, 0))
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        XCTAssertNil(panel.hovered)
        host.removeFromSuperview()
    }

    func testPanelLayersHaveNoShadow() throws {
        _ = NSApplication.shared
        let controller = SystemController()
        for mode in [PanelViewMode.grid, PanelViewMode.list] {
            let window = borderlessPanel()
            let panel = TogglePanelModel(defaults: try freshDefaults())
            panel.viewMode = mode
            let host = NSHostingView(
                rootView: ContentView(controller: controller, panel: panel, isInteractive: true)
            )
            host.frame = NSRect(x: 0, y: 0, width: 340, height: 584)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            window.layoutIfNeeded()
            host.displayIfNeeded()
            host.layoutSubtreeIfNeeded()
            var top: NSView? = window.contentView
            while let parent = top?.superview { top = parent }
            let root = try XCTUnwrap(top)
            var sawLayer = false
            assertNoShadow(root, sawLayer: &sawLayer)
            XCTAssertTrue(sawLayer)
            XCTAssertFalse(window.hasShadow)
            assertNoLabelTooltips(root)
            host.removeFromSuperview()
        }
    }

    func testRestingCellsAndHeadersMatchTheCard() throws {
        let controller = SystemController()
        for scheme in [ColorScheme.dark, ColorScheme.light] {
            let grid = try render(controller, mode: .grid, scheme: scheme, hovered: nil)
            try assertCellCornersMatchCard(grid)
            try assertHeadersMatchCard(grid)
            let list = try render(controller, mode: .list, scheme: scheme, hovered: nil)
            try assertHeadersMatchCard(list)
        }
    }

    func testHoveredHeaderDoesNotFill() throws {
        let controller = SystemController()
        let header = PanelFrameID.header(.connectivity, 0)
        for scheme in [ColorScheme.dark, ColorScheme.light] {
            let rested = try render(controller, mode: .grid, scheme: scheme, hovered: nil)
            let hovered = try render(
                controller,
                mode: .grid,
                scheme: scheme,
                hovered: .section(.connectivity, 0)
            )
            try assertHoverChangesChevronOnly(rested, hovered, header: header)
            let restedList = try render(controller, mode: .list, scheme: scheme, hovered: nil)
            let hoveredList = try render(
                controller,
                mode: .list,
                scheme: scheme,
                hovered: .section(.connectivity, 0)
            )
            let listHeader = try XCTUnwrap(
                placedHeaders(restedList.frames, mode: restedList.mode).first { $0.key == header }?.value
            )
            try assertRegionMatches(restedList, hoveredList, header: listHeader, chevron: nil)
        }
    }

    func testSectionCardMatchesFirstRenderAfterCollapse() throws {
        let controller = SystemController()
        for scheme in [ColorScheme.dark, ColorScheme.light] {
            let panel = TogglePanelModel(defaults: try freshDefaults())
            for section in panel.state.collapsed {
                panel.toggleCollapsed(section)
            }
            let first = try render(controller, mode: .grid, scheme: scheme, hovered: nil, prepared: panel)
            let before = try cardProbe(first)
            panel.toggleCollapsed(.connectivity)
            panel.toggleCollapsed(.connectivity)
            let second = try render(controller, mode: .grid, scheme: scheme, hovered: nil, prepared: panel)
            let after = try cardProbe(second)
            XCTAssertLessThanOrEqual(channelDelta(before.inside, after.inside), 1, "\(scheme)")
            XCTAssertLessThanOrEqual(channelDelta(before.inside, before.gutter), 1, "\(scheme) first")
            XCTAssertLessThanOrEqual(channelDelta(after.inside, after.gutter), 1, "\(scheme) cycled")
        }
    }

    func testSelectedSegmentHighlightMatchesFirstRenderAfterSectionCollapse() throws {
        let session = try openSurface(interactive: false, installSurface: true)
        let first = try fittedSnapshot(session)
        let firstHeight = session.host.bounds.height
        try assertHighlightPresent(first)
        for section in ToggleSection.allCases {
            toggle(section, on: session.panel)
            let collapsed = try fittedSnapshot(session)
            XCTAssertGreaterThan(abs(session.host.bounds.height - firstHeight), 8, "\(section)")
            try assertHighlightMatches(first, collapsed)
            try assertHighlightPresent(collapsed)
            toggle(section, on: session.panel)
            let expanded = try fittedSnapshot(session)
            XCTAssertEqual(session.host.bounds.height, firstHeight, accuracy: 2, "\(section)")
            try assertHighlightMatches(first, expanded)
            try assertHighlightPresent(expanded)
        }
        let shrunk = max(firstHeight - 12, 120)
        session.window.setContentSize(NSSize(width: session.host.bounds.width, height: shrunk))
        session.host.layoutSubtreeIfNeeded()
        session.window.layoutIfNeeded()
        PanelSurface.prepare(session.window)
        session.host.displayIfNeeded()
        let duringResize = try fittedSnapshot(session, fit: false)
        try assertHighlightMatches(first, duringResize)
        try assertHighlightPresent(duringResize)
        session.panel.viewMode = .list
        _ = try fittedSnapshot(session)
        session.panel.viewMode = .grid
        let returned = try fittedSnapshot(session)
        try assertHighlightMatches(first, returned)
        session.host.removeFromSuperview()
    }

    func testOffIconCirclesMatchAcrossFirstRenderInteractionAndSectionToggle() throws {
        let session = try openSurface(interactive: false, installSurface: true)
        let first = try fittedSnapshot(session)
        let ids = try offPlateIDs(first)
        XCTAssertTrue(ids.contains(.airDrop))
        XCTAssertTrue(ids.contains(.screenSaver))
        try assertOffPlatesMatch(first, ids)
        session.panel.viewMode = .grid
        if let control = control(in: session.host, identifier: "section-header-actions-0") {
            control.performClick(nil)
            control.performClick(nil)
        }
        session.panel.hover(.tile(.screenSaver))
        session.panel.notePanelClosed()
        let afterClick = try fittedSnapshot(session)
        try assertOffPlatesMatch(first, ids, later: afterClick)
        for section in ToggleSection.allCases {
            toggle(section, on: session.panel)
            toggle(section, on: session.panel)
            let afterToggle = try fittedSnapshot(session)
            try assertOffPlatesMatch(first, ids, later: afterToggle)
        }
        PanelSurface.prepare(session.window)
        session.host.displayIfNeeded()
        let afterPrepare = try fittedSnapshot(session, fit: false)
        try assertOffPlatesMatch(first, ids, later: afterPrepare)
        session.host.removeFromSuperview()
    }

    func testPreviewAndLivePanelDrawMatchingOffIconCircles() throws {
        let live = try openSurface(interactive: false, installSurface: true)
        let previewPanel = try expandedPanel()
        let previewStore = PanelFrameStore()
        let previewHost = NSHostingView(
            rootView: SettingsPanelPreview(
                controller: offController(),
                panel: previewPanel,
                frameStore: previewStore
            )
            .environment(\.colorScheme, .dark)
        )
        let previewWindow = try mount(previewHost, size: NSSize(width: 360, height: 3600))
        let previewSession = SurfaceSession(
            panel: previewPanel,
            store: previewStore,
            window: previewWindow,
            host: previewHost
        )
        let liveShot = try fittedSnapshot(live)
        let previewShot = try fittedSnapshot(previewSession)
        let ids = try offPlateIDs(liveShot).filter { previewShot.frames[PanelFrameID.plate($0)] != nil }
        XCTAssertTrue(ids.contains(.airDrop))
        XCTAssertTrue(ids.contains(.screenSaver))
        for id in ids {
            let liveLift = try XCTUnwrap(plateLift(liveShot, id))
            let previewLift = try XCTUnwrap(plateLift(previewShot, id))
            XCTAssertGreaterThan(liveLift, 0.03, "\(id)")
            XCTAssertGreaterThan(previewLift, 0.03, "\(id)")
            XCTAssertEqual(liveLift, previewLift, accuracy: 0.04, "\(id)")
        }
        live.host.removeFromSuperview()
        previewHost.removeFromSuperview()
    }

    func testDefaultLayoutFitsEveryActionLabelWithoutScrolling() throws {
        let panel = TogglePanelModel(defaults: try freshDefaults())
        let controller = SystemController()
        controller.airDropMode = "Contacts Only"
        controller.keepAwake = true
        controller.keepAwakeUntil = controller.keepAwakeClock.addingTimeInterval(42 * 60)
        let store = PanelFrameStore()
        let host = NSHostingView(
            rootView: ContentView(controller: controller, panel: panel, isInteractive: false, frameStore: store)
                .environment(\.colorScheme, .dark)
        )
        let window = try mount(host, size: NSSize(width: ContentView.width, height: 720))
        defer { window.orderOut(nil); host.removeFromSuperview() }
        let session = SurfaceSession(panel: panel, store: store, window: window, host: host)
        let shot = try fittedSnapshot(session)
        let bounds = try XCTUnwrap(store.root)
        let bottom = bounds.height - GridTileLabel.panelContentPadding
        XCTAssertLessThanOrEqual(bounds.height, 600)
        for id in ToggleID.actionOrder where !id.inMoreMenu {
            let label = try XCTUnwrap(shot.frames[PanelFrameID.label(id)], id.title)
            XCTAssertLessThanOrEqual(label.maxY, bottom + 1, id.title)
        }
        let row = try panel.state.favorites.map { try XCTUnwrap(shot.frames[PanelFrameID.cell($0)]) }
        XCTAssertEqual(row.count, 4)
        XCTAssertTrue(row.allSatisfy { abs($0.minY - row[0].minY) < 1 })
    }

    func testMicMuteAndActiveFocusRenderGlyphsAndLabelsInBothLayouts() throws {
        var power = PowerReading()
        power.watts = 38
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            let controller = SystemController(energy: EnergyMonitor(
                showing: EnergyReport(power: power, systemWatts: 38), defaults: try freshDefaults()
            ))
            controller.keepAwake = true
            controller.keepAwakeUntil = controller.keepAwakeClock.addingTimeInterval(45 * 60)
            controller.airDropMode = "Contacts Only"
            controller.audioDevices = [AudioDevice(id: 1, name: "Studio Speakers")]
            controller.audioOutputID = 1
            controller.refreshTargeted([
                RefreshProbe(key: "wifi") { .wifi(isOn: true, available: true, networkName: "Home Wi-Fi") },
                RefreshProbe(key: "bluetooth") { .bluetooth(true) },
                RefreshProbe(key: "trueTone") { .trueTone(enabled: true, available: true) },
                RefreshProbe(key: "audioInput") {
                    .audioInput(
                        devices: [AudioDevice(id: 42, name: "Desk Mic")],
                        current: 42
                    )
                },
                RefreshProbe(key: "micMute") { .micMute(.allMuted) },
                RefreshProbe(key: "doNotDisturb") {
                    .focus(FocusStatus(isActive: true, modeIdentifier: "com.apple.sleep.sleep-mode", modeName: "Sleep"))
                },
            ])
            let deadline = Date().addingTimeInterval(2)
            while (!controller.micMuteAvailable || !controller.micMuted || controller.doNotDisturbActive != true)
                && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            XCTAssertTrue(controller.micMuteAvailable)
            XCTAssertTrue(controller.micMuted)
            XCTAssertEqual(controller.doNotDisturbActive, true)

            for mode in [PanelViewMode.grid, .list] {
                let panel = TogglePanelModel(defaults: try freshDefaults())
                panel.viewMode = mode
                let store = PanelFrameStore()
                let view = ContentView(
                    controller: controller, panel: panel, isInteractive: false, maxScrollHeight: 620, frameStore: store
                )
                .background(scheme == .dark ? Color(white: 0.12) : Color(white: 0.95))
                .environment(\.colorScheme, scheme)
                .transaction { $0.disablesAnimations = true }
                let host = NSHostingView(rootView: view)
                let window = try mount(host, size: NSSize(width: ContentView.width, height: 720), scheme: scheme)
                window.backgroundColor = scheme == .dark ? NSColor(white: 0.12, alpha: 1) : NSColor(white: 0.95, alpha: 1)
                defer { window.orderOut(nil); window.contentView = nil }
                let shot = try fittedSnapshot(
                    SurfaceSession(panel: panel, store: store, window: window, host: host),
                    prepareSurface: false
                )
                if let dir = ProcessInfo.processInfo.environment["TOGGLE_SHOTS"] {
                    let data = try XCTUnwrap(shot.rep.representation(using: .png, properties: [:]))
                    try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("panel-\(mode.rawValue)-\(scheme).png"))
                }
                for button in [PanelViewMode.grid, .list] {
                    let frame = try XCTUnwrap(shot.frames[PanelFrameID.mode(button)])
                    XCTAssertGreaterThan(inkPixels(in: frame, shot: shot, light: scheme == .dark), 4)
                }
                for id in [ToggleID.micMute, .doNotDisturb] {
                    let context = "\(mode) \(scheme) \(id)"
                    let plate = try XCTUnwrap(shot.frames[PanelFrameID.plate(id)], context)
                    let label = try XCTUnwrap(shot.frames[PanelFrameID.label(id)], context)
                    let sample = try XCTUnwrap(shot.color(at: CGPoint(x: plate.midX, y: plate.minY + 4)))
                    let tint = try XCTUnwrap(components(sample))
                    XCTAssertGreaterThan(tint[id == .micMute ? 0 : 2] - tint[1], 0.15, context)
                    let center = plate.insetBy(dx: plate.width * 0.27, dy: plate.height * 0.27)
                    XCTAssertGreaterThan(inkPixels(in: center, shot: shot, light: true), 6, "Glyph " + context)
                    let bgSample = shot.color(at: CGPoint(x: label.minX + 1, y: label.minY + 1)).flatMap(components)
                    let bgInfo = bgSample.map { $0.map { String(format: "%.2f", $0) }.joined(separator: ",") } ?? "nil"
                    XCTAssertGreaterThan(inkPixels(in: label, shot: shot, light: scheme == .dark), 12, "Label " + context + " bg=" + bgInfo)
                    XCTAssertGreaterThan(inkPixels(in: label, shot: shot, light: scheme == .light), 12, "Background " + context + " bg=" + bgInfo)
                }
            }
        }
    }

    private func inkPixels(in rect: CGRect, shot: PanelSnapshot, light: Bool) -> Int {
        var count = 0
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) {
                guard let color = shot.color(at: CGPoint(x: x, y: y)),
                      let rgb = components(color),
                      rgb[3] > 0.5 else { continue }
                if light ? rgb.prefix(3).allSatisfy({ $0 > 0.75 }) : rgb.prefix(3).allSatisfy({ $0 < 0.25 }) {
                    count += 1
                }
            }
        }
        return count
    }

    func testHoverPlateIsAFaintFlatFill() throws {
        XCTAssertGreaterThanOrEqual(HoverPlateMetrics.opacity, 0.06)
        XCTAssertLessThanOrEqual(HoverPlateMetrics.opacity, 0.10)
        XCTAssertGreaterThan(HoverPlateMetrics.pressedOpacity, HoverPlateMetrics.opacity)
        XCTAssertLessThanOrEqual(HoverPlateMetrics.pressedOpacity, 0.14)
        let grid = try String(contentsOf: sourcesDirectory().appendingPathComponent("GridPanel.swift"), encoding: .utf8)
        let plate = try plateSource(grid)
        for banned in ["glassEffect", "Material", "stroke", "border", "shadow", "NSVisualEffect"] {
            XCTAssertFalse(plate.localizedCaseInsensitiveContains(banned), banned)
        }
        _ = NSApplication.shared
        let plateView = HoverPlate(pressed: false)
            .frame(width: 90, height: 56)
            .padding(10)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: plateView)
        renderer.scale = 1
        renderer.isOpaque = true
        renderer.proposedSize = ProposedViewSize(width: 110, height: 76)
        let image = try XCTUnwrap(renderer.nsImage)
        let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        let center = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2))
        let edge = try XCTUnwrap(rep.colorAt(x: Int(Double(rep.pixelsWide) * 0.16), y: rep.pixelsHigh / 2))
        XCTAssertLessThanOrEqual(channelDelta(center, edge), 1)
        let parts = try XCTUnwrap(components(center))
        let luminance = (parts[0] + parts[1] + parts[2]) / 3
        XCTAssertGreaterThan(luminance, 0.04)
        XCTAssertLessThan(luminance, 0.14)
        let host = NSHostingView(rootView: HoverPlate(pressed: false).frame(width: 90, height: 56))
        host.frame = NSRect(x: 0, y: 0, width: 90, height: 56)
        let window = borderlessPanel()
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        host.displayIfNeeded()
        XCTAssertFalse(containsVisualEffect(host))
        assertNoPlateShadow(host)
        host.removeFromSuperview()
    }

    func testSettingsPreviewMatchesTheLivePanel() throws {
        let settings = try String(
            contentsOf: sourcesDirectory().appendingPathComponent("SettingsView.swift"),
            encoding: .utf8
        )
        let content = try String(
            contentsOf: sourcesDirectory().appendingPathComponent("ContentView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(content.contains("GridPanel("))
        XCTAssertTrue(content.contains("ListPanel("))
        XCTAssertTrue(content.contains("PanelIdentityMarker()"))
        XCTAssertFalse(settings.contains("PanelCardBackground"))
        XCTAssertFalse(settings.contains("struct PanelPreview"))
        guard let previewStart = settings.range(of: "struct SettingsPanelPreview"),
              let previewEnd = settings.range(of: "private struct PreviewSizeKey") else {
            XCTFail("missing settings preview")
            return
        }
        let preview = settings[previewStart.lowerBound..<previewEnd.lowerBound]
        XCTAssertTrue(preview.contains("ContentView("))
        XCTAssertFalse(preview.contains("GridPanel("))
        XCTAssertFalse(preview.contains("ListPanel("))
        XCTAssertFalse(preview.contains("RoundedRectangle"))
        _ = NSApplication.shared
        let controller = SystemController()
        let panel = TogglePanelModel(defaults: try freshDefaults())
        for section in panel.state.collapsed {
            panel.toggleCollapsed(section)
        }
        let live = NSHostingView(
            rootView: ContentView(controller: controller, panel: panel, isInteractive: false)
        )
        let previewHost = NSHostingView(
            rootView: SettingsPanelPreview(controller: controller, panel: panel)
                .frame(width: 360, height: 1400)
        )
        let window = borderlessPanel()
        window.setContentSize(NSSize(width: 360, height: 1400))
        for host in [live as NSView, previewHost as NSView] {
            host.frame = NSRect(x: 0, y: 0, width: 360, height: 1400)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            window.layoutIfNeeded()
            XCTAssertTrue(containsPanelIdentity(host))
        }
        live.removeFromSuperview()
    }

    func testLabelledControlsDoNotDeclareHelp() throws {
        let root = try sourcesDirectory()
        let grid = try String(contentsOf: root.appendingPathComponent("GridPanel.swift"), encoding: .utf8)
        let list = try String(contentsOf: root.appendingPathComponent("ListPanel.swift"), encoding: .utf8)
        let content = try String(contentsOf: root.appendingPathComponent("ContentView.swift"), encoding: .utf8)
        XCTAssertFalse(grid.contains(".help("))
        XCTAssertTrue(list.contains(".modifier(OptionHelp("))
        XCTAssertFalse(grid.contains("List {"))
        XCTAssertFalse(list.contains("List {"))
        XCTAssertFalse(grid.contains("Section {"))
        XCTAssertFalse(list.contains("Section {"))
        XCTAssertEqual(content.components(separatedBy: ".help(").count - 1, 2)
        XCTAssertTrue(content.contains(".help(action.accessibilityLabel)"))
        XCTAssertTrue(content.contains(".help(title)"))
        for call in [
            "notePanelOpened()",
            "notePanelClosed()",
            "notePanelResignedKey()",
            "notePanelHidden()",
            "notePanelOccluded()",
        ] {
            XCTAssertTrue(content.contains(call), call)
        }
    }

    private struct SurfaceSession {
        var panel: TogglePanelModel
        var store: PanelFrameStore
        var window: NSWindow
        var host: NSView
    }

    private func expandedPanel() throws -> TogglePanelModel {
        let panel = TogglePanelModel(defaults: try freshDefaults())
        for section in ToggleSection.allCases where panel.state.collapsed.contains(section) {
            panel.toggleCollapsed(section)
        }
        panel.viewMode = .grid
        return panel
    }

    private func offController() -> SystemController {
        let controller = SystemController()
        controller.hideDesktopIcons = true
        return controller
    }

    private func openSurface(interactive: Bool, installSurface: Bool) throws -> SurfaceSession {
        let panel = try expandedPanel()
        let store = PanelFrameStore()
        let host = NSHostingView(
            rootView: SurfaceHost(
                controller: offController(),
                panel: panel,
                store: store,
                scheme: .dark,
                interactive: interactive,
                installSurface: installSurface
            )
        )
        let window = try mount(host, size: NSSize(width: ContentView.width, height: 900))
        return SurfaceSession(panel: panel, store: store, window: window, host: host)
    }

    private func mount(_ host: NSView, size: NSSize, scheme: ColorScheme = .dark) throws -> NSWindow {
        _ = NSApplication.shared
        let window = borderlessPanel()
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        host.appearance = window.appearance
        window.setContentSize(size)
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.orderFrontRegardless()
        return window
    }

    private func fittedSnapshot(
        _ session: SurfaceSession,
        fit: Bool = true,
        prepareSurface: Bool = true
    ) throws -> PanelSnapshot {
        if fit {
            for _ in 0..<2 {
                session.host.layoutSubtreeIfNeeded()
                session.window.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.12))
                guard let root = session.store.root, root.width > 1, root.height > 1 else { continue }
                let size = NSSize(width: ceil(root.width), height: ceil(root.height))
                let current = session.host.bounds.size
                guard abs(current.width - size.width) > 1 || abs(current.height - size.height) > 1 else { continue }
                session.window.setContentSize(size)
                session.host.frame = NSRect(origin: .zero, size: size)
            }
        }
        session.host.layoutSubtreeIfNeeded()
        session.window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        session.host.layoutSubtreeIfNeeded()
        session.window.displayIfNeeded()
        if prepareSurface {
            PanelSurface.prepare(session.window)
            session.host.displayIfNeeded()
        }
        let measured = alignedFrames(session.store.localFrames(), mode: session.panel.viewMode)
        XCTAssertFalse(measured.isEmpty, measured.keys.sorted().joined(separator: ", "))
        let captured = try XCTUnwrap(capture(session.host))
        let flip = try resolvedFlip(
            rep: captured.rep,
            scale: captured.scale,
            frames: measured,
            mode: session.panel.viewMode
        )
        return PanelSnapshot(
            rep: captured.rep,
            scale: captured.scale,
            flipY: flip,
            frames: measured,
            mode: session.panel.viewMode
        )
    }

    private func toggle(_ section: ToggleSection, on panel: TogglePanelModel) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            panel.toggleCollapsed(section)
        }
    }

    private func control(in view: NSView, identifier: String) -> NSControl? {
        if view.accessibilityIdentifier() == identifier, let control = view as? NSControl {
            return control
        }
        for subview in view.subviews {
            if let found = control(in: subview, identifier: identifier) { return found }
        }
        return nil
    }

    private func assertHighlightPresent(
        _ shot: PanelSnapshot,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let grid = try XCTUnwrap(shot.frames[PanelFrameID.mode(.grid)], file: file, line: line)
        let list = try XCTUnwrap(shot.frames[PanelFrameID.mode(.list)], file: file, line: line)
        let delta = meanRingDelta(shot, grid, list)
        XCTAssertGreaterThan(delta, 6, "grid \(grid) list \(list)", file: file, line: line)
    }

    private func assertHighlightMatches(
        _ first: PanelSnapshot,
        _ next: PanelSnapshot,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let grid = try XCTUnwrap(first.frames[PanelFrameID.mode(.grid)], file: file, line: line)
        let later = try XCTUnwrap(next.frames[PanelFrameID.mode(.grid)], file: file, line: line)
        let samples = ringPoints(in: grid)
        XCTAssertGreaterThan(samples.count, 20, file: file, line: line)
        var mismatches: [CGPoint] = []
        for point in samples {
            let other = CGPoint(x: later.minX + (point.x - grid.minX), y: later.minY + (point.y - grid.minY))
            guard let before = first.color(at: point), let after = next.color(at: other) else {
                mismatches.append(point)
                continue
            }
            if channelDelta(before, after) > 1 {
                mismatches.append(point)
                if mismatches.count == 6 { break }
            }
        }
        XCTAssertTrue(
            mismatches.isEmpty,
            mismatches.map { "\(Int($0.x)),\(Int($0.y))" }.joined(separator: " "),
            file: file,
            line: line
        )
    }

    private func meanRingDelta(_ shot: PanelSnapshot, _ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        var total: CGFloat = 0
        var count: CGFloat = 0
        for point in ringPoints(in: lhs) {
            let mapped = CGPoint(x: rhs.minX + (point.x - lhs.minX), y: rhs.minY + (point.y - lhs.minY))
            guard let left = shot.color(at: point), let right = shot.color(at: mapped) else { continue }
            total += channelDelta(left, right)
            count += 1
        }
        guard count > 0 else { return 0 }
        return total / count
    }

    private func ringPoints(in rect: CGRect) -> [CGPoint] {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let limit = min(rect.width, rect.height) / 2 - 1
        return points(in: rect).filter { point in
            let dx = point.x - center.x
            let dy = point.y - center.y
            let distance = (dx * dx + dy * dy).squareRoot()
            return distance >= 10 && distance <= limit
        }
    }

    private func offPlateIDs(_ shot: PanelSnapshot) throws -> [ToggleID] {
        let ids = ToggleID.allCases.filter { shot.frames[PanelFrameID.plate($0)] != nil }
        XCTAssertFalse(ids.isEmpty, shot.frames.keys.sorted().joined(separator: ", "))
        return ids
    }

    private func assertOffPlatesMatch(
        _ first: PanelSnapshot,
        _ ids: [ToggleID],
        later: PanelSnapshot? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let reference = try XCTUnwrap(plateLift(first, .screenSaver), file: file, line: line)
        XCTAssertGreaterThan(reference, 0.03, file: file, line: line)
        for id in ids {
            let lift = try XCTUnwrap(plateLift(first, id), "\(id)", file: file, line: line)
            XCTAssertEqual(lift, reference, accuracy: 0.025, "\(id)", file: file, line: line)
            guard let later else { continue }
            let again = try XCTUnwrap(plateLift(later, id), "\(id)", file: file, line: line)
            XCTAssertEqual(again, reference, accuracy: 0.025, "\(id)", file: file, line: line)
            let before = try XCTUnwrap(plateColor(first, id), "\(id)", file: file, line: line)
            let after = try XCTUnwrap(plateColor(later, id), "\(id)", file: file, line: line)
            XCTAssertLessThanOrEqual(channelDelta(before, after), 2, "\(id)", file: file, line: line)
        }
    }

    private func plateLift(_ shot: PanelSnapshot, _ id: ToggleID) -> CGFloat? {
        guard let inner = plateColor(shot, id), let outer = plateGap(shot, id) else { return nil }
        return luminance(inner) - luminance(outer)
    }

    private func plateColor(_ shot: PanelSnapshot, _ id: ToggleID) -> NSColor? {
        guard let plate = shot.frames[PanelFrameID.plate(id)] else { return nil }
        return shot.color(at: CGPoint(x: plate.midX, y: plate.minY + 4))
    }

    private func plateGap(_ shot: PanelSnapshot, _ id: ToggleID) -> NSColor? {
        guard let plate = shot.frames[PanelFrameID.plate(id)] else { return nil }
        return shot.color(at: CGPoint(x: plate.midX, y: plate.maxY + 2))
    }

    private func luminance(_ color: NSColor) -> CGFloat {
        guard let parts = components(color) else { return 0 }
        return (parts[0] + parts[1] + parts[2]) / 3
    }

    private func render(
        _ controller: SystemController,
        mode: PanelViewMode,
        scheme: ColorScheme,
        hovered: PanelHoverTarget?,
        prepared: TogglePanelModel? = nil
    ) throws -> PanelSnapshot {
        _ = NSApplication.shared
        let panel: TogglePanelModel
        if let prepared {
            panel = prepared
        } else {
            panel = TogglePanelModel(defaults: try freshDefaults())
            for section in panel.state.collapsed {
                panel.toggleCollapsed(section)
            }
        }
        panel.viewMode = mode
        if let hovered { panel.hover(hovered) }
        let store = PanelFrameStore()
        let width: CGFloat = mode == .list ? 320 : 340
        let height: CGFloat = 1200
        let root = PanelBitmapHost(
            controller: controller,
            panel: panel,
            store: store,
            scheme: scheme,
            canvas: CGSize(width: width, height: height)
        )
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = borderlessPanel()
        window.setContentSize(NSSize(width: width, height: height))
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let measured = alignedFrames(store.localFrames(), mode: mode)
        XCTAssertFalse(measured.isEmpty, measured.keys.sorted().joined(separator: ", "))
        let captured = try XCTUnwrap(capture(host))
        let flip = try resolvedFlip(rep: captured.rep, scale: captured.scale, frames: measured, mode: mode)
        window.contentView = nil
        return PanelSnapshot(rep: captured.rep, scale: captured.scale, flipY: flip, frames: measured, mode: mode)
    }

    private func capture(_ host: NSView) -> (rep: NSBitmapImageRep, scale: CGFloat)? {
        let bounds = host.bounds
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let scale = max(host.window?.backingScaleFactor ?? 1, 1)
        let pixelsWide = max(Int((bounds.width * scale).rounded()), 1)
        let pixelsHigh = max(Int((bounds.height * scale).rounded()), 1)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsWide,
            pixelsHigh: pixelsHigh,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = bounds.size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        host.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            host.displayIgnoringOpacity(bounds, in: context)
            NSGraphicsContext.restoreGraphicsState()
            if imageSpread(rep) <= 1, let layer = host.layer {
                context.cgContext.saveGState()
                context.cgContext.scaleBy(x: scale, y: scale)
                layer.render(in: context.cgContext)
                context.cgContext.restoreGState()
            }
            if imageSpread(rep) <= 1 {
                let pdf = NSPDFImageRep(data: host.dataWithPDF(inside: bounds))
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                pdf?.draw(in: bounds)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        return (rep, CGFloat(rep.pixelsWide) / bounds.width)
    }

    private func assertCellCornersMatchCard(_ shot: PanelSnapshot) throws {
        let cells = shot.frames.filter { $0.key.hasPrefix("cell-") }
        XCTAssertFalse(cells.isEmpty)
        for (_, cell) in cells {
            let card = try XCTUnwrap(cardFrame(containing: CGPoint(x: cell.midX, y: cell.midY), in: shot.frames))
            let header = try XCTUnwrap(headerFrame(in: card, frames: shot.frames))
            let reference = try referenceColor(shot, card: card, header: header)
            for point in [
                CGPoint(x: cell.minX + 6, y: cell.minY + 6),
                CGPoint(x: cell.maxX - 6, y: cell.minY + 6),
            ] {
                let sample = try XCTUnwrap(shot.color(at: point))
                XCTAssertLessThanOrEqual(channelDelta(reference, sample), 1)
            }
        }
    }

    private func assertHeadersMatchCard(_ shot: PanelSnapshot) throws {
        let headers = placedHeaders(shot.frames, mode: shot.mode)
        XCTAssertFalse(headers.isEmpty)
        for (id, header) in headers {
            let card = try XCTUnwrap(cardFrame(containing: CGPoint(x: header.midX, y: header.midY), in: shot.frames))
            let reference = try referenceColor(shot, card: card, header: header)
            let glyphs = glyphFrames(id: id, header: header, card: card, frames: shot.frames)
            var obstacles = [glyphs.title]
            if let chevron = glyphs.chevron { obstacles.append(chevron) }
            if let icons = glyphs.icons { obstacles.append(icons) }
            let radius = cardRadius(header: header, card: card)
            let mismatches = mismatchedPoints(
                in: header,
                shot: shot,
                obstacles: obstacles,
                inflate: 4,
                card: card,
                radius: radius
            ) { sample in
                channelDelta(reference, sample.color) > 1
            }
            XCTAssertGreaterThan(
                sampledCount(in: header, obstacles: obstacles, inflate: 4, card: card, radius: radius),
                0,
                id
            )
            XCTAssertTrue(mismatches.isEmpty, "\(id) \(mismatches.prefix(4))")
        }
    }

    private func assertHoverChangesChevronOnly(
        _ rested: PanelSnapshot,
        _ hovered: PanelSnapshot,
        header id: String
    ) throws {
        let headerFrame = try XCTUnwrap(placedHeaders(rested.frames, mode: rested.mode).first { $0.key == id }?.value)
        let card = try XCTUnwrap(cardFrame(containing: CGPoint(x: headerFrame.midX, y: headerFrame.midY), in: rested.frames))
        let chevron = try XCTUnwrap(glyphFrames(id: id, header: headerFrame, card: card, frames: rested.frames).chevron)
        try assertRegionMatches(rested, hovered, header: headerFrame, chevron: chevron)
    }

    private func assertRegionMatches(
        _ rested: PanelSnapshot,
        _ hovered: PanelSnapshot,
        header: CGRect,
        chevron: CGRect?
    ) throws {
        let obstacles = chevron.map { [$0] } ?? []
        let mismatches = mismatchedPoints(in: header, shot: hovered, obstacles: obstacles, inflate: 6) { sample in
            guard let before = rested.color(at: sample.point) else { return true }
            return channelDelta(before, sample.color) > 1
        }
        XCTAssertTrue(
            mismatches.isEmpty,
            mismatches.prefix(4).map { "\($0.x),\($0.y)" }.joined(separator: ", ")
        )
    }

    private func referenceColor(
        _ shot: PanelSnapshot,
        card: CGRect,
        header: CGRect
    ) throws -> NSColor {
        let point = CGPoint(x: card.midX, y: header.maxY + 1)
        XCTAssertTrue(card.contains(point))
        XCTAssertFalse(header.insetBy(dx: -0.5, dy: -0.5).contains(point))
        let color = try XCTUnwrap(shot.color(at: point))
        let neighbor = try XCTUnwrap(shot.color(at: CGPoint(x: point.x + 1, y: point.y)))
        XCTAssertLessThanOrEqual(channelDelta(color, neighbor), 1)
        return color
    }

    private func resolvedFlip(
        rep: NSBitmapImageRep,
        scale: CGFloat,
        frames: [String: CGRect],
        mode: PanelViewMode
    ) throws -> Bool {
        let headers = placedHeaders(frames, mode: mode)
        let first = try XCTUnwrap(
            headers.min { $0.value.minY < $1.value.minY },
            frames.keys.sorted().joined(separator: ", ")
        )
        let firstCard = try XCTUnwrap(cardFrame(containing: CGPoint(x: first.value.midX, y: first.value.midY), in: frames))
        let firstTitle = glyphFrames(id: first.key, header: first.value, card: firstCard, frames: frames).title
        func headerScore(_ header: (key: String, value: CGRect), probe: PanelSnapshot) -> CGFloat {
            guard let card = cardFrame(containing: CGPoint(x: header.value.midX, y: header.value.midY), in: frames) else {
                return 0
            }
            let glyphs = glyphFrames(id: header.key, header: header.value, card: card, frames: frames)
            let title = glyphs.title
            let anchor = CGPoint(x: min(title.maxX + 8, header.value.maxX - 2), y: title.midY)
            guard let base = probe.color(at: anchor) else { return 0 }
            let clearEnd = (glyphs.icons?.minX ?? glyphs.chevron?.minX ?? header.value.maxX) - 6
            if clearEnd > anchor.x + 8 {
                let clearMid = CGPoint(x: (anchor.x + clearEnd) / 2, y: title.midY)
                if let sample = probe.color(at: clearMid), channelDelta(base, sample) > 4 {
                    return 0
                }
            }
            var best: CGFloat = 0
            let band = header.value.insetBy(dx: 0, dy: -2)
            var y = band.minY
            while y < band.maxY {
                var x = title.minX
                while x < title.maxX {
                    if let sample = probe.color(at: CGPoint(x: x + 0.5, y: y + 0.5)) {
                        best = max(best, channelDelta(base, sample))
                    }
                    x += 2
                }
                y += 2
            }
            return min(best, 40)
        }
        func score(_ flip: Bool) -> CGFloat {
            let probe = PanelSnapshot(rep: rep, scale: scale, flipY: flip, frames: frames)
            return headers.reduce(0) { $0 + headerScore($1, probe: probe) }
        }
        let upright = score(false)
        let flipped = score(true)
        if upright >= flipped, upright > 8 { return false }
        if flipped > 8 { return true }
        let suffix = String(first.key.dropFirst("header-".count))
        let measured = frames["header-title-" + suffix]
        XCTFail(
            "could not orient upright \(upright) flipped \(flipped) title \(firstTitle) measured \(String(describing: measured)) card \(cardContrast(rep: rep, scale: scale, card: firstCard)) spread \(imageSpread(rep)) px \(rep.pixelsWide)x\(rep.pixelsHigh) keys \(frames.keys.sorted().prefix(8).joined(separator: ","))"
        )
        return false
    }

    private func imageSpread(_ rep: NSBitmapImageRep) -> CGFloat {
        guard let first = rep.colorAt(x: min(8, rep.pixelsWide - 1), y: min(8, rep.pixelsHigh - 1)) else { return -1 }
        var best: CGFloat = 0
        let stepX = max(rep.pixelsWide / 48, 1)
        let stepY = max(rep.pixelsHigh / 48, 1)
        var y = 0
        while y < rep.pixelsHigh {
            var x = 0
            while x < rep.pixelsWide {
                if let sample = rep.colorAt(x: x, y: y) {
                    best = max(best, channelDelta(first, sample))
                }
                x += stepX
            }
            y += stepY
        }
        return best
    }

    private func cardContrast(rep: NSBitmapImageRep, scale: CGFloat, card: CGRect) -> CGFloat {
        func peak(_ flip: Bool) -> CGFloat {
            let probe = PanelSnapshot(rep: rep, scale: scale, flipY: flip, frames: [:])
            guard let base = probe.color(at: CGPoint(x: card.minX + 4, y: card.minY + 4)) else { return -1 }
            var best: CGFloat = 0
            var y = card.minY
            while y < card.maxY {
                var x = card.minX
                while x < card.maxX {
                    if let sample = probe.color(at: CGPoint(x: x, y: y)) {
                        best = max(best, channelDelta(base, sample))
                    }
                    x += 8
                }
                y += 8
            }
            return best
        }
        return max(peak(false), peak(true))
    }

    private func alignedFrames(_ frames: [String: CGRect], mode: PanelViewMode) -> [String: CGRect] {
        guard let card = frames["card-0"],
              let header = frames[PanelFrameID.header(.connectivity, 0)] else { return frames }
        let expected = expectedHeader(in: card, mode: mode)
        let dx = header.minX - expected.minX
        let dy = header.minY - expected.minY
        var aligned: [String: CGRect] = [:]
        for (key, frame) in frames {
            if key.hasPrefix("card-") {
                aligned[key] = frame
            } else {
                aligned[key] = frame.offsetBy(dx: -dx, dy: -dy)
            }
        }
        return aligned
    }

    private func placedHeaders(
        _ frames: [String: CGRect],
        mode: PanelViewMode
    ) -> [(key: String, value: CGRect)] {
        let cards = frames
            .filter { $0.key.hasPrefix("card-") }
            .map(\.value)
            .sorted { $0.minY < $1.minY }
        let headers = headerFrames(in: frames).sorted { $0.value.minY < $1.value.minY }
        return zip(headers, cards).map { header, card in
            (key: header.key, value: expectedHeader(in: card, mode: mode))
        }
    }

    private func expectedHeader(in card: CGRect, mode: PanelViewMode) -> CGRect {
        if mode == .grid {
            let inset = GridTileLabel.cardHorizontalPadding
            return CGRect(x: card.minX + inset, y: card.minY, width: card.width - 2 * inset, height: 28)
        }
        return CGRect(x: card.minX, y: card.minY, width: card.width, height: 28)
    }

    private func glyphFrames(
        id: String,
        header: CGRect,
        card: CGRect,
        frames: [String: CGRect]
    ) -> (title: CGRect, chevron: CGRect?, icons: CGRect?) {
        let suffix = String(id.dropFirst("header-".count))
        if let title = frames["header-title-" + suffix], header.insetBy(dx: -6, dy: -6).intersects(title) {
            let chevron = frames["chevron-" + suffix]
            let icons = frames["header-icons-" + suffix]
            return (
                title,
                chevron.flatMap { header.insetBy(dx: -6, dy: -6).intersects($0) ? $0 : nil },
                icons.flatMap { header.insetBy(dx: -6, dy: -6).intersects($0) ? $0 : nil }
            )
        }
        let inset: CGFloat = abs(header.minX - card.minX) < 2 ? 12 : 0
        let section = ToggleSection.allCases.first { suffix.hasPrefix("\($0.rawValue)-") }
        let font = NSFont.systemFont(
            ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize,
            weight: .semibold
        )
        let text = (section?.title ?? "").uppercased() as NSString
        let size = text.size(withAttributes: [.font: font])
        let title = CGRect(
            x: header.minX + inset,
            y: header.midY - size.height / 2,
            width: size.width,
            height: max(size.height, 1)
        )
        let chevron: CGRect? = inset == 0
            ? CGRect(x: header.maxX - 13, y: header.midY - 6.5, width: 13, height: 13)
            : nil
        return (title, chevron, nil)
    }

    private func headerFrames(in frames: [String: CGRect]) -> [(key: String, value: CGRect)] {
        frames.filter { id, _ in
            id.hasPrefix("header-") && !id.hasPrefix("header-title-") && !id.hasPrefix("header-icons-")
        }
        .map { (key: $0.key, value: $0.value) }
        .sorted { $0.key < $1.key }
    }

    private func cardFrame(containing point: CGPoint, in frames: [String: CGRect]) -> CGRect? {
        frames.first { id, frame in
            id.hasPrefix("card-") && frame.contains(point)
        }?.value
    }

    private func headerFrame(in card: CGRect, frames: [String: CGRect]) -> CGRect? {
        headerFrames(in: frames)
            .map(\.value)
            .filter { card.contains(CGPoint(x: $0.midX, y: $0.midY)) }
            .min { $0.minY < $1.minY }
    }

    private func cardRadius(header: CGRect, card: CGRect) -> CGFloat {
        abs(header.minX - card.minX) < 2 ? 18 : 20
    }

    private func insideCardFill(_ point: CGPoint, card: CGRect, radius: CGFloat) -> Bool {
        let inset = card.insetBy(dx: 1.5, dy: 1.5)
        guard inset.width > 1, inset.height > 1 else { return false }
        let curve = max(radius - 1.5, 0)
        let core = inset.insetBy(dx: curve, dy: curve)
        if core.contains(point) { return true }
        let dx = point.x < core.minX ? core.minX - point.x : max(point.x - core.maxX, 0)
        let dy = point.y < core.minY ? core.minY - point.y : max(point.y - core.maxY, 0)
        if dx == 0, dy == 0 { return inset.contains(point) }
        return dx * dx + dy * dy <= curve * curve
    }

    private func sampledCount(
        in rect: CGRect,
        obstacles: [CGRect],
        inflate: CGFloat,
        card: CGRect? = nil,
        radius: CGFloat = 0
    ) -> Int {
        var count = 0
        for point in points(in: rect) where !blocked(point, obstacles: obstacles, inflate: inflate) {
            if let card, !insideCardFill(point, card: card, radius: radius) { continue }
            count += 1
        }
        return count
    }

    private func mismatchedPoints(
        in rect: CGRect,
        shot: PanelSnapshot,
        obstacles: [CGRect],
        inflate: CGFloat,
        card: CGRect? = nil,
        radius: CGFloat = 0,
        differs: (PanelSample) -> Bool
    ) -> [CGPoint] {
        var mismatches: [CGPoint] = []
        for point in points(in: rect) {
            if blocked(point, obstacles: obstacles, inflate: inflate) { continue }
            if let card, !insideCardFill(point, card: card, radius: radius) { continue }
            guard let color = shot.color(at: point) else {
                mismatches.append(point)
                continue
            }
            if differs(PanelSample(point: point, color: color)) {
                mismatches.append(point)
                if mismatches.count == 8 { break }
            }
        }
        return mismatches
    }

    private func points(in rect: CGRect) -> [CGPoint] {
        let minX = Int(rect.minX.rounded(.up))
        let maxX = Int(rect.maxX.rounded(.down))
        let minY = Int(rect.minY.rounded(.up))
        let maxY = Int(rect.maxY.rounded(.down))
        guard maxX > minX, maxY > minY else { return [] }
        var points: [CGPoint] = []
        for y in minY..<maxY {
            for x in minX..<maxX {
                points.append(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5))
            }
        }
        return points
    }

    private func blocked(_ point: CGPoint, obstacles: [CGRect], inflate: CGFloat) -> Bool {
        obstacles.contains { $0.insetBy(dx: -inflate, dy: -inflate).contains(point) }
    }

    private func channelDelta(_ lhs: NSColor, _ rhs: NSColor) -> CGFloat {
        guard let left = components(lhs), let right = components(rhs) else { return 255 }
        return zip(left, right).map { abs($0 - $1) * 255 }.max() ?? 255
    }

    private func components(_ color: NSColor) -> [CGFloat]? {
        guard let converted = color.usingColorSpace(.sRGB) else { return nil }
        return [
            converted.redComponent,
            converted.greenComponent,
            converted.blueComponent,
            converted.alphaComponent,
        ]
    }

    private func cardProbe(_ shot: PanelSnapshot) throws -> (inside: NSColor, gutter: NSColor) {
        let card = try XCTUnwrap(shot.frames["card-0"])
        XCTAssertGreaterThan(card.minX, 6)
        let inside = try XCTUnwrap(shot.color(at: CGPoint(x: card.minX + 28, y: card.minY + 4)))
        let gutter = try XCTUnwrap(shot.color(at: CGPoint(x: card.minX - 6, y: card.minY + 16)))
        return (inside, gutter)
    }

    private func plateSource(_ grid: String) throws -> String {
        guard let start = grid.range(of: "struct HoverPlate"),
              let end = grid.range(of: "struct PanelHoverTrack") else {
            struct MissingPlate: Error {}
            throw MissingPlate()
        }
        return String(grid[start.lowerBound..<end.lowerBound])
    }

    private func containsVisualEffect(_ view: NSView) -> Bool {
        if view is NSVisualEffectView { return true }
        return view.subviews.contains(where: containsVisualEffect)
    }

    private func assertNoPlateShadow(_ view: NSView) {
        var sawLayer = false
        assertNoShadow(view, sawLayer: &sawLayer)
    }

    private func containsPanelIdentity(_ view: NSView) -> Bool {
        if view.identifier?.rawValue == PanelChrome.identifier { return true }
        return view.subviews.contains(where: containsPanelIdentity)
    }

    private func borderlessPanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 584),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        return panel
    }

    private func assertNoShadow(_ view: NSView, sawLayer: inout Bool) {
        XCTAssertNil(view.shadow)
        if let layer = view.layer {
            sawLayer = true
            assertNoShadow(layer)
        }
        for subview in view.subviews {
            assertNoShadow(subview, sawLayer: &sawLayer)
        }
    }

    private func assertNoShadow(_ layer: CALayer) {
        XCTAssertEqual(layer.shadowOpacity, 0)
        XCTAssertNil(layer.shadowPath)
        layer.sublayers?.forEach(assertNoShadow)
    }

    private func assertNoLabelTooltips(_ view: NSView) {
        if let tip = view.toolTip {
            XCTAssertFalse(isLabelTooltip(tip), tip)
        }
        view.subviews.forEach(assertNoLabelTooltips)
    }

    private func isLabelTooltip(_ tip: String) -> Bool {
        if ToggleSection.allCases.contains(where: { $0.title == tip }) { return true }
        return ToggleID.allCases.contains { id in
            tip == id.title || tip == id.gridTitle || tip.hasPrefix("\(id.title),")
        }
    }

    private func sourcesDirectory() throws -> URL {
        var url = URL(fileURLWithPath: #filePath)
        while url.path != "/" {
            let candidate = url.appendingPathComponent("Sources/Toggle")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
               isDirectory.boolValue {
                return candidate
            }
            url.deleteLastPathComponent()
        }
        struct MissingSources: Error {}
        throw MissingSources()
    }

    private func freshDefaults() throws -> UserDefaults {
        let suite = "TogglePanelChromeTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}

private struct PanelSample {
    var point: CGPoint
    var color: NSColor
}

private struct PanelSnapshot {
    var rep: NSBitmapImageRep
    var scale: CGFloat
    var flipY: Bool
    var frames: [String: CGRect]
    var mode: PanelViewMode = .grid

    func color(at point: CGPoint) -> NSColor? {
        let px = Int((point.x * scale).rounded(.down))
        let py = Int((point.y * scale).rounded(.down))
        guard px >= 0, py >= 0, px < rep.pixelsWide, py < rep.pixelsHigh else { return nil }
        let y = flipY ? (rep.pixelsHigh - 1 - py) : py
        guard y >= 0, y < rep.pixelsHigh else { return nil }
        return rep.colorAt(x: px, y: y)
    }
}

private struct SurfaceHost: View {
    @ObservedObject var controller: SystemController
    @ObservedObject var panel: TogglePanelModel
    var store: PanelFrameStore
    var scheme: ColorScheme
    var interactive: Bool
    var installSurface: Bool

    var body: some View {
        ContentView(
            controller: controller,
            panel: panel,
            isInteractive: interactive,
            maxScrollHeight: 4000,
            frameStore: store
        )
        .background {
            if installSurface {
                PanelCorners()
            }
        }
        .environment(\.colorScheme, scheme)
    }
}

private struct PanelBitmapHost: View {
    @ObservedObject var controller: SystemController
    @ObservedObject var panel: TogglePanelModel
    var store: PanelFrameStore
    var scheme: ColorScheme
    var canvas: CGSize
    @AccessibilityFocusState private var focus: PanelTarget?

    var body: some View {
        let runs = panel.state.sectionRuns(in: panel.state.displayed(using: controller.toggleAvailability))
        Group {
            if panel.viewMode == .grid {
                GridPanel(
                    controller: controller,
                    panel: panel,
                    runs: runs,
                    isInteractive: false,
                    a11yFocus: $focus,
                    frameStore: store
                )
            } else {
                ListPanel(
                    controller: controller,
                    panel: panel,
                    runs: runs,
                    isInteractive: false,
                    expandedID: nil,
                    highlight: 0,
                    a11yFocus: $focus,
                    onToggleExpand: { _ in },
                    onPick: { _, _ in },
                    frameStore: store
                )
            }
        }
        .padding(12)
        .frame(width: canvas.width, height: canvas.height, alignment: .top)
        .background(scheme == .dark ? Color.black : Color.white)
        .coordinateSpace(name: PanelFrameSpace.name)
        .reportPanelRoot(to: store)
        .environment(\.colorScheme, scheme)
        .transaction { $0.disablesAnimations = true }
    }
}

private struct HoverResetHarness: View {
    @ObservedObject var panel: TogglePanelModel

    var body: some View {
        Color.clear
            .frame(width: 10, height: 10)
            .background {
                PanelOpenNotifier(
                    onOpen: { panel.notePanelOpened() },
                    onClose: { panel.notePanelClosed() },
                    onResignKey: { panel.notePanelResignedKey() },
                    onHidden: { panel.notePanelHidden() },
                    onOccluded: { panel.notePanelOccluded() }
                )
            }
    }
}
