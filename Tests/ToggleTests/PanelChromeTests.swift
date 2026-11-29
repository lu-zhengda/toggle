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
        try assertRetainedCardStaysClear(controller)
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
                .environment(\.accessibilityReduceTransparency, true)
        )
        let previewHost = NSHostingView(
            rootView: SettingsPanelPreview(controller: controller, panel: panel)
                .frame(width: 360, height: 1400)
                .environment(\.accessibilityReduceTransparency, true)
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
        XCTAssertFalse(list.contains(".help("))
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
        let renderer = ImageRenderer(content: root)
        renderer.scale = 1
        renderer.isOpaque = false
        renderer.proposedSize = ProposedViewSize(width: width, height: height)
        let image = try XCTUnwrap(renderer.nsImage)
        let measured = alignedFrames(store.localFrames(), mode: mode)
        XCTAssertFalse(measured.isEmpty, measured.keys.sorted().joined(separator: ", "))
        let tiff = try XCTUnwrap(image.tiffRepresentation)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: tiff))
        let scale = CGFloat(rep.pixelsWide) / image.size.width
        XCTAssertGreaterThan(scale, 0)
        let flip = try resolvedFlip(rep: rep, scale: scale, frames: measured, mode: mode)
        return PanelSnapshot(rep: rep, scale: scale, flipY: flip, frames: measured, mode: mode)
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
        let header = try XCTUnwrap(
            headers.min { $0.value.minY < $1.value.minY },
            frames.keys.sorted().joined(separator: ", ")
        )
        let card = try XCTUnwrap(cardFrame(containing: CGPoint(x: header.value.midX, y: header.value.midY), in: frames))
        let title = glyphFrames(id: header.key, header: header.value, card: card, frames: frames).title
        let anchor = CGPoint(x: min(title.maxX + 8, header.value.maxX - 2), y: title.midY)
        func score(_ flip: Bool) -> CGFloat {
            let probe = PanelSnapshot(rep: rep, scale: scale, flipY: flip, frames: frames)
            guard let base = probe.color(at: anchor) else { return 0 }
            var best: CGFloat = 0
            let band = header.value.insetBy(dx: 0, dy: -8)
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
            return best
        }
        let upright = score(false)
        let flipped = score(true)
        if upright >= flipped, upright > 8 { return false }
        if flipped > 8 { return true }
        XCTFail("could not orient upright \(upright) flipped \(flipped) title \(title)")
        return false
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
            return CGRect(x: card.minX + 10, y: card.minY + 9, width: card.width - 20, height: 28)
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

    private func assertRetainedCardStaysClear(_ controller: SystemController) throws {
        let panel = TogglePanelModel(defaults: try freshDefaults())
        for section in panel.state.collapsed {
            panel.toggleCollapsed(section)
        }
        let host = NSHostingView(rootView: CardCycleHost(controller: controller, panel: panel))
        let window = borderlessPanel()
        window.setContentSize(NSSize(width: 340, height: 980))
        host.frame = NSRect(x: 0, y: 0, width: 340, height: 980)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        pump(0.05)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let before = try XCTUnwrap(bitmap(of: host))
        try assertCardPaddingMatchesGutter(before, scale: CGFloat(before.pixelsWide) / host.bounds.width)
        for _ in 0..<2 {
            let button = try XCTUnwrap(sectionHeader(in: host), listedLabels(in: host).joined(separator: ", "))
            button.performClick(nil)
            pump(0.2)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
        let after = try XCTUnwrap(bitmap(of: host))
        try assertCardPaddingMatchesGutter(after, scale: CGFloat(after.pixelsWide) / host.bounds.width)
        host.removeFromSuperview()
    }

    private func assertCardPaddingMatchesGutter(_ rep: NSBitmapImageRep, scale: CGFloat) throws {
        let width = rep.pixelsWide
        let height = rep.pixelsHigh
        var topY = 0
        var best = 0
        for y in 0..<height {
            var red = 0
            var x = 0
            let step = max(width / 30, 1)
            while x < width {
                if let color = rep.colorAt(x: x, y: y), isMarkerRed(color) {
                    red += 1
                }
                x += step
            }
            if red > best {
                best = red
                topY = y
            }
        }
        XCTAssertGreaterThan(best, 2)
        let towardContent = topY < height / 2 ? 1 : -1
        func sample(_ x: CGFloat, _ y: CGFloat) throws -> NSColor {
            let px = min(max(Int((x * scale).rounded()), 0), width - 1)
            let py = topY + towardContent * Int((y * scale).rounded())
            XCTAssertGreaterThanOrEqual(py, 0)
            XCTAssertLessThan(py, height)
            return try XCTUnwrap(rep.colorAt(x: px, y: py))
        }
        let gutter = try sample(4, 18)
        let inside = try sample(40, 18)
        XCTAssertLessThanOrEqual(channelDelta(gutter, inside), 1)
    }

    private func isMarkerRed(_ color: NSColor) -> Bool {
        guard let parts = components(color) else { return false }
        return parts[0] > 0.7 && parts[1] < 0.35 && parts[2] < 0.35
    }

    private func bitmap(of view: NSView) -> NSBitmapImageRep? {
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height > 1,
              let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        view.cacheDisplay(in: bounds, to: rep)
        return rep
    }

    private func pump(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func sectionHeader(in view: NSView) -> NSButton? {
        if let button = view as? NSButton {
            let identifier = button.identifier?.rawValue ?? ""
            let accessID = button.accessibilityIdentifier()
            let label = button.accessibilityLabel()
            if identifier == "section-header-connectivity-0"
                || accessID == "section-header-connectivity-0"
                || label == "Connectivity" {
                return button
            }
        }
        for subview in view.subviews {
            if let found = sectionHeader(in: subview) { return found }
        }
        return nil
    }

    private func listedLabels(in view: NSView) -> [String] {
        var labels: [String] = []
        let label = view.accessibilityLabel()
        if !label.isEmpty {
            labels.append("\(type(of: view)) \(label)")
        }
        for subview in view.subviews {
            labels.append(contentsOf: listedLabels(in: subview))
        }
        return labels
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
                    blocked: false,
                    a11yFocus: $focus,
                    frameStore: store
                )
            } else {
                ListPanel(
                    controller: controller,
                    panel: panel,
                    runs: runs,
                    isInteractive: false,
                    blocked: false,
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

private struct CardCycleHost: View {
    @ObservedObject var controller: SystemController
    @ObservedObject var panel: TogglePanelModel
    @AccessibilityFocusState private var focus: PanelTarget?

    var body: some View {
        let runs = panel.state.sectionRuns(in: panel.state.displayed(using: controller.toggleAvailability))
        GridPanel(
            controller: controller,
            panel: panel,
            runs: runs,
            isInteractive: true,
            blocked: false,
            a11yFocus: $focus
        )
        .padding(12)
        .frame(width: 340, height: 980, alignment: .top)
        .background(Color.black)
        .overlay(alignment: .top) {
            Color.red.frame(height: 3).allowsHitTesting(false)
        }
        .environment(\.colorScheme, .dark)
    }
}
