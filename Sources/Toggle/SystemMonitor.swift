import AppKit
import CoreAudio
import CoreWLAN
import Foundation
import IOBluetooth

/// Observes live macOS system changes (appearance, audio devices/mute, power,
/// displays, Wi-Fi, Bluetooth, Focus) so Toggle stays synchronized even when
/// settings change in System Settings, Control Center, or via hardware keys.
@MainActor
final class SystemMonitor: NSObject {
    struct Handlers: Sendable {
        var onDarkMode: @MainActor @Sendable () -> Void
        var onAudioOutput: @MainActor @Sendable () -> Void
        var onAudioInput: @MainActor @Sendable () -> Void
        var onLowPower: @MainActor @Sendable () -> Void
        var onDisplays: @MainActor @Sendable () -> Void
        var onWiFi: @MainActor @Sendable () -> Void
        var onBluetooth: @MainActor @Sendable () -> Void
        var onFocus: @MainActor @Sendable () -> Void
    }

    private let handlers: Handlers
    private var started = false
    private let audioQueue = DispatchQueue(label: "toggle.audio-monitor")

    private var defaultTokens: [NSObjectProtocol] = []
    private var distributedTokens: [NSObjectProtocol] = []
    private var bluetoothConnectNotification: IOBluetoothUserNotification?
    private var disconnectNotifications: [IOBluetoothUserNotification] = []
    private var wifiDelegate: WiFiEventBridge?
    private var focusSource: DispatchSourceFileSystemObject?
    private var focusDescriptor: Int32 = -1

    private var systemAudioListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var watchedOutputDevice: AudioDeviceID = 0
    private var outputDeviceListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var watchedInputDevice: AudioDeviceID = 0
    private var inputDeviceListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    init(handlers: Handlers) {
        self.handlers = handlers
        super.init()
    }

    func start() {
        guard !started else { return }
        started = true
        installNotificationObservers()
        installAudioListeners()
        installWiFiObserver()
        installBluetoothObserver()
        installFocusObserver()
    }

    func stop() {
        guard started else { return }
        started = false
        for token in defaultTokens { NotificationCenter.default.removeObserver(token) }
        defaultTokens.removeAll()
        for token in distributedTokens { DistributedNotificationCenter.default().removeObserver(token) }
        distributedTokens.removeAll()
        bluetoothConnectNotification?.unregister()
        bluetoothConnectNotification = nil
        disconnectNotifications.forEach { $0.unregister() }
        disconnectNotifications.removeAll()
        if wifiDelegate != nil {
            CWWiFiClient.shared().delegate = nil
            try? CWWiFiClient.shared().stopMonitoringEvent(with: .ssidDidChange)
            try? CWWiFiClient.shared().stopMonitoringEvent(with: .powerDidChange)
            wifiDelegate = nil
        }
        focusSource?.cancel()
        focusSource = nil
        focusDescriptor = -1
        removeAudioListeners()
    }

    private func installNotificationObservers() {
        let onDarkMode = handlers.onDarkMode
        distributedTokens.append(
            DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated { onDarkMode() }
            }
        )

        let onBluetooth = handlers.onBluetooth
        for name in ["com.apple.bluetooth.status", "IOBluetoothPreferenceChanged"] {
            distributedTokens.append(
                DistributedNotificationCenter.default().addObserver(
                    forName: NSNotification.Name(name),
                    object: nil,
                    queue: .main
                ) { _ in
                    MainActor.assumeIsolated { onBluetooth() }
                }
            )
        }

        let onLowPower = handlers.onLowPower
        defaultTokens.append(
            NotificationCenter.default.addObserver(
                forName: .NSProcessInfoPowerStateDidChange,
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated { onLowPower() }
            }
        )

        let onDisplays = handlers.onDisplays
        defaultTokens.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { _ in
                MainActor.assumeIsolated { onDisplays() }
            }
        )
    }

    private func installWiFiObserver() {
        let bridge = WiFiEventBridge(onChange: handlers.onWiFi)
        let client = CWWiFiClient.shared()
        client.delegate = bridge
        do {
            try client.startMonitoringEvent(with: .powerDidChange)
            do {
                try client.startMonitoringEvent(with: .ssidDidChange)
            } catch {
                try? client.stopMonitoringEvent(with: .powerDidChange)
                throw error
            }
            wifiDelegate = bridge
        } catch {
            client.delegate = nil
        }
    }

    private func installBluetoothObserver() {
        bluetoothConnectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(bluetoothDeviceConnected(_:device:))
        )
    }

    @objc private func bluetoothDeviceConnected(
        _ notification: IOBluetoothUserNotification?,
        device: IOBluetoothDevice?
    ) {
        guard started else { return }
        if let token = device?.register(
            forDisconnectNotification: self,
            selector: #selector(bluetoothDeviceDisconnected(_:device:))
        ) {
            disconnectNotifications.append(token)
        }
        handlers.onBluetooth()
    }

    @objc private func bluetoothDeviceDisconnected(
        _ notification: IOBluetoothUserNotification?,
        device: IOBluetoothDevice?
    ) {
        guard started else { return }
        disconnectNotifications.removeAll { $0 === notification }
        notification?.unregister()
        handlers.onBluetooth()
    }

    private func installFocusObserver() {
        let path = FocusMode.databaseDirectory.path
        let fd = Darwin.open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        focusDescriptor = fd
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend],
            queue: .main
        )
        let onFocus = handlers.onFocus
        source.setEventHandler {
            MainActor.assumeIsolated { onFocus() }
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        focusSource = source
        source.resume()
    }

    // MARK: - CoreAudio listeners

    private func installAudioListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDefaultInputDevice,
        ]
        for selector in selectors {
            var addr = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.started else { return }
                    self.rebindDeviceListeners()
                    self.handlers.onAudioOutput()
                    self.handlers.onAudioInput()
                }
            }
            if AudioObjectAddPropertyListenerBlock(systemObject, &addr, audioQueue, block) == noErr {
                systemAudioListeners.append((addr, block))
            }
        }
        rebindDeviceListeners()
    }

    private func rebindDeviceListeners(force: Bool = false) {
        let currentOutput = AudioOutput.currentDeviceID()
        if force || currentOutput != watchedOutputDevice {
            removeDeviceListeners(deviceID: watchedOutputDevice, list: &outputDeviceListeners)
            watchedOutputDevice = currentOutput
            if force || currentOutput != 0 {
                attachMuteListeners(
                    deviceID: currentOutput,
                    scope: kAudioObjectPropertyScopeOutput,
                    list: &outputDeviceListeners,
                    callback: handlers.onAudioOutput
                )
            }
        }

        let currentInput = AudioOutput.currentInputDeviceID()
        if force || currentInput != watchedInputDevice {
            removeDeviceListeners(deviceID: watchedInputDevice, list: &inputDeviceListeners)
            watchedInputDevice = currentInput
            if force || currentInput != 0 {
                attachMuteListeners(
                    deviceID: currentInput,
                    scope: kAudioObjectPropertyScopeInput,
                    list: &inputDeviceListeners,
                    callback: handlers.onAudioInput
                )
            }
        }
    }

    private func attachMuteListeners(
        deviceID: AudioDeviceID,
        scope: AudioObjectPropertyScope,
        list: inout [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)],
        callback: @escaping @MainActor @Sendable () -> Void
    ) {
        let configuration = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        let addresses = [configuration] + AudioOutput.muteAddresses(deviceID, scope: scope)
        for var addr in addresses where AudioObjectHasProperty(deviceID, &addr) {
            let topologyChanged = addr.mSelector == kAudioDevicePropertyStreamConfiguration
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.started else { return }
                    if topologyChanged { self.rebindDeviceListeners(force: true) }
                    callback()
                }
            }
            if AudioObjectAddPropertyListenerBlock(deviceID, &addr, audioQueue, block) == noErr {
                list.append((addr, block))
            }
        }
    }

    private func removeDeviceListeners(
        deviceID: AudioDeviceID,
        list: inout [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)]
    ) {
        guard deviceID != 0 else {
            list.removeAll()
            return
        }
        for (addr, block) in list {
            var copy = addr
            _ = AudioObjectRemovePropertyListenerBlock(deviceID, &copy, audioQueue, block)
        }
        list.removeAll()
    }

    private func removeAudioListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        for (addr, block) in systemAudioListeners {
            var copy = addr
            _ = AudioObjectRemovePropertyListenerBlock(systemObject, &copy, audioQueue, block)
        }
        systemAudioListeners.removeAll()
        removeDeviceListeners(deviceID: watchedOutputDevice, list: &outputDeviceListeners)
        watchedOutputDevice = 0
        removeDeviceListeners(deviceID: watchedInputDevice, list: &inputDeviceListeners)
        watchedInputDevice = 0
    }
}

private final class WiFiEventBridge: NSObject, CWEventDelegate, Sendable {
    private let onChange: @MainActor @Sendable () -> Void

    init(onChange: @escaping @MainActor @Sendable () -> Void) {
        self.onChange = onChange
    }

    func powerStateDidChangeForWiFiInterface(withName interfaceName: String) {
        Task { @MainActor in onChange() }
    }

    func ssidDidChangeForWiFiInterface(withName interfaceName: String) {
        Task { @MainActor in onChange() }
    }
}
