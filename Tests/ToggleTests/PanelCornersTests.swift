import AppKit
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
        view.removeFromSuperview()
    }
}
