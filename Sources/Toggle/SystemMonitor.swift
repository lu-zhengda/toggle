import AppKit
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
        var onAudioInputCoverage: @MainActor @Sendable (Bool) -> Void
        var onLowPower: @MainActor @Sendable () -> Void
        var onDisplays: @MainActor @Sendable () -> Void
        var onWiFi: @MainActor @Sendable () -> Void
        var onBluetooth: @MainActor @Sendable () -> Void
        var onFocus: @MainActor @Sendable () -> Void
    }

    private let handlers: Handlers
    private var started = false

    private var defaultTokens: [NSObjectProtocol] = []
    private var distributedTokens: [NSObjectProtocol] = []
    private var bluetoothConnectNotification: IOBluetoothUserNotification?
    private var disconnectNotifications: [IOBluetoothUserNotification] = []
    private var wifiDelegate: WiFiEventBridge?
    private var focusSource: DispatchSourceFileSystemObject?
    private var focusDescriptor: Int32 = -1

    private let audio: AudioMonitor

    init(handlers: Handlers) {
        self.handlers = handlers
        audio = AudioMonitor(handlers: AudioMonitor.Handlers(
            onOutput: handlers.onAudioOutput,
            onInput: handlers.onAudioInput,
            onInputCoverage: handlers.onAudioInputCoverage
        ))
        super.init()
    }

    func start() {
        guard !started else { return }
        started = true
        installNotificationObservers()
        audio.start()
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
        audio.stop()
    }

    func recheckAudio() { audio.recheck() }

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
