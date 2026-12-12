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
        clearBackings(in: content, matching: content.bounds.size, clearsPartial: false)
        clearBackings(in: frame, matching: content.bounds.size, skipping: content, clearsPartial: true)
        clearShadowChain(from: content)
        clearShadows(in: frame)
    }

    private static func clearShadows(in view: NSView) {
        view.shadow = nil
        if let layer = view.layer {
            clearLayerTree(layer)
        }
        view.subviews.forEach { clearShadows(in: $0) }
    }

    private static func clearLayerTree(_ layer: CALayer) {
        clearShadow(on: layer)
        layer.sublayers?.forEach(clearLayerTree)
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

    private static func clearBackings(
        in root: NSView,
        matching size: NSSize,
        skipping skip: NSView? = nil,
        clearsPartial: Bool
    ) {
        for subview in root.subviews where subview !== skip {
            if covers(subview, size: size) {
                clipToGlass(subview)
            } else if clearsPartial {
                clearLayer(subview)
            }
            clearBackings(in: subview, matching: size, clearsPartial: clearsPartial)
        }
    }

    private static func covers(_ view: NSView, size: NSSize) -> Bool {
        guard size.width > 1, size.height > 1 else { return false }
        let bounds = view.bounds.size
        guard bounds.width > 1, bounds.height > 1 else { return false }
        return bounds.width + 1 >= size.width && bounds.height + 1 >= size.height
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
    var onClose: () -> Void
    var onResignKey: () -> Void
    var onHidden: () -> Void
    var onOccluded: () -> Void

    func makeNSView(context: Context) -> Notifier {
        Notifier(
            onOpen: onOpen,
            onClose: onClose,
            onResignKey: onResignKey,
            onHidden: onHidden,
            onOccluded: onOccluded
        )
    }

    func updateNSView(_ view: Notifier, context: Context) {
        view.onOpen = onOpen
        view.onClose = onClose
        view.onResignKey = onResignKey
        view.onHidden = onHidden
        view.onOccluded = onOccluded
    }

    final class Notifier: NSView {
        static weak var visibleWindow: NSWindow?
        var onOpen: @MainActor () -> Void
        var onClose: @MainActor () -> Void
        var onResignKey: @MainActor () -> Void
        var onHidden: @MainActor () -> Void
        var onOccluded: @MainActor () -> Void

        init(
            onOpen: @escaping @MainActor () -> Void,
            onClose: @escaping @MainActor () -> Void,
            onResignKey: @escaping @MainActor () -> Void,
            onHidden: @escaping @MainActor () -> Void,
            onOccluded: @escaping @MainActor () -> Void
        ) {
            self.onOpen = onOpen
            self.onClose = onClose
            self.onResignKey = onResignKey
            self.onHidden = onHidden
            self.onOccluded = onOccluded
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) {
            return nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            observe(NSWindow.didBecomeKeyNotification, #selector(windowBecameKey), window)
            observe(NSWindow.didResignKeyNotification, #selector(windowResignedKey), window)
            observe(NSWindow.willCloseNotification, #selector(windowWillClose), window)
            observe(NSWindow.didChangeOcclusionStateNotification, #selector(windowOcclusionChanged), window)
        }

        private func observe(_ name: Notification.Name, _ selector: Selector, _ window: NSWindow) {
            NotificationCenter.default.addObserver(self, selector: selector, name: name, object: window)
        }

        @objc private func windowBecameKey() {
            Self.visibleWindow = window
            onOpen()
        }

        @objc private func windowResignedKey() {
            MainActor.assumeIsolated { onResignKey() }
        }

        @objc private func windowWillClose() {
            MainActor.assumeIsolated { onClose() }
        }

        @objc private func windowOcclusionChanged() {
            MainActor.assumeIsolated {
                guard let window else { return }
                if !window.isVisible { onHidden() }
                if !window.occlusionState.contains(.visible) { onOccluded() }
            }
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }
}
