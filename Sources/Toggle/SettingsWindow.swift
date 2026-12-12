import AppKit
import SwiftUI

enum AppActivation: Equatable {
    case regular
    case accessory

    var policy: NSApplication.ActivationPolicy {
        switch self {
        case .regular: .regular
        case .accessory: .accessory
        }
    }
}

struct SettingsFronting: Equatable {
    var created: Bool
    var activationPolicy: AppActivation
    var activatesIgnoringOtherApps: Bool
    var makeKeyAndOrderFront: Bool
    var orderFrontRegardless: Bool
    var runsPermissionProbesSynchronously: Bool

    static func present(hasWindow: Bool) -> SettingsFronting {
        SettingsFronting(
            created: !hasWindow,
            activationPolicy: .regular,
            activatesIgnoringOtherApps: true,
            makeKeyAndOrderFront: true,
            orderFrontRegardless: true,
            runsPermissionProbesSynchronously: false
        )
    }

    static let activationAfterClose = AppActivation.accessory
}

struct SettingsSession {
    private(set) var windowToken: Int?
    private(set) var policy: AppActivation = .accessory

    mutating func open() -> SettingsFronting {
        let fronting = SettingsFronting.present(hasWindow: windowToken != nil)
        if windowToken == nil { windowToken = 1 }
        policy = fronting.activationPolicy
        return fronting
    }

    mutating func close() {
        policy = SettingsFronting.activationAfterClose
    }
}

@MainActor
final class SettingsWindowPresenter: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowPresenter()

    private(set) var window: NSWindow?
    private var session = SettingsSession()
    private var controller: SystemController?
    private var panel: TogglePanelModel?

    func show(controller: SystemController, panel: TogglePanelModel) {
        let fronting = session.open()
        self.controller = controller
        self.panel = panel
        let window = self.window ?? makeWindow(controller: controller, panel: panel)
        self.window = window
        apply(fronting, to: window)
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            session.close()
            NSApp.setActivationPolicy(session.policy.policy)
        }
    }

    private func makeWindow(controller: SystemController, panel: TogglePanelModel) -> NSWindow {
        let host = NSHostingView(rootView: SettingsView(controller: controller, panel: panel))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Toggle"
        window.contentMinSize = NSSize(width: 930, height: 560)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace]
        window.contentView = host
        window.delegate = self
        window.center()
        return window
    }

    private func apply(_ fronting: SettingsFronting, to window: NSWindow) {
        NSApp.setActivationPolicy(fronting.activationPolicy.policy)
        if fronting.activatesIgnoringOtherApps {
            NSApp.activate(ignoringOtherApps: true)
        }
        if fronting.makeKeyAndOrderFront {
            window.makeKeyAndOrderFront(nil)
        }
        if fronting.orderFrontRegardless {
            window.orderFrontRegardless()
        }
    }
}
