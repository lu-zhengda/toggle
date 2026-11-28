import SwiftUI
import AppKit

/// One transparent window surface: radius and shadow live on the same layer.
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
            guard let window, let frame = window.contentView?.superview else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            clearBacking(window.contentView)
            clearBacking(frame)
            frame.wantsLayer = true
            guard let layer = frame.layer else { return }
            layer.backgroundColor = NSColor.clear.cgColor
            layer.isOpaque = false
            layer.cornerRadius = 26
            layer.cornerCurve = .continuous
            layer.masksToBounds = false
            layer.borderWidth = 0
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = 0.28
            layer.shadowRadius = 16
            layer.shadowOffset = .zero
            if frame.bounds.width > 1, frame.bounds.height > 1 {
                layer.shadowPath = CGPath(
                    roundedRect: frame.bounds,
                    cornerWidth: 26,
                    cornerHeight: 26,
                    transform: nil
                )
            }
        }

        private func clearBacking(_ view: NSView?) {
            guard let view else { return }
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor.clear.cgColor
            view.layer?.isOpaque = false
            guard let effect = view as? NSVisualEffectView else { return }
            effect.state = .inactive
            effect.material = .popover
            effect.isEmphasized = false
            effect.blendingMode = .behindWindow
        }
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
