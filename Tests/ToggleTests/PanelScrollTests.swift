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
            for _ in 0..<3 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            let scrolls = scrollViews(in: host).filter { $0.bounds.height > 100 }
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

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        var found: [NSScrollView] = []
        if let scroll = view as? NSScrollView { found.append(scroll) }
        for subview in view.subviews {
            found.append(contentsOf: scrollViews(in: subview))
        }
        return found
    }
}
