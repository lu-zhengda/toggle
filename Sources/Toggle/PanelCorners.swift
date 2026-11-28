import SwiftUI
import AppKit

/// One transparent window surface with a continuous corner radius.
struct PanelCorners: NSViewRepresentable {
    func makeNSView(context: Context) -> CornerView { CornerView() }
    func updateNSView(_ view: CornerView, context: Context) {}

    final class CornerView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        override func layout() {
            super.layout()
            apply()
        }

        private func apply() {
            guard let window else { return }
            PanelSurface.prepare(window)
        }
    }
}

@MainActor
enum PanelSurface {
    static let cornerRadius: CGFloat = 26

    static func prepare(_ window: NSWindow) {
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        guard let frame = window.contentView?.superview else { return }
        clearLayer(frame)
        guard let layer = frame.layer else { return }
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        layer.masksToBounds = false
        layer.borderWidth = 0
        clearShadow(on: layer)
        guard let content = window.contentView else { return }
        clipToGlass(content)
        clearBackings(in: content, matching: content.bounds.size)
        clearBackings(in: frame, matching: content.bounds.size, skipping: content)
        clearShadowChain(from: content)
    }

    private static func clearShadowChain(from view: NSView) {
        var seenViews = Set<ObjectIdentifier>()
        var current: NSView? = view
        while let next = current, seenViews.insert(ObjectIdentifier(next)).inserted {
            if let layer = next.layer {
                var seenLayers = Set<ObjectIdentifier>()
                var ancestor: CALayer? = layer
                while let parent = ancestor, seenLayers.insert(ObjectIdentifier(parent)).inserted {
                    clearShadow(on: parent)
                    ancestor = parent.superlayer
                }
            }
            current = next.superview
        }
    }

    private static func clearShadow(on layer: CALayer) {
        layer.shadowOpacity = 0
        layer.shadowPath = nil
    }

    static func clipToGlass(_ view: NSView) {
        clearLayer(view)
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        if let effect = view as? NSVisualEffectView {
            effect.state = .followsWindowActiveState
            effect.isEmphasized = false
            effect.blendingMode = .behindWindow
        }
    }

    private static func clearBackings(in root: NSView, matching size: NSSize, skipping skip: NSView? = nil) {
        for subview in root.subviews where subview !== skip {
            if covers(subview, size: size) || isHostingView(subview) || subview is NSVisualEffectView {
                clipToGlass(subview)
            } else {
                clearLayer(subview)
            }
            clearBackings(in: subview, matching: size)
        }
    }

    private static func covers(_ view: NSView, size: NSSize) -> Bool {
        guard size.width > 1, size.height > 1 else { return false }
        let bounds = view.bounds.size
        guard bounds.width > 1, bounds.height > 1 else { return false }
        return bounds.width + 1 >= size.width && bounds.height + 1 >= size.height
    }

    private static func isHostingView(_ view: NSView) -> Bool {
        String(describing: type(of: view)).contains("HostingView")
    }

    private static func clearLayer(_ view: NSView) {
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.layer?.isOpaque = false
    }
}

struct PanelWindowSizer: NSViewRepresentable {
    var size: CGSize

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let window = view.window, size.width > 1, size.height > 1 else { return }
        let next = NSSize(width: ceil(size.width), height: ceil(size.height))
        let current = window.contentView?.bounds.size ?? window.frame.size
        guard abs(current.width - next.width) > 1 || abs(current.height - next.height) > 1 else { return }
        window.setContentSize(next)
    }
}

struct PanelOpenNotifier: NSViewRepresentable {
    var onOpen: () -> Void

    func makeNSView(context: Context) -> Notifier { Notifier(onOpen: onOpen) }

    func updateNSView(_ view: Notifier, context: Context) {
        view.onOpen = onOpen
    }

    final class Notifier: NSView {
        var onOpen: @MainActor () -> Void

        init(onOpen: @escaping @MainActor () -> Void) {
            self.onOpen = onOpen
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) {
            return nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(windowBecameKey),
                name: NSWindow.didBecomeKeyNotification,
                object: window
            )
        }

        @objc private func windowBecameKey() {
            MainActor.assumeIsolated {
                onOpen()
            }
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }
}
