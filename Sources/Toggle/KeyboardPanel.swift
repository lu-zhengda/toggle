import AppKit
import SwiftUI

/// A shortcut can summon the same controls on the current display without
/// activating Toggle or moving focus away from the user's app permanently.
@MainActor
final class KeyboardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(
        controller: SystemController,
        panel: TogglePanelModel,
        scenes: SceneController? = nil,
        openSettings: @escaping () -> Void
    ) {
        let sceneController = scenes ?? .preview
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: ContentView.width, height: 580),
            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false
        )
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let view = ContentView(
            controller: controller, panel: panel, scenes: sceneController, openSettings: openSettings,
            dismissPanel: { [weak self] in self?.orderOut(nil) }
        )
        let host = NSHostingView(rootView: view.fixedSize())
        host.sizingOptions = []
        contentView = host
        PanelSurface.prepare(self)
    }

    func present() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            setFrameTopLeftPoint(NSPoint(x: (area.midX - frame.width / 2).rounded(), y: area.maxY - 12))
        }
        makeKeyAndOrderFront(nil)
        if !isKeyWindow { makeKey() }
    }

    override func setContentSize(_ size: NSSize) {
        let top = NSPoint(x: frame.minX, y: frame.maxY)
        super.setContentSize(size)
        setFrameTopLeftPoint(top)
    }

    override func resignKey() {
        super.resignKey()
        if isVisible { orderOut(nil) }
    }

    override func cancelOperation(_ sender: Any?) {
        orderOut(sender)
    }
}
