import SwiftUI

@main
struct ToggleApp: App {
    @NSApplicationDelegateAdaptor(ToggleDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            ContentView(
                controller: delegate.controller,
                panel: delegate.panel,
                scenes: delegate.scenes,
                openSettings: delegate.openSettings
            )
        } label: {
            MenuBarLabel(controller: delegate.controller, scenes: delegate.scenes)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class ToggleDelegate: NSObject, NSApplicationDelegate {
    let controller = SystemController()
    let panel = TogglePanelModel()
    lazy var scenes = SceneController(system: controller, onSystemChange: { [weak controller] in
        controller?.refresh()
    })
    private var keyboardPanel: KeyboardPanel?
    private lazy var links = LinkRunner(controller: controller, scenes: scenes)
    private lazy var recovery = Task { [controller] in await controller.recoverSessions() }
    private lazy var sceneRecovery = Task { [scenes] in await scenes.recoverScene() }
    private lazy var restored = Task { [recovery, sceneRecovery] in
        await recovery.value
        await sceneRecovery.value
    }

    /// A link can launch the app, so it may arrive before launch finishes. It waits
    /// for interrupted timers and scenes to be restored before it changes anything.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { links.open(url, after: restored) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = restored
        controller.energy.recover()
        scenes.startClockObservers()
        controller.startMonitoring()
        ShortcutRegistration.shared.start { [weak self] in self?.toggleKeyboardPanel() }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(systemDidWake), name: NSWorkspace.didWakeNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(clockChanged), name: .NSSystemClockDidChange, object: nil
        )
    }

    @objc private func systemDidWake() {
        controller.reconcileKeepAwakeDeadline(now: Date())
        if !controller.temporary.isEmpty {
            Task { [controller] in await controller.checkSessionDeadlines(now: Date()) }
        }
        controller.refresh()
    }

    @objc private func clockChanged() {
        controller.reconcileKeepAwakeDeadline(now: Date())
        guard !controller.temporary.isEmpty else { return }
        Task { [controller] in await controller.checkSessionDeadlines(now: Date()) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard controller.hasPendingSessions || scenes.hasPendingScene else { return .terminateNow }
        Task {
            await restored.value
            await controller.finishSessions(terminating: true)
            await scenes.finishForTermination()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        scenes.stopClockObservers()
        controller.stopMonitoring()
        controller.energy.resumeAll()
        ShortcutRegistration.shared.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    func openSettings() {
        keyboardPanel?.orderOut(nil)
        SettingsWindowPresenter.shared.show(controller: controller, panel: panel)
    }

    func toggleKeyboardPanel() {
        if let visible = PanelOpenNotifier.Notifier.visibleWindow, visible.isVisible {
            visible.orderOut(nil)
            return
        }
        if let keyboardPanel, keyboardPanel.isVisible {
            keyboardPanel.orderOut(nil)
            return
        }
        let window = keyboardPanel ?? KeyboardPanel(
            controller: controller, panel: panel, scenes: scenes,
            openSettings: { [weak self] in self?.openSettings() }
        )
        keyboardPanel = window
        window.present()
    }
}

private struct MenuBarLabel: View {
    @ObservedObject var controller: SystemController
    @ObservedObject var scenes: SceneController = .preview

    var body: some View {
        image.accessibilityLabel(label)
    }

    private var image: Image {
        if controller.feedback?.isError == true || scenes.feedback?.isError == true {
            return Image(systemName: "exclamationmark.triangle.fill")
        }
        if let active = scenes.active {
            return Image(systemName: active.needsRetry ? "exclamationmark.triangle.fill" : active.symbol)
        }
        if controller.temporary[.presentation]?.needsRetry == false { return Image(systemName: "rectangle.on.rectangle") }
        if controller.keepAwake { return Image(systemName: "cup.and.saucer.fill") }
        if controller.micMuteIndicated { return Image(systemName: "mic.slash.fill") }
        return Image(nsImage: ToggleMark.menuBarImage)
    }

    private var label: String {
        var parts = ["Toggle"]
        if controller.feedback?.isError == true || scenes.feedback?.isError == true { parts.append("Action failed") }
        if let active = scenes.active {
            parts.append(active.needsRetry ? "\(active.sceneName) restore failed" : "\(active.sceneName) active")
        }
        if controller.temporary[.presentation]?.needsRetry == false { parts.append("Presenting") }
        if controller.keepAwake { parts.append("Keep Awake is on") }
        if controller.micMuteIndicated { parts.append("Microphone is muted") }
        return parts.joined(separator: ", ")
    }
}
