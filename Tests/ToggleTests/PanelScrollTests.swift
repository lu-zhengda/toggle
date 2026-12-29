import AppKit
import SwiftUI
import XCTest
@testable import Toggle

@MainActor
final class PanelScrollTests: XCTestCase {
    func testThumbIsAbsentWhenEverythingFits() {
        let fits = PanelScrollExtent(offset: 0, content: 300, viewport: 300)
        XCTAssertNil(PanelScrollThumb(fits, track: 296))
        let unmeasured = PanelScrollExtent(offset: 0, content: 600, viewport: nil)
        XCTAssertNil(PanelScrollThumb(unmeasured, track: 296))
        let broken = PanelScrollExtent(offset: .nan, content: 600, viewport: 300)
        XCTAssertNil(PanelScrollThumb(broken, track: 296))
    }

    func testThumbTracksTheOffsetAndStaysInsideTheTrack() throws {
        let track: CGFloat = 296
        let top = try XCTUnwrap(PanelScrollThumb(PanelScrollExtent(offset: 0, content: 600, viewport: 300), track: track))
        XCTAssertEqual(top.length, 148, accuracy: 0.01)
        XCTAssertEqual(top.position, 0, accuracy: 0.01)
        let middle = try XCTUnwrap(
            PanelScrollThumb(PanelScrollExtent(offset: 150, content: 600, viewport: 300), track: track)
        )
        XCTAssertEqual(middle.position, 74, accuracy: 0.01)
        let end = try XCTUnwrap(
            PanelScrollThumb(PanelScrollExtent(offset: 300, content: 600, viewport: 300), track: track)
        )
        XCTAssertEqual(end.position + end.length, track, accuracy: 0.01)
        for offset in [-80, 420] as [CGFloat] {
            let bounced = try XCTUnwrap(
                PanelScrollThumb(PanelScrollExtent(offset: offset, content: 600, viewport: 300), track: track)
            )
            XCTAssertGreaterThanOrEqual(bounced.position, 0)
            XCTAssertLessThanOrEqual(bounced.position + bounced.length, track + 0.01)
        }
    }

    func testThumbKeepsAMinimumLengthForLongContent() throws {
        let thumb = try XCTUnwrap(
            PanelScrollThumb(PanelScrollExtent(offset: 9700, content: 10_000, viewport: 300), track: 296)
        )
        XCTAssertEqual(thumb.length, PanelScrollThumb.minimumLength)
        XCTAssertEqual(thumb.position + thumb.length, 296, accuracy: 0.01)
    }

    func testOverflowingPanelShowsNoSystemScrollerAndKeepsItsFullWidth() throws {
        _ = NSApplication.shared
        for mode in [PanelViewMode.grid, PanelViewMode.list] {
            let suite = "TogglePanelScrollTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let panel = TogglePanelModel(defaults: defaults)
            for section in panel.state.collapsed {
                panel.toggleCollapsed(section)
            }
            panel.viewMode = mode
            let host = NSHostingView(
                rootView: ContentView(
                    controller: SystemController(), panel: panel, isInteractive: false, maxScrollHeight: 280
                )
            )
            let window = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: ContentView.width, height: 480),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            host.frame = NSRect(x: 0, y: 0, width: ContentView.width, height: 480)
            window.contentView = host
            let overflows: (NSScrollView) -> Bool = {
                ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 1 && $0.bounds.height > 100
            }
            XCTAssertTrue(wait(for: host) { self.scrollViews(in: host).contains(where: overflows) }, "\(mode)")
            let scrolls = scrollViews(in: host).filter(overflows)
            XCTAssertFalse(scrolls.isEmpty, "\(mode)")
            for scroll in scrolls {
                let documentHeight = scroll.documentView?.frame.height ?? 0
                XCTAssertGreaterThan(documentHeight, scroll.contentView.bounds.height + 1, "\(mode)")
                XCTAssertTrue(scroll.verticalScroller?.isHidden ?? true, "\(mode)")
                XCTAssertEqual(scroll.contentView.frame.width, scroll.bounds.width, accuracy: 0.5, "\(mode)")
            }
            host.removeFromSuperview()
        }
    }

    func testOnlyAnOffsetChangeCountsAsScrolling() {
        let rest = PanelScrollExtent(offset: 0, content: 600, viewport: 300)
        XCTAssertTrue(PanelScrollExtent(offset: 0.25, content: 600, viewport: 300).scrolled(from: rest))
        XCTAssertFalse(rest.scrolled(from: rest))
        XCTAssertFalse(PanelScrollExtent(offset: 40, content: 520, viewport: 300).scrolled(from: rest))
        XCTAssertFalse(PanelScrollExtent(offset: 40, content: 600, viewport: 260).scrolled(from: rest))
        XCTAssertFalse(rest.scrolled(from: PanelScrollExtent(offset: nil, content: 600, viewport: 300)))
    }

    func testScrollingReportsTheOffsetContentAndViewport() throws {
        _ = NSApplication.shared
        let probe = ExtentProbe()
        let host = NSHostingView(
            rootView: PanelScroll { Color.clear.frame(height: 900) }
                .frame(width: 200, height: 300)
                .onPreferenceChange(PanelScrollExtentKey.self) { probe.extent = $0 }
        )
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 300),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 300)
        window.contentView = host
        defer { host.removeFromSuperview() }
        XCTAssertTrue(wait(for: host) {
            probe.extent == PanelScrollExtent(offset: 0, content: 900, viewport: 300)
        }, "\(probe.extent)")
        let scroll = try XCTUnwrap(scrollViews(in: host).first)
        let rest = probe.extent
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 240))
        scroll.reflectScrolledClipView(scroll.contentView)
        XCTAssertTrue(wait(for: host) { abs((probe.extent.offset ?? 0) - 240) < 0.5 }, "\(probe.extent)")
        XCTAssertTrue(probe.extent.scrolled(from: rest))
        let thumb = try XCTUnwrap(PanelScrollThumb(probe.extent, track: 296))
        XCTAssertEqual(thumb.position, (296 - thumb.length) * 0.4, accuracy: 0.5)
    }

    private func wait(for host: NSView, until condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            host.layoutSubtreeIfNeeded()
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        var found: [NSScrollView] = []
        if let scroll = view as? NSScrollView { found.append(scroll) }
        for subview in view.subviews {
            found.append(contentsOf: scrollViews(in: subview))
        }
        return found
    }
}

@MainActor
private final class ExtentProbe {
    var extent = PanelScrollExtent()
}
