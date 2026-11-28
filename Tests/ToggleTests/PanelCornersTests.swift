import AppKit
import SwiftUI
import XCTest
@testable import Toggle

final class PanelCornersTests: XCTestCase {
    @MainActor
    func testCornersApplyWhenAttachedToWindow() throws {
        _ = NSApplication.shared
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 284, height: 364),
                            styleMask: [.borderless], backing: .buffered, defer: false)
        let view = PanelCorners.CornerView()
        panel.contentView?.addSubview(view)
        let layer = try XCTUnwrap(panel.contentView?.superview?.layer)
        XCTAssertEqual(layer.cornerRadius, 26)
        XCTAssertEqual(layer.cornerCurve, .continuous)
        XCTAssertFalse(layer.masksToBounds)
        XCTAssertGreaterThan(layer.shadowOpacity, 0)
        XCTAssertFalse(panel.isOpaque)
        XCTAssertFalse(panel.hasShadow)
        XCTAssertEqual(panel.backgroundColor, .clear)
        let contentLayer = try XCTUnwrap(panel.contentView?.layer)
        XCTAssertFalse(contentLayer.isOpaque)
        XCTAssertEqual(contentLayer.backgroundColor?.alpha ?? 1, 0, accuracy: 0.001)
        XCTAssertEqual(contentLayer.cornerRadius, PanelSurface.cornerRadius)
        XCTAssertTrue(contentLayer.masksToBounds)
        view.removeFromSuperview()
    }

    @MainActor
    func testFullSizeBackingsAreClippedToTheGlass() throws {
        _ = NSApplication.shared
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 284, height: 364),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let bounds = try XCTUnwrap(panel.contentView?.bounds)
        let effect = NSVisualEffectView(frame: bounds)
        let host = NSHostingView(rootView: Color.clear)
        panel.contentView?.addSubview(effect)
        panel.contentView?.addSubview(host)
        effect.frame = bounds
        host.frame = bounds
        let view = PanelCorners.CornerView()
        panel.contentView?.addSubview(view)
        effect.frame = bounds
        host.frame = bounds
        PanelSurface.prepare(panel)
        for backing in [effect as NSView, host as NSView] {
            let layer = try XCTUnwrap(backing.layer)
            XCTAssertEqual(layer.cornerRadius, PanelSurface.cornerRadius)
            XCTAssertTrue(layer.masksToBounds)
            XCTAssertFalse(layer.isOpaque)
            XCTAssertEqual(layer.backgroundColor?.alpha ?? 1, 0, accuracy: 0.001)
        }
        XCTAssertFalse(panel.isOpaque)
        XCTAssertFalse(panel.hasShadow)
        view.removeFromSuperview()
    }
}
