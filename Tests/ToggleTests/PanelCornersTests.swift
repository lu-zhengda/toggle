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
        XCTAssertEqual(layer.shadowOpacity, 0)
        XCTAssertNil(layer.shadowPath)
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

    @MainActor
    func testPreparedSurfaceLeavesNoLayerShadow() throws {
        _ = NSApplication.shared
        let windows: [NSWindow] = [
            NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 284, height: 364),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            ),
            NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 284, height: 364),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            ),
        ]
        for window in windows {
            let content = try XCTUnwrap(window.contentView)
            let frame = try XCTUnwrap(content.superview)
            content.wantsLayer = true
            frame.wantsLayer = true
            seedShadow(content.layer)
            seedShadow(frame.layer)
            seedShadow(frame.layer?.superlayer)
            PanelSurface.prepare(window)
            XCTAssertFalse(window.isOpaque)
            XCTAssertEqual(window.backgroundColor, .clear)
            XCTAssertFalse(window.hasShadow)
            assertNoShadow(from: content)
        }
    }

    private func seedShadow(_ layer: CALayer?) {
        layer?.shadowOpacity = 0.28
        layer?.shadowRadius = 16
        layer?.shadowOffset = .zero
        layer?.shadowColor = NSColor.black.cgColor
        guard let layer else { return }
        layer.shadowPath = CGPath(rect: layer.bounds, transform: nil)
    }

    private func assertNoShadow(from content: NSView, file: StaticString = #filePath, line: UInt = #line) {
        var seenViews = Set<ObjectIdentifier>()
        var current: NSView? = content
        var sawLayer = false
        while let next = current, seenViews.insert(ObjectIdentifier(next)).inserted {
            if let layer = next.layer {
                sawLayer = true
                var seenLayers = Set<ObjectIdentifier>()
                var ancestor: CALayer? = layer
                while let parent = ancestor, seenLayers.insert(ObjectIdentifier(parent)).inserted {
                    XCTAssertEqual(parent.shadowOpacity, 0, file: file, line: line)
                    XCTAssertNil(parent.shadowPath, file: file, line: line)
                    ancestor = parent.superlayer
                }
            }
            current = next.superview
        }
        XCTAssertTrue(sawLayer, file: file, line: line)
    }
}
