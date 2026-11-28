import SwiftUI
import AppKit

@MainActor
enum Seed {
    static func make(view: PanelViewMode, hidden: [ToggleID] = []) -> (SystemController, TogglePanelModel) {
        let c = SystemController()
        c.hasLoadedState = true
        c.wifiAvailable = true; c.wifi = true; c.wifiNetworkName = "Home 5G"
        c.bluetooth = true
        c.airDropMode = "Contacts Only"
        c.airPodsAvailable = true; c.airPodsConnected = true
        c.airPodsDevices = [AirPodsDevice(id: "a", name: "AirPods Pro", isConnected: true)]
        c.airPodsSelectedID = "a"
        c.trueToneAvailable = true; c.trueTone = true
        c.nightShift = true
        c.lowPowerModeAvailable = true
        c.audioDevices = [AudioDevice(id: 1, name: "Studio Display Speakers")]
        c.audioOutputID = 1
        c.keepAwake = true
        c.keepAwakeUntil = Date().addingTimeInterval(52 * 60 - 30)
        c.keepAwakeChosenMinutes = 60
        c.stageManager = false
        c.showFileExtensions = true
        c.launchAtLogin = true
        c.accessibilityGranted = true
        c.automationAccess = .allowed
        let suite = UserDefaults(suiteName: "mock.\(UUID().uuidString)")!
        let p = TogglePanelModel(defaults: suite)
        p.viewMode = view
        for h in hidden { p.setVisible(h, false) }
        return (c, p)
    }
}
