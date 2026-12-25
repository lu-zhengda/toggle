import CoreAudio
import Foundation

extension SystemController {
    var toggleAvailability: ToggleAvailability {
        ToggleAvailability(
            wifiAvailable: wifiAvailable,
            bluetoothAvailable: bluetoothAvailable,
            airPodsAvailable: airPodsAvailable,
            nightShiftAvailable: nightShiftAvailable,
            trueToneAvailable: trueToneAvailable,
            lowPowerModeAvailable: lowPowerModeAvailable,
            micMuteAvailable: micMuteAvailable
        )
    }
}

enum ToggleActions {
    @MainActor
    static func isOn(_ id: ToggleID, controller: SystemController) -> Bool? {
        switch id {
        case .wifi: controller.wifi
        case .bluetooth: controller.bluetooth
        case .airDrop: AirDropMenu.isOn(controller.airDropMode)
        case .airPods: controller.airPodsConnected
        case .darkMode: controller.darkMode
        case .nightShift: controller.nightShift
        case .trueTone: controller.trueTone
        case .mute: controller.audioMuteSupported ? controller.muted : nil
        case .micMute: controller.micMuteSupported ? controller.micMuted : nil
        case .keepAwake: controller.keepAwake
        case .lowPowerMode: controller.lowPowerMode
        case .doNotDisturb: controller.doNotDisturbActive
        case .stageManager: controller.stageManager
        case .hideDesktopIcons: !controller.hideDesktopIcons
        case .hiddenFiles: controller.showHiddenFiles
        case .fileExtensions: controller.showFileExtensions
        case .dockAutohide: controller.dockAutohide
        case .presentation: controller.presentationPower != nil
        case .screenSaver, .lockScreen, .sleepDisplay, .sleepNow, .clearClipboard, .ejectAllDisks, .emptyTrash:
            nil
        }
    }

    /// Every channel's mute state, or nil for a control that is not a mute.
    @MainActor
    static func muteState(_ id: ToggleID, controller: SystemController) -> AudioMuteState? {
        switch id {
        case .mute: controller.muteState
        case .micMute: controller.micMuteState
        default: nil
        }
    }

    @MainActor
    static func setMuted(
        _ target: Bool, for id: ToggleID, controller: SystemController, onMoved: (@MainActor () -> Void)? = nil
    ) {
        guard controller.canPerform(id) else { return }
        switch id {
        case .mute: controller.setMuted(target, onMoved: onMoved)
        case .micMute: controller.setMicMuted(target, onMoved: onMoved)
        default: break
        }
    }

    @MainActor
    static func subtitle(_ id: ToggleID, controller: SystemController) -> String? {
        guard controller.toggleAvailability.isEnabled(id) else { return "Unavailable" }
        if let session = controller.temporary[id] {
            if session.needsRetry { return "Restore failed" }
            let remaining = KeepAwakeMenu.remainingMinutes(until: session.end, now: controller.sessionClock)
            return KeepAwakeMenu.valueText(isOn: true, remainingMinutes: remaining, indefinite: false)
        }
        switch id {
        case .wifi:
            guard controller.wifi else { return nil }
            guard let name = controller.wifiNetworkName, !name.isEmpty else { return nil }
            return name
        case .airDrop:
            return controller.airDropMode
        case .airPods:
            return controller.selectedAirPods?.name ?? "\(controller.airPodsDevices.count) pairs"
        case .mute:
            guard controller.audioMuteSupported else { return "Unavailable" }
            return controller.audioDevices.first { $0.id == controller.audioOutputID }?.name
        case .micMute:
            guard controller.micMuteSupported else { return "Unavailable" }
            return controller.audioInputDevices.first { $0.id == controller.audioInputID }?.name
        case .doNotDisturb:
            return controller.activeFocusName
        case .keepAwake:
            let now = controller.keepAwakeClock
            let remaining = controller.keepAwakeUntil.map {
                KeepAwakeMenu.remainingMinutes(until: $0, now: now)
            }
            return KeepAwakeMenu.valueText(
                isOn: controller.keepAwake,
                remainingMinutes: remaining,
                indefinite: controller.keepAwake && controller.keepAwakeUntil == nil
            )
        case .hideDesktopIcons, .hiddenFiles, .fileExtensions:
            return isOn(id, controller: controller) == true ? "Shown" : "Hidden"
        case .bluetooth, .darkMode, .nightShift, .trueTone, .lowPowerMode, .presentation,
             .stageManager, .dockAutohide,
             .screenSaver, .lockScreen, .sleepDisplay, .sleepNow, .clearClipboard, .ejectAllDisks, .emptyTrash:
            return nil
        }
    }

    @MainActor
    static func gridValue(_ id: ToggleID, controller: SystemController) -> String? {
        if !controller.toggleAvailability.isEnabled(id) { return "Unavailable" }
        if controller.isBusy(id) { return "Applying…" }
        if let active = controller.temporary[id] {
            if active.needsRetry { return "Retry" }
            return shortTime(until: active.end, now: controller.sessionClock)
        }
        if id == .keepAwake, controller.keepAwake {
            guard let end = controller.keepAwakeUntil else { return "Indefinite" }
            return shortTime(until: end, now: controller.keepAwakeClock)
        }
        return subtitle(id, controller: controller)
    }

    static func shortTime(until end: Date, now: Date) -> String {
        let minutes = KeepAwakeMenu.remainingMinutes(until: end, now: now)
        if minutes < 60 { return minutes == 0 ? "Ending…" : "\(minutes)m left" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours)h left" : "\(hours)h \(rest)m"
    }

    @MainActor
    static func needsChoice(_ id: ToggleID, controller: SystemController) -> Bool {
        (id == .airPods && controller.selectedAirPods == nil)
            || (id == .presentation && controller.temporary[.presentation] == nil)
    }

    @MainActor
    static func accessibilityValue(_ id: ToggleID, controller: SystemController) -> String {
        guard controller.toggleAvailability.isEnabled(id) else { return "Unavailable" }
        if controller.isBusy(id) { return "Applying change" }
        if id == .keepAwake {
            let now = controller.keepAwakeClock
            let remaining = controller.keepAwakeUntil.map {
                KeepAwakeMenu.remainingMinutes(until: $0, now: now)
            }
            return KeepAwakeMenu.accessibilityValue(
                isOn: controller.keepAwake,
                remainingMinutes: remaining,
                indefinite: controller.keepAwake && controller.keepAwakeUntil == nil
            )
        }
        if (id == .mute || id == .micMute), isOn(id, controller: controller) == nil { return "Unavailable" }
        if id.isMomentary || (id == .doNotDisturb && controller.doNotDisturbActive == nil) { return "Action" }
        let on = isOn(id, controller: controller) == true
        let state: String
        switch id {
        case .hideDesktopIcons, .hiddenFiles, .fileExtensions: state = on ? "Shown" : "Hidden"
        case .mute, .micMute: state = on ? "Muted" : "Not muted"
        case .airPods: state = on ? "Connected" : "Disconnected"
        default: state = on ? "On" : "Off"
        }
        guard let value = subtitle(id, controller: controller), state != value else { return state }
        return id == .airDrop ? value : "\(state), \(value)"
    }

    static func accessibilityHint(_ id: ToggleID, offersMenu: Bool = false) -> String {
        if offersMenu, id.hasDropdown { return "Shows choices" }
        if id.isMomentary { return "Performs \(id.title)" }
        if id == .presentation { return "Choose how long to hide desktop icons and prevent sleep, or end the presentation" }
        if id == .doNotDisturb { return "Toggles Do Not Disturb" }
        return "Toggles \(id.title)"
    }

    @MainActor
    static func trigger(_ id: ToggleID, controller: SystemController) {
        guard controller.canPerform(id) else { return }
        switch id {
        case .wifi: controller.toggleWifi()
        case .bluetooth: controller.toggleBluetooth()
        case .airDrop:
            controller.setAirDrop(AirDropMenu.toggledMode(current: controller.airDropMode))
        case .airPods: controller.toggleAirPods()
        case .darkMode: controller.toggleDarkMode()
        case .nightShift: controller.toggleNightShift()
        case .trueTone: controller.toggleTrueTone()
        case .mute: controller.toggleMute()
        case .micMute: controller.toggleMicMute()
        case .keepAwake: controller.toggleKeepAwake()
        case .lowPowerMode: controller.toggleLowPowerMode()
        case .doNotDisturb: controller.toggleDoNotDisturb()
        case .stageManager: controller.toggleStageManager()
        case .hideDesktopIcons: controller.toggleHideDesktopIcons()
        case .hiddenFiles: controller.toggleHiddenFiles()
        case .fileExtensions: controller.toggleFileExtensions()
        case .dockAutohide: controller.toggleDockAutohide()
        case .presentation: _ = controller.endIfTemporary(.presentation)
        case .screenSaver: controller.startScreenSaver()
        case .lockScreen: controller.lockScreen()
        case .sleepDisplay: controller.sleepDisplay()
        case .sleepNow: controller.sleepNow()
        case .clearClipboard: controller.clearClipboard()
        case .ejectAllDisks: controller.ejectAllDisks()
        case .emptyTrash: controller.emptyTrash()
        }
    }

    @MainActor
    static func options(
        for id: ToggleID,
        controller: SystemController,
        menuMinutes: [Int]
    ) -> [DropdownOption] {
        switch id {
        case .airDrop:
            AirDropMenu.options(selected: controller.airDropMode)
        case .airPods:
            DeviceMenu.options(
                devices: controller.airPodsDevices.map { DeviceChoice(id: $0.id, title: $0.name) },
                selectedID: controller.airPodsSelectedID,
                trailingAction: DeviceChoice(id: DeviceMenu.bluetoothSettingsID, title: "Bluetooth Settings…")
            )
        case .keepAwake:
            KeepAwakeMenu.options(
                minutes: menuMinutes,
                isOn: controller.keepAwake,
                chosenMinutes: controller.keepAwakeChosenMinutes
            )
        case .mute:
            DeviceMenu.options(
                devices: controller.audioDevices.map { DeviceChoice(id: String($0.id), title: $0.name) },
                selectedID: String(controller.audioOutputID),
                trailingAction: DeviceChoice(id: DeviceMenu.soundSettingsID, title: "Sound Settings…")
            )
        case .micMute:
            DeviceMenu.options(
                devices: controller.audioInputDevices.map { DeviceChoice(id: String($0.id), title: $0.name) },
                selectedID: String(controller.audioInputID),
                trailingAction: DeviceChoice(id: DeviceMenu.soundSettingsID, title: "Sound Settings…")
            )
        case .darkMode:
            SessionMenu.options(setting: .darkMode, active: controller.temporary[id], current: controller.darkMode)
        case .hideDesktopIcons:
            SessionMenu.options(setting: .hideDesktopIcons, active: controller.temporary[id], current: controller.hideDesktopIcons)
        case .hiddenFiles:
            SessionMenu.options(setting: .hiddenFiles, active: controller.temporary[id], current: controller.showHiddenFiles)
        case .presentation:
            SessionMenu.options(setting: .presentation, active: controller.temporary[id], current: false)
        default:
            []
        }
    }

    @MainActor
    static func apply(_ option: DropdownOption, for id: ToggleID, controller: SystemController) {
        guard controller.canPerform(id) else { return }
        switch id {
        case .airDrop:
            controller.setAirDrop(option.id)
        case .airPods:
            if option.id == DeviceMenu.bluetoothSettingsID {
                controller.openBluetoothSettings()
            } else {
                controller.selectAirPodsDevice(option.id)
            }
        case .keepAwake:
            if let minutes = Int(option.id) {
                controller.setKeepAwake(true, minutes: minutes)
            }
        case .mute:
            if option.id == DeviceMenu.soundSettingsID {
                controller.openSoundSettings()
            } else if let raw = UInt32(option.id) {
                controller.selectAudioDevice(AudioDeviceID(raw))
            }
        case .micMute:
            if option.id == DeviceMenu.soundSettingsID {
                controller.openSoundSettings()
            } else if let raw = UInt32(option.id) {
                controller.selectAudioInputDevice(AudioDeviceID(raw))
            }
        case .darkMode, .hideDesktopIcons, .hiddenFiles, .presentation:
            if let setting = TemporarySetting(rawValue: id.rawValue) {
                controller.selectSessionOption(option.id, for: setting)
            }
        default:
            break
        }
    }
}
