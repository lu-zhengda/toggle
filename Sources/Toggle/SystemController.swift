import Foundation
import SwiftUI
import AppKit
import CoreAudio
import IOKit.pwr_mgt
import ServiceManagement
import ApplicationServices

enum KeepAwakeMode: String, CaseIterable, Identifiable {
    case systemSleep
    case displaySleep
    case both

    var id: String { rawValue }

    var title: String {
        switch self {
        case .systemSleep: "Prevent system sleep"
        case .displaySleep: "Prevent display sleep"
        case .both: "Prevent both"
        }
    }

    var commandEquivalent: String {
        switch self {
        case .systemSleep: "caffeinate -i"
        case .displaySleep: "caffeinate -d"
        case .both: "caffeinate -i -d"
        }
    }

    var assertionTypes: [String] {
        switch self {
        case .systemSleep:
            [kIOPMAssertionTypePreventUserIdleSystemSleep as String]
        case .displaySleep:
            [kIOPMAssertionTypePreventUserIdleDisplaySleep as String]
        case .both:
            [
                kIOPMAssertionTypePreventUserIdleSystemSleep as String,
                kIOPMAssertionTypePreventUserIdleDisplaySleep as String,
            ]
        }
    }
}

struct ActionFeedback: Equatable, Sendable {
    let message: String
    let symbol: String
    let isError: Bool
    var control: ToggleID?
}

/// Owns the live state of every switch and performs the underlying system action.
@MainActor
final class SystemController: ObservableObject {

    // MARK: - Stateful toggles

    @Published var darkMode = false
    @Published var hideDesktopIcons = false
    @Published var showHiddenFiles = false
    @Published var keepAwake = false
    @Published var keepAwakeUntil: Date?
    @Published private(set) var keepAwakeChosenMinutes: Int?
    /// Advances while a timed Keep Awake session is running so the remaining-time label updates.
    @Published private(set) var keepAwakeClock = Date()
    @Published var muteState = AudioMuteState.allUnmuted
    @Published var micMuteState = AudioMuteState.allUnmuted
    /// False while a change to the input's mute could go unnoticed.
    @Published var micMuteObserved = false { didSet { micMuteConfirmed = false } }
    /// Whether the input was read after its listeners were last reported complete.
    @Published private var micMuteConfirmed = false
    @Published var nightShift = false
    @Published var trueTone = false
    @Published var wifi = false
    @Published var wifiNetworkName: String?
    @Published var bluetooth = false
    @Published var airPodsConnected = false
    @Published var showFileExtensions = false
    @Published var dockAutohide = false
    @Published var stageManager = false
    @Published var lowPowerMode = false
    @Published var doNotDisturbActive: Bool?
    @Published var activeFocusName: String?
    @Published var audioDevices: [AudioDevice] = []
    @Published var audioOutputID: AudioDeviceID = 0
    @Published var audioInputDevices: [AudioDevice] = []
    @Published var audioInputID: AudioDeviceID = 0
    @Published var airDropMode = "Off"

    // MARK: - Settings

    @Published var launchAtLogin = false
    @Published var keepAwakeMode: KeepAwakeMode {
        didSet {
            UserDefaults.standard.set(keepAwakeMode.rawValue, forKey: Self.keepAwakeModeKey)
            if keepAwake, oldValue != keepAwakeMode { reconfigureKeepAwake() }
        }
    }
    @Published var defaultKeepAwakeMinutes: Int {
        didSet { UserDefaults.standard.set(defaultKeepAwakeMinutes, forKey: Self.defaultKeepAwakeMinutesKey) }
    }
    @Published var isCheckingForUpdates = false
    @Published var updateStatus: String?
    @Published var latestReleaseURL: URL?
    @Published var bluetoothWarningSuppressed = false
    @Published var launchAtLoginStatus: String?

    // MARK: - Operation health

    @Published private(set) var isRefreshing = false
    @Published private(set) var hasLoadedState = false
    @Published private(set) var feedback: ActionFeedback?
    @Published private(set) var failures: [ActionFeedback] = []
    @Published private(set) var busyActions: Set<String> = []
    @Published var temporary: [ToggleID: TemporarySession] = [:]
    @Published var sessionClock = Date()
    let sessionEffects: SessionEffects
    let sessionDefaults: UserDefaults
    let energy: EnergyMonitor
    var bluetoothSummaryReader: @Sendable () -> BluetoothConnectionSummary = {
        BluetoothPower.connectedDeviceSummary()
    }
    var outputAudio = AudioAccess.output
    var inputAudio = AudioAccess.input
    var alertPresenter: @MainActor (NSAlert) -> NSApplication.ModalResponse = { alert in
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }
    var sessionWatch: Task<Void, Never>?
    weak var sceneController: SceneController?
    var startingSessions = Set<ToggleID>()
    var hasPendingSessions: Bool { !temporary.isEmpty || !startingSessions.isEmpty }
    var presentationPower: PowerAssertion?
    var endingSessions = false
    @Published private(set) var airPodsDevices: [AirPodsDevice] = []
    @Published private(set) var airPodsSelectedID: String?

    @Published private(set) var trueToneAvailable = false
    @Published private(set) var airPodsAvailable = false
    @Published private(set) var lowPowerModeAvailable = false
    @Published private(set) var wifiAvailable = false
    @Published private(set) var micMuteAvailable = false
    @Published private(set) var accessibilityGranted = false
    @Published private(set) var automationAccess = AutomationAccess.needsApproval

    var muted: Bool { muteState.muted }
    var audioMuteSupported: Bool { muteState.supported }
    var micMuted: Bool { micMuteState.muted }
    var micMuteSupported: Bool { micMuteState.supported }
    /// The menu bar shows this between reads, so it must not rest on an unwatched value.
    var micMuteIndicated: Bool { micMuted && micMuteObserved && micMuteConfirmed }

    var audioOutputName: String {
        audioDevices.first { $0.id == audioOutputID }?.name ?? "Output"
    }

    var audioInputName: String {
        audioInputDevices.first { $0.id == audioInputID }?.name ?? "Input"
    }

    var selectedAirPods: AirPodsDevice? {
        airPodsDevices.first { $0.id == airPodsSelectedID }
    }

    let nightShiftAvailable = NightShift.isAvailable
    var bluetoothAvailable = BluetoothPower.isAvailable

    private var assertionIDs: [IOPMAssertionID] = []
    private var keepAwakeTimer: DispatchWorkItem?
    private var keepAwakeWatch: Task<Void, Never>?
    private var refreshGeneration = 0
    private var unsettledProbes = 0
    private var probeEpoch = ProbeEpoch()
    private var settingsRefresh = SettingsRefresh()
    private var feedbackTask: Task<Void, Never>?
    private var airPodsPreferredID: String?
    private var monitor: SystemMonitor?

    nonisolated private static let keepAwakeModeKey = "keepAwakeMode"
    nonisolated private static let defaultKeepAwakeMinutesKey = "defaultKeepAwakeMinutes"
    nonisolated private static let suppressBluetoothWarningKey = "suppressBluetoothWarning"
    nonisolated private static let preferredAirPodsIDKey = "preferredAirPodsID"
    private enum GitHubLinks {
        static let releases: URL = {
            guard let url = URL(string: "https://github.com/lu-zhengda/toggle/releases") else {
                preconditionFailure("Invalid releases URL")
            }
            return url
        }()

        static let latestReleaseAPI: URL = {
            guard let url = URL(
                string: "https://api.github.com/repos/lu-zhengda/toggle/releases/latest"
            ) else {
                preconditionFailure("Invalid latest-release API URL")
            }
            return url
        }()
    }

    init(
        sessionEffects: SessionEffects = .live,
        sessionDefaults: UserDefaults = .standard,
        energy: EnergyMonitor? = nil
    ) {
        self.sessionEffects = sessionEffects
        self.sessionDefaults = sessionDefaults
        self.energy = energy ?? EnergyMonitor()
        airPodsPreferredID = UserDefaults.standard.string(forKey: Self.preferredAirPodsIDKey)
        let storedMode = UserDefaults.standard.string(forKey: Self.keepAwakeModeKey)
        keepAwakeMode = storedMode.flatMap(KeepAwakeMode.init(rawValue:)) ?? .both
        defaultKeepAwakeMinutes = UserDefaults.standard.integer(forKey: Self.defaultKeepAwakeMinutesKey)
        refreshSettings()
    }

    /// Re-read each toggle on its own. A probe that does not return in time is left
    /// at the last known value and applied later if it still belongs to this refresh.
    func refresh() {
        refresh(probes: liveProbes())
    }

    func refresh(
        probes: [RefreshProbe],
        timeoutNanoseconds: UInt64 = ProbeTiming.budgetNanoseconds
    ) {
        refreshGeneration += 1
        let generation = refreshGeneration
        unsettledProbes = probes.count
        isRefreshing = false
        if probes.isEmpty {
            hasLoadedState = true
            return
        }
        for probe in probes {
            let key = probe.key
            let epoch = probeEpoch.beginRead(key)
            let read = probe.read
            watch(generation: generation, key: key, epoch: epoch, timeoutNanoseconds: timeoutNanoseconds, read: read)
        }
    }

    private func watch(
        generation: Int,
        key: String,
        epoch: Int,
        timeoutNanoseconds: UInt64,
        read: @escaping @Sendable () -> RefreshFinding
    ) {
        let worker = Task.detached {
            await Self.blocking(read)
        }
        Task { @MainActor [weak self] in
            let outcome = await ProbeTiming.first(of: worker, timeoutNanoseconds: timeoutNanoseconds)
            guard let self else { return }
            switch outcome {
            case .value(let finding):
                self.publish(finding, generation: generation, key: key, epoch: epoch)
                self.settle(generation)
            case .timedOut:
                self.settle(generation)
                let finding = await worker.value
                self.publish(finding, generation: generation, key: key, epoch: epoch)
            }
        }
    }

    /// Re-read one control before a link acts on it. The panel refreshes only
    /// when it opens, so the value it last showed can be hours old.
    func fresh(
        _ id: ToggleID,
        probes: [RefreshProbe]? = nil,
        timeoutNanoseconds: UInt64 = ProbeTiming.budgetNanoseconds
    ) async -> FreshRead {
        let key = id.actionKey
        let known = probes ?? liveProbes()
        let required = known.filter { ToggleID.control(for: $0.key) == id }
        guard !required.isEmpty else {
            return id.isMomentary || [.keepAwake, .presentation].contains(id) ? .current : .unreadable
        }
        let snapshot = probeEpoch
        /// Read device availability and state together, under one timeout.
        let worker = Task.detached {
            await Self.blocking { required.map { $0.read() } }
        }
        let outcome = await ProbeTiming.first(of: worker, timeoutNanoseconds: timeoutNanoseconds)
        guard ActionGate.accepts(key, while: busyActions),
              probeEpoch.acceptsResource(key, since: snapshot) else { return .superseded }
        guard case .value(let findings) = outcome else { return .unreadable }
        for finding in findings {
            if case .unreadable = finding { return .unreadable }
        }
        /// Older panel and monitor reads must not replace the value the link acts on.
        probeEpoch.invalidate(required.map(\.key))
        for finding in findings { apply(finding) }
        reconcileTemporaryChange(key: key)
        return .current
    }

    private func publish(_ finding: RefreshFinding, generation: Int, key: String, epoch: Int) {
        guard generation == refreshGeneration else { return }
        guard probeEpoch.accepts(key: key, captured: epoch) else { return }
        if case .unreadable = finding { return }
        apply(finding)
        reconcileTemporaryChange(key: key)
    }

    private func settle(_ generation: Int) {
        guard generation == refreshGeneration else { return }
        unsettledProbes = max(0, unsettledProbes - 1)
        if unsettledProbes == 0 { hasLoadedState = true }
    }

    func startMonitoring() {
        guard monitor == nil else { return }
        let monitor = SystemMonitor(handlers: SystemMonitor.Handlers(
            onDarkMode: { [weak self] in
                self?.refreshTargeted([RefreshProbe(key: "darkMode") { SessionEffects.probe(.darkMode) }])
            },
            onAudioOutput: { [weak self] in self?.refreshOutput() },
            onAudioInput: { [weak self] in self?.refreshInput() },
            onAudioInputCoverage: { [weak self] in self?.micMuteObserved = $0 },
            onLowPower: { [weak self] in
                self?.refreshTargeted([
                    RefreshProbe(key: "lowPower") {
                        .lowPower(enabled: Self.readLowPowerMode(), available: Self.lowPowerModeSupported())
                    },
                ])
            },
            onDisplays: { [weak self] in
                self?.refreshTargeted([
                    RefreshProbe(key: "trueTone") {
                        .trueTone(enabled: TrueTone.isEnabled(), available: TrueTone.isAvailable)
                    },
                    RefreshProbe(key: "nightShift") { .nightShift(NightShift.isEnabled()) },
                ])
            },
            onWiFi: { [weak self] in
                self?.refreshTargeted([
                    RefreshProbe(key: "wifi") {
                        let wifi = WiFiPower.state()
                        return .wifi(isOn: wifi.isOn, available: wifi.available, networkName: wifi.networkName)
                    },
                ])
            },
            onBluetooth: { [weak self] in
                guard let self else { return }
                let preferred = self.airPodsPreferredID
                self.refreshTargeted([
                    RefreshProbe(key: "bluetooth") { .bluetooth(BluetoothPower.isOn()) },
                    RefreshProbe(key: "airPods") {
                        .airPods(AirPods.status(preferredID: preferred), preferredID: preferred)
                    },
                ])
            },
            onFocus: { [weak self] in
                self?.refreshTargeted([
                    RefreshProbe(key: "doNotDisturb") { .focus(FocusMode.currentState()) },
                ])
            }
        ))
        self.monitor = monitor
        monitor.start()
        refreshInput()
    }

    func stopMonitoring() {
        monitor?.stop()
        monitor = nil
    }

    /// Re-reads targeted probes in response to live OS notifications without
    /// cancelling an in-flight full refresh.
    func refreshTargeted(_ probes: [RefreshProbe]) {
        for probe in probes {
            let key = probe.key
            let epoch = probeEpoch.beginRead(key)
            let read = probe.read
            Task { @MainActor [weak self] in
                let finding = await Self.blocking(read)
                guard let self, self.probeEpoch.accepts(key: key, captured: epoch) else { return }
                if case .unreadable = finding { return }
                self.apply(finding)
                self.reconcileTemporaryChange(key: key)
            }
        }
    }

    func refreshOutput() { refreshTargeted(Self.outputProbes(outputAudio)) }
    func refreshInput() { refreshTargeted(Self.inputProbes(inputAudio)) }

    private func liveProbes() -> [RefreshProbe] {
        Self.liveProbes(preferredAirPodsID: airPodsPreferredID, output: outputAudio, input: inputAudio)
    }

    static func liveProbes(
        preferredAirPodsID: String?,
        output: AudioAccess = .output,
        input: AudioAccess = .input
    ) -> [RefreshProbe] {
        [
            RefreshProbe(key: "darkMode") { SessionEffects.probe(.darkMode) },
            RefreshProbe(key: "desktopIcons") { SessionEffects.probe(.hideDesktopIcons) },
            RefreshProbe(key: "hiddenFiles") { SessionEffects.probe(.hiddenFiles) },
            RefreshProbe(key: "fileExtensions") { .fileExtensions(readFileExtensions()) },
            RefreshProbe(key: "dock") { .dockAutohide(readDockAutohide()) },
            RefreshProbe(key: "stageManager") { .stageManager(readStageManager()) },
            RefreshProbe(key: "nightShift") { .nightShift(NightShift.isEnabled()) },
            RefreshProbe(key: "trueTone") { .trueTone(enabled: TrueTone.isEnabled(), available: TrueTone.isAvailable) },
            RefreshProbe(key: "wifi") {
                let wifi = WiFiPower.state()
                return .wifi(isOn: wifi.isOn, available: wifi.available, networkName: wifi.networkName)
            },
            RefreshProbe(key: "bluetooth") { .bluetooth(BluetoothPower.isOn()) },
            RefreshProbe(key: "airPods") {
                .airPods(AirPods.status(preferredID: preferredAirPodsID), preferredID: preferredAirPodsID)
            },
            RefreshProbe(key: "airDrop") { .airDrop(readAirDrop()) },
            RefreshProbe(key: "lowPower") {
                .lowPower(enabled: readLowPowerMode(), available: lowPowerModeSupported())
            },
            RefreshProbe(key: "doNotDisturb") { .focus(FocusMode.currentState()) },
            RefreshProbe(key: "accessibility") { .accessibility(AXIsProcessTrusted()) },
        ] + outputProbes(output) + inputProbes(input)
    }

    private static func outputProbes(_ access: AudioAccess) -> [RefreshProbe] {
        [
            RefreshProbe(key: "audio") { .audio(devices: access.devices(), current: access.current()) },
            RefreshProbe(key: "mute") { .mute(access.currentMuteState()) },
        ]
    }

    private static func inputProbes(_ access: AudioAccess) -> [RefreshProbe] {
        [
            RefreshProbe(key: "audioInput") { .audioInput(devices: access.devices(), current: access.current()) },
            RefreshProbe(key: "micMute") { .micMute(access.currentMuteState()) },
        ]
    }

    private func apply(_ finding: RefreshFinding) {
        switch finding {
        case .unreadable: return
        case .darkMode(let value):
            guard !busyActions.contains("darkMode") else { return }
            darkMode = value
        case .desktopIconsVisible(let value):
            guard !busyActions.contains("desktopIcons"), !busyActions.contains("presentation") else { return }
            hideDesktopIcons = !value
        case .hiddenFiles(let value):
            guard !busyActions.contains("hiddenFiles") else { return }
            showHiddenFiles = value
        case .fileExtensions(let value):
            guard !busyActions.contains("fileExtensions") else { return }
            showFileExtensions = value
        case .dockAutohide(let value):
            guard !busyActions.contains("dock") else { return }
            dockAutohide = value
        case .stageManager(let value):
            guard !busyActions.contains("stageManager") else { return }
            stageManager = value
        case .nightShift(let value):
            guard !busyActions.contains("nightShift") else { return }
            nightShift = value
        case .trueTone(let enabled, let available):
            trueToneAvailable = available
            guard !busyActions.contains("trueTone") else { return }
            trueTone = enabled
        case .wifi(let isOn, let available, let networkName):
            wifiAvailable = available
            guard !busyActions.contains("wifi") else { return }
            wifi = isOn
            wifiNetworkName = isOn ? networkName : nil
        case .bluetooth(let value):
            guard !busyActions.contains("bluetooth") else { return }
            bluetooth = value
        case .airPods(let status, let preferredID):
            guard !busyActions.contains("airPods") else { return }
            applyAirPodsStatus(
                status.reconciled(
                    capturedPreferredID: preferredID,
                    currentPreferredID: airPodsPreferredID
                )
            )
        case .airDrop(let mode):
            guard !busyActions.contains("airDrop") else { return }
            airDropMode = mode
        case .lowPower(let enabled, let available):
            lowPowerModeAvailable = available
            guard !busyActions.contains("lowPower") else { return }
            lowPowerMode = enabled
        case .mute(let value):
            guard !busyActions.contains("mute") else { return }
            muteState = value
        case .audio(let devices, let current):
            guard !busyActions.contains("audio") else { return }
            audioDevices = devices
            audioOutputID = current
        case .micMute(let value):
            guard !busyActions.contains("micMute") else { return }
            micMuteState = value
            if micMuteObserved {
                micMuteConfirmed = true
            } else if value.supported {
                monitor?.recheckAudio()
            }
        case .audioInput(let devices, let current):
            guard !busyActions.contains("audioInput") else { return }
            audioInputDevices = devices
            audioInputID = current
            micMuteAvailable = !devices.isEmpty
        case .focus(let state):
            guard !busyActions.contains("doNotDisturb") else { return }
            doNotDisturbActive = state?.isActive
            activeFocusName = state?.subtitle
        case .accessibility(let granted):
            accessibilityGranted = granted
            clearPermissionFailureIfGranted()
        }
    }

    // MARK: - Settings

    func refreshSettings() {
        let generation = settingsRefresh.begin()
        Task { @MainActor [weak self] in
            await Task.yield()
            let snapshot = await Self.blocking { Self.readSettingsSnapshot() }
            guard let self, self.settingsRefresh.accepts(generation) else { return }
            self.applySettings(snapshot)
        }
    }

    nonisolated private static func readSettingsSnapshot() -> SettingsProbeResult {
        let status = SMAppService.mainApp.status
        let launchStatus: String?
        switch status {
        case .requiresApproval:
            launchStatus = "Approval required"
        case .notFound:
            launchStatus = "Unavailable"
        case .enabled, .notRegistered:
            launchStatus = nil
        @unknown default:
            launchStatus = nil
        }
        return SettingsProbeResult(
            launchEnabled: status == .enabled,
            launchStatus: launchStatus,
            accessibilityGranted: AXIsProcessTrusted(),
            automationStatus: AutomationPermission.status(),
            bluetoothWarningSuppressed: UserDefaults.standard.bool(forKey: suppressBluetoothWarningKey)
        )
    }

    private func applySettings(_ snapshot: SettingsProbeResult) {
        launchAtLogin = snapshot.launchEnabled
        launchAtLoginStatus = snapshot.launchStatus
        bluetoothWarningSuppressed = snapshot.bluetoothWarningSuppressed
        accessibilityGranted = snapshot.accessibilityGranted
        clearPermissionFailureIfGranted()
        automationAccess = AutomationAccess.from(status: snapshot.automationStatus)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        _ = settingsRefresh.begin()
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshSettings()
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            launchAtLoginStatus = "Couldn't update"
        }
    }

    func checkForUpdates() {
        guard !isCheckingForUpdates else { return }
        isCheckingForUpdates = true
        updateStatus = "Checking…"
        latestReleaseURL = nil

        Task {
            do {
                let release = try await Self.fetchLatestRelease()
                let current = Self.appVersion
                latestReleaseURL = release.htmlURL
                if SystemParsing.isVersion(release.version, newerThan: current) {
                    updateStatus = "Update available: \(release.version)"
                } else {
                    updateStatus = "Up to date (\(current))"
                }
            } catch {
                latestReleaseURL = GitHubLinks.releases
                updateStatus = "Couldn't check"
            }
            isCheckingForUpdates = false
        }
    }

    func openLatestReleasePage() {
        NSWorkspace.shared.open(latestReleaseURL ?? GitHubLinks.releases)
    }

    func openAccessibilitySettings() {
        openSystemSettingsPane("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    func openAutomationSettings() {
        openSystemSettingsPane("x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
    }

    func openLoginItemsSettings() {
        openSystemSettingsPane("x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
    }

    func openBluetoothSettings() {
        openSystemSettingsPane("x-apple.systempreferences:com.apple.BluetoothSettings")
    }

    func openSoundSettings() {
        openSystemSettingsPane("x-apple.systempreferences:com.apple.Sound-Settings.extension")
    }

    func openSettings(for control: ToggleID) {
        switch control {
        case .doNotDisturb where !accessibilityGranted: openAccessibilitySettings()
        case .doNotDisturb: openSystemSettingsPane("x-apple.systempreferences:com.apple.Focus-Settings.extension")
        case .bluetooth, .airPods: openBluetoothSettings()
        case .wifi: openSystemSettingsPane("x-apple.systempreferences:com.apple.wifi-settings-extension")
        case .mute, .micMute: openSoundSettings()
        case .lowPowerMode: openSystemSettingsPane("x-apple.systempreferences:com.apple.Battery-Settings.extension")
        case .darkMode, .ejectAllDisks, .emptyTrash: openAutomationSettings()
        case .trueTone, .nightShift: openSystemSettingsPane("x-apple.systempreferences:com.apple.Displays-Settings.extension")
        default: break
        }
    }

    func resetBluetoothWarning() {
        UserDefaults.standard.removeObject(forKey: Self.suppressBluetoothWarningKey)
        bluetoothWarningSuppressed = false
    }

    var appVersionLabel: String { Self.appVersion }

    private func openSystemSettingsPane(_ urlString: String) {
        if let url = URL(string: urlString), NSWorkspace.shared.open(url) { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }

    nonisolated private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleShortVersionString"] as? String)
            ?? (info?["CFBundleVersion"] as? String)
            ?? "Development"
    }

    nonisolated private struct GitHubRelease: Decodable {
        let tagName: String
        let name: String?
        let htmlURL: URL

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name
            case htmlURL = "html_url"
        }

        /// Release tag (`tag_name`); human titles may contain unrelated numbers.
        var version: String { tagName }
    }

    nonisolated private static func fetchLatestRelease() async throws -> GitHubRelease {
        var request = URLRequest(url: GitHubLinks.latestReleaseAPI)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Toggle", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(GitHubRelease.self, from: data)
    }

    // MARK: - Action execution and feedback

    /// Blocking system calls run on a dispatch thread. A cooperative task that
    /// blocks would stall later awaits, including subprocess reads in tests.
    nonisolated private static func blocking<Value: Sendable>(
        _ operation: @escaping @Sendable () -> Value
    ) async -> Value {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: operation())
            }
        }
    }

    nonisolated private static func offMain<Value: Sendable>(
        _ operation: @escaping @Sendable () -> Value
    ) async -> Value {
        await blocking(operation)
    }

    func canPerform(_ id: ToggleID) -> Bool {
        toggleAvailability.isEnabled(id) && ActionGate.accepts(id.actionKey, while: busyActions)
    }

    func isBusy(_ id: ToggleID) -> Bool {
        busyActions.contains { ToggleID.control(for: $0) == id }
    }

    /// Acquire the entire set together. Several keys in one scene may
    /// themselves share a service (for example, two Finder preferences).
    func beginSceneEdit(_ keys: Set<String>) -> Bool {
        guard keys.allSatisfy({ ActionGate.accepts($0, while: busyActions) }) else { return false }
        keys.forEach { retireProbes(for: $0) }
        busyActions.formUnion(keys)
        return true
    }

    func endSceneEdit(_ keys: Set<String>) {
        keys.forEach { retireProbes(for: $0) }
        busyActions.subtract(keys)
    }

    func beginAction(_ key: String) -> Bool {
        guard ActionGate.accepts(key, while: busyActions) else { return false }
        if let id = ToggleID.control(for: key) { clearFailure(for: id) }
        retireProbes(for: key)
        busyActions.insert(key)
        return true
    }

    /// Drops probe results captured before this edit, including a mute read
    /// when the edit switches audio output.
    func retireProbes(for key: String) {
        probeEpoch.invalidate(ProbeEpoch.keysRetired(byAction: key))
    }

    private func endAction(_ key: String) {
        retireProbes(for: key)
        busyActions.remove(key)
        reconcileTemporaryChange(key: key)
    }

    func finishAction(
        _ key: String,
        success: Bool,
        successMessage: String,
        failureMessage: String
    ) {
        endAction(key)
        showFeedback(
            success ? successMessage : failureMessage,
            symbol: success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
            isError: !success,
            control: ToggleID.control(for: key)
        )
    }

    private func performBooleanAction(
        key: String,
        title: String,
        target: Bool,
        apply: @escaping @MainActor (Bool) -> Void,
        operation: @escaping @Sendable () async -> Bool,
        read: @escaping @Sendable () -> Bool
    ) {
        guard beginAction(key) else { return }
        apply(target)

        Task { [weak self] in
            let operationSucceeded = await operation()
            let actual = await Self.offMain(read)
            guard let self else { return }
            apply(actual)
            self.finishAction(
                key,
                success: operationSucceeded && actual == target,
                successMessage: "\(title) is \(actual ? "on" : "off").",
                failureMessage: "Couldn’t change \(title)."
            )
        }
    }

    func dismissFeedback() {
        feedbackTask?.cancel()
        if let feedback, feedback.isError { failures.removeAll { $0 == feedback } }
        feedback = failures.last
    }

    func hasFailure(_ id: ToggleID) -> Bool {
        failures.contains { $0.control == id }
    }

    func clearFailure(for id: ToggleID) {
        guard hasFailure(id) else { return }
        failures.removeAll { $0.control == id }
        if feedback?.control == id { feedback = failures.last }
    }

    private func clearPermissionFailureIfGranted() {
        if accessibilityGranted, failures.contains(where: { $0.control == .doNotDisturb && $0.symbol == "hand.raised.fill" }) {
            clearFailure(for: .doNotDisturb)
        }
    }

    func showFeedback(_ message: String, symbol: String, isError: Bool = false, control: ToggleID? = nil) {
        let value = ActionFeedback(message: message, symbol: symbol, isError: isError, control: control)
        if let application = NSApp {
            NSAccessibility.post(
                element: application,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: message,
                    .priority: isError
                        ? NSAccessibilityPriorityLevel.high.rawValue
                        : NSAccessibilityPriorityLevel.medium.rawValue,
                ]
            )
        }
        if isError {
            failures = failures.filter { $0.control != control } + [value]
        } else {
            if let control { clearFailure(for: control) }
            guard failures.isEmpty else { return }
        }
        feedback = value
        feedbackTask?.cancel()
        guard !isError else { return }
        feedbackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self, self.feedback == value else { return }
            self.feedback = nil
        }
    }

    // MARK: - Appearance and Finder

    func toggleDarkMode() { togglePreference(.darkMode) }
    func toggleHideDesktopIcons() { togglePreference(.hideDesktopIcons) }
    func toggleHiddenFiles() { togglePreference(.hiddenFiles) }

    // MARK: - Keep Awake (caffeinate via IOKit power assertion)

    /// Toggle indefinitely, or pass `minutes` to auto-release after a timer.
    func setKeepAwake(_ on: Bool, minutes: Int? = nil) {
        let until = minutes.flatMap { $0 > 0 ? Date().addingTimeInterval(Double($0) * 60) : nil }
        configureKeepAwake(on, until: until, chosenMinutes: on ? minutes : nil)
        let succeeded = keepAwake == on
        let onMessage = minutes.flatMap { $0 > 0 ? "Keep Awake is on for \($0) minutes." : nil }
            ?? "Keep Awake is on."
        showFeedback(
            succeeded ? (on ? onMessage : "Keep Awake is off.") : "Couldn’t change Keep Awake.",
            symbol: succeeded
                ? (on ? "cup.and.saucer.fill" : "checkmark.circle.fill")
                : "exclamationmark.triangle.fill",
            isError: !succeeded,
            control: .keepAwake
        )
    }

    private func configureKeepAwake(
        _ on: Bool,
        until: Date?,
        chosenMinutes: Int? = nil,
        preserveChoice: Bool = false
    ) {
        keepAwakeTimer?.cancel()
        keepAwakeTimer = nil
        for id in assertionIDs { IOPMAssertionRelease(id) }
        assertionIDs = []
        keepAwakeUntil = nil
        keepAwake = false
        if !preserveChoice {
            keepAwakeChosenMinutes = nil
        }
        guard on else {
            watchKeepAwakeClock()
            return
        }

        for type in keepAwakeMode.assertionTypes {
            var assertionID: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(
                type as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "Toggle: Keep Awake (\(keepAwakeMode.commandEquivalent))" as CFString,
                &assertionID
            )
            if result == kIOReturnSuccess { assertionIDs.append(assertionID) }
        }
        guard !assertionIDs.isEmpty else {
            watchKeepAwakeClock()
            return
        }
        keepAwake = true
        if !preserveChoice {
            keepAwakeChosenMinutes = chosenMinutes
        }

        if let until {
            keepAwakeUntil = until
            let work = DispatchWorkItem { [weak self] in self?.setKeepAwake(false) }
            keepAwakeTimer = work
            DispatchQueue.main.asyncAfter(
                wallDeadline: .now() + max(0, until.timeIntervalSinceNow),
                execute: work
            )
        }
        watchKeepAwakeClock()
    }

    private func watchKeepAwakeClock() {
        keepAwakeWatch?.cancel()
        keepAwakeWatch = nil
        keepAwakeClock = Date()
        guard keepAwake, keepAwakeUntil != nil else { return }
        keepAwakeWatch = Task { [weak self] in
            while !Task.isCancelled {
                let nanos: UInt64
                if let controller = self, let deadline = controller.keepAwakeUntil,
                   let delay = KeepAwakeMenu.nextDisplayChange(until: deadline, now: Date()) {
                    nanos = UInt64((delay * 1_000_000_000).rounded())
                } else {
                    return
                }
                do {
                    try await Task.sleep(nanoseconds: nanos)
                } catch {
                    return
                }
                guard !Task.isCancelled, let controller = self else { return }
                controller.keepAwakeClock = Date()
            }
        }
    }

    private func reconfigureKeepAwake() {
        let until = keepAwakeUntil
        configureKeepAwake(true, until: until, preserveChoice: true)
        showFeedback(
            keepAwake
                ? "Keep Awake now uses \(keepAwakeMode.title.lowercased())."
                : "Couldn’t update the Keep Awake assertion.",
            symbol: keepAwake ? "cup.and.saucer.fill" : "exclamationmark.triangle.fill",
            isError: !keepAwake,
            control: .keepAwake
        )
    }

    func toggleKeepAwake() {
        setKeepAwake(!keepAwake, minutes: keepAwake ? nil : defaultKeepAwakeMinutes)
    }

    /// Re-evaluates a timed Keep Awake session after system wake or a wall-clock jump.
    func reconcileKeepAwakeDeadline(now: Date = Date()) {
        guard keepAwake, let until = keepAwakeUntil else { return }
        if until <= now {
            setKeepAwake(false)
            return
        }
        keepAwakeTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.setKeepAwake(false) }
        keepAwakeTimer = work
        DispatchQueue.main.asyncAfter(
            wallDeadline: .now() + max(0, until.timeIntervalSince(now)),
            execute: work
        )
        watchKeepAwakeClock()
    }

    // MARK: - Mute

    func toggleMute() {
        guard muteState.supported else {
            showFeedback("Output doesn’t support mute.", symbol: "speaker.slash.fill", isError: true, control: .mute)
            refreshOutput()
            return
        }
        setMuted(!muted)
    }

    /// Acts only on the device whose state was last read. If another one becomes
    /// the default before anything is written, `onMoved` runs instead of
    /// reporting a failure, so a link can read the new device and try again.
    /// Once a channel has been tried, the change is reported and never repeated
    /// on the new device.
    func setMuted(_ target: Bool, onMoved: (@MainActor () -> Void)? = nil) {
        guard beginAction("mute") else { return }
        let device = audioOutputID
        let access = outputAudio
        Task { [weak self] in
            let outcome = await Self.offMain { access.changeMute(to: target, on: device) }
            guard let self else { return }
            self.muteState = outcome.state
            if outcome.result == .moved, let onMoved {
                self.endAction("mute")
                self.refreshOutput()
                onMoved()
                return
            }
            self.finishAction(
                "mute",
                success: outcome.result == .confirmed,
                successMessage: "Mute is \(target ? "on" : "off").",
                failureMessage: Self.muteFailure(outcome, title: "Mute", device: "Output")
            )
            self.refreshOutput()
        }
    }

    private static func muteFailure(_ outcome: MuteChange, title: String, device: String) -> String {
        switch outcome.result {
        case .moved, .interrupted: "\(device) changed before \(title) finished."
        case .confirmed, .failed:
            outcome.state.supported ? "Couldn’t change \(title)." : "\(device) doesn’t support mute."
        }
    }

    // MARK: - Mute Mic

    /// Without a readable state there is no opposite to switch to, and a guess
    /// could open or close the microphone against the user's intent.
    func toggleMicMute() {
        guard micMuteState.supported || !micMuteAvailable else {
            showFeedback("Input doesn’t support mute.", symbol: "mic.slash.fill", isError: true, control: .micMute)
            refreshInput()
            return
        }
        setMicMuted(!micMuted)
    }

    /// Bound to one device in the same way as `setMuted`.
    func setMicMuted(_ target: Bool, onMoved: (@MainActor () -> Void)? = nil) {
        guard micMuteAvailable else {
            showFeedback("No audio input.", symbol: "mic.slash.fill", isError: true, control: .micMute)
            return
        }
        guard beginAction("micMute") else { return }
        let device = audioInputID
        let access = inputAudio
        Task { [weak self] in
            let outcome = await Self.offMain { access.changeMute(to: target, on: device) }
            guard let self else { return }
            self.micMuteState = outcome.state
            if outcome.result == .moved, let onMoved {
                self.endAction("micMute")
                self.refreshInput()
                onMoved()
                return
            }
            self.finishAction(
                "micMute",
                success: outcome.result == .confirmed,
                successMessage: target ? "Microphone muted." : "Microphone unmuted.",
                failureMessage: Self.muteFailure(outcome, title: "Mute Mic", device: "Input")
            )
            self.refreshInput()
        }
    }

    func selectAudioInputDevice(_ id: AudioDeviceID) {
        guard beginAction("audioInput") else { return }
        let access = inputAudio
        Task { [weak self] in
            let selected = await Self.offMain { access.select(id) }
            guard let snapshot = await self?.settledSnapshot(access, action: "audioInput"), let self else { return }
            self.audioInputDevices = snapshot.devices
            self.audioInputID = snapshot.current
            self.micMuteAvailable = !snapshot.devices.isEmpty
            self.micMuteState = snapshot.mute
            self.finishAction(
                "audioInput",
                success: selected && snapshot.current == id,
                successMessage: "Audio input: \(self.audioInputName).",
                failureMessage: "Couldn’t switch audio input."
            )
            self.refreshInput()
        }
    }

    /// A system event during the read starts a newer one, so what was read may
    /// be out of date. Read again instead of publishing over the newer value.
    private func settledSnapshot(_ access: AudioAccess, action: String) async -> AudioSnapshot {
        let keys = ProbeEpoch.keysRetired(byAction: action)
        var snapshot = AudioSnapshot(devices: [], current: 0, mute: .unavailable)
        for _ in 0..<3 {
            let started = keys.map(probeEpoch.captured)
            snapshot = await Self.offMain { access.snapshot() }
            if keys.map(probeEpoch.captured) == started { return snapshot }
        }
        snapshot.mute = .unavailable
        return snapshot
    }

    // MARK: - Night Shift

    func toggleNightShift() {
        let target = !nightShift
        performBooleanAction(
            key: "nightShift",
            title: "Night Shift",
            target: target,
            apply: { [weak self] in self?.nightShift = $0 },
            operation: { await Self.offMain { NightShift.setEnabled(target) } },
            read: { NightShift.isEnabled() }
        )
    }

    // MARK: - True Tone

    func toggleTrueTone() {
        let target = !trueTone
        performBooleanAction(
            key: "trueTone",
            title: "True Tone",
            target: target,
            apply: { [weak self] in self?.trueTone = $0 },
            operation: { await Self.offMain { TrueTone.setEnabled(target) } },
            read: { TrueTone.isEnabled() }
        )
    }

    // MARK: - Wi-Fi

    func toggleWifi() {
        guard wifiAvailable else {
            showFeedback("Wi-Fi unavailable.", symbol: "wifi.exclamationmark", isError: true, control: .wifi)
            return
        }
        let target = !wifi
        guard beginAction("wifi") else { return }
        wifi = target
        if !target { wifiNetworkName = nil }
        Task { [weak self] in
            let operationSucceeded = await Self.offMain { WiFiPower.set(target) }
            let state = await Self.offMain { WiFiPower.state() }
            guard let self else { return }
            self.wifi = state.isOn
            self.wifiAvailable = state.available
            self.wifiNetworkName = state.isOn ? state.networkName : nil
            self.finishAction(
                "wifi",
                success: operationSucceeded && state.isOn == target,
                successMessage: target ? "Wi-Fi on." : "Wi-Fi off.",
                failureMessage: "Couldn’t change Wi-Fi."
            )
        }
    }

    // MARK: - Bluetooth

    func toggleBluetooth(
        fromLink: Bool = false,
        onCancel: (@MainActor () -> Void)? = nil
    ) {
        let target = !bluetooth
        guard beginAction("bluetooth") else { return }

        if !target, fromLink || !UserDefaults.standard.bool(forKey: Self.suppressBluetoothWarningKey) {
            let readSummary = bluetoothSummaryReader
            Task { [weak self] in
                let summary = await Self.offMain(readSummary)
                guard let self else { return }
                guard self.confirmBluetoothOff(summary, fromLink: fromLink) else {
                    onCancel?()
                    self.retireProbes(for: "bluetooth")
                    self.busyActions.remove("bluetooth")
                    return
                }
                self.performBluetoothChange(target)
            }
        } else {
            performBluetoothChange(target)
        }
    }

    private func performBluetoothChange(_ target: Bool) {
        bluetooth = target
        Task { [weak self] in
            let operationSucceeded = await Self.offMain { BluetoothPower.set(target) }
            let actual = await Self.offMain { BluetoothPower.isOn() }
            guard let self else { return }
            self.bluetooth = actual
            self.finishAction(
                "bluetooth",
                success: operationSucceeded && actual == target,
                successMessage: "Bluetooth is \(actual ? "on" : "off").",
                failureMessage: "Couldn’t change Bluetooth."
            )
        }
    }

    static func makeBluetoothOffAlert(_ summary: BluetoothConnectionSummary, fromLink: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = fromLink ? "A link wants to turn off Bluetooth" : "Turn off Bluetooth?"
        let names = summary.names
        if !names.isEmpty {
            var info = "This will disconnect \(names.count) connected "
                + "device\(names.count == 1 ? "" : "s"): \(names.joined(separator: ", "))."
            if summary.hasInputDevice {
                info += "\n\nThat includes a Bluetooth keyboard or mouse. You may lose input "
                    + "until you turn Bluetooth back on using a built-in or wired device."
            }
            alert.informativeText = info
        }
        let cancel = alert.addButton(withTitle: "Cancel")
        let off = alert.addButton(withTitle: "Turn Off Bluetooth")
        off.hasDestructiveAction = true
        alert.showsSuppressionButton = !fromLink
        alert.suppressionButton?.title = "Don't warn me again"
        LinkRunner.configureCancelDefault(on: alert, cancelButton: cancel)
        return alert
    }

    private func confirmBluetoothOff(_ summary: BluetoothConnectionSummary, fromLink: Bool) -> Bool {
        if summary.names.isEmpty && !fromLink { return true }

        let alert = Self.makeBluetoothOffAlert(summary, fromLink: fromLink)
        let response = alertPresenter(alert)
        let confirmed = response == .alertSecondButtonReturn
        if confirmed, !fromLink, alert.suppressionButton?.state == .on {
            UserDefaults.standard.set(true, forKey: Self.suppressBluetoothWarningKey)
            bluetoothWarningSuppressed = true
        }
        return confirmed
    }

    // MARK: - AirPods quick-connect

    func toggleAirPods() {
        guard let device = selectedAirPods else {
            showFeedback("Choose AirPods.", symbol: "airpods", isError: true, control: .airPods)
            return
        }
        guard beginAction("airPods") else { return }
        let target = !device.isConnected
        airPodsConnected = target
        performAirPodsChange(deviceID: device.id, deviceName: device.name, target: target)
    }

    func selectAirPodsDevice(_ id: String) {
        guard let device = airPodsDevices.first(where: { $0.id == id }) else { return }
        if device.isConnected {
            guard canPerform(.airPods) else { return }
            retireProbes(for: "airPods")
        } else {
            guard beginAction("airPods") else { return }
        }
        airPodsPreferredID = id
        UserDefaults.standard.set(id, forKey: Self.preferredAirPodsIDKey)
        airPodsSelectedID = id
        airPodsConnected = device.isConnected
        guard !device.isConnected else {
            showFeedback("\(device.name) selected.", symbol: "airpods", control: .airPods)
            return
        }
        airPodsConnected = true
        performAirPodsChange(deviceID: id, deviceName: device.name, target: true)
    }

    private func performAirPodsChange(
        deviceID: String,
        deviceName: String,
        target: Bool
    ) {
        let preferredID = airPodsPreferredID
        Task { [weak self] in
            let btOn = await Self.offMain { BluetoothPower.isOn() }
            if target, !btOn {
                guard let self else { return }
                self.airPodsConnected = false
                self.bluetooth = false
                self.finishAction(
                    "airPods",
                    success: false,
                    successMessage: "",
                    failureMessage: "Turn on Bluetooth to connect \(deviceName)."
                )
                return
            }
            let operationSucceeded = await Self.offMain {
                AirPods.setConnected(deviceID: deviceID, connected: target)
            }
            let status = await Self.offMain {
                AirPods.status(preferredID: preferredID)
            }
            guard let self else { return }
            self.applyAirPodsStatus(status)
            let actual = status.devices.first { $0.id == deviceID }?.isConnected ?? false
            self.finishAction(
                "airPods",
                success: operationSucceeded && actual == target,
                successMessage: "\(deviceName) \(actual ? "connected" : "disconnected").",
                failureMessage: "Couldn’t \(target ? "connect" : "disconnect") \(deviceName)."
            )
        }
    }

    private func applyAirPodsStatus(_ status: AirPodsStatus) {
        airPodsDevices = status.devices
        airPodsSelectedID = status.selectedID
        airPodsAvailable = !status.devices.isEmpty
        airPodsConnected = status.selectedDevice?.isConnected ?? false
    }

    // MARK: - Do Not Disturb (best-effort UI scripting of Control Center)

    func toggleDoNotDisturb() {
        guard AXIsProcessTrusted() else {
            accessibilityGranted = false
            showFeedback(
                "Do Not Disturb needs Accessibility.", symbol: "hand.raised.fill", isError: true, control: .doNotDisturb
            )
            return
        }
        accessibilityGranted = true
        guard beginAction("doNotDisturb") else { return }
        Task { [weak self] in
            let before = await Self.offMain { FocusMode.currentState() }
            let result: CommandResult?
            if let target = before?.toggleTarget {
                result = await Shell.execute("/usr/bin/osascript", ["-e", FocusMode.toggleScript, target])
            } else {
                result = nil
            }
            let updated = await Self.offMain {
                var state = FocusMode.currentState()
                if result?.success == true {
                    for _ in 0..<10 {
                        if before?.confirmsToggle(to: state) == true { break }
                        Thread.sleep(forTimeInterval: 0.1)
                        state = FocusMode.currentState()
                    }
                }
                return state
            }
            guard let self else { return }
            self.doNotDisturbActive = updated?.isActive
            self.activeFocusName = updated?.subtitle
            self.finishAction(
                "doNotDisturb",
                success: result?.success == true && before?.confirmsToggle(to: updated) == true,
                successMessage: updated?.isActive == true ? "Do Not Disturb is on." : "Focus is off.",
                failureMessage: result?.isAutomationDenied == true
                    ? "Allow Automation in Settings."
                    : "Check Do Not Disturb in Control Center → Focus."
            )
        }
    }

    // MARK: - Show File Extensions

    func toggleFileExtensions() {
        let target = !showFileExtensions
        performBooleanAction(
            key: "fileExtensions",
            title: "Show File Extensions",
            target: target,
            apply: { [weak self] in self?.showFileExtensions = $0 },
            operation: {
                let result = await Shell.execute(
                    "/usr/bin/defaults",
                    ["write", "-g", "AppleShowAllExtensions", "-bool", target ? "true" : "false"]
                )
                guard result.success else { return false }
                return await SystemPreferences.reloadProcessIfRunning("Finder")
            },
            read: { Self.readFileExtensions() }
        )
    }

    nonisolated private static func readFileExtensions() -> Bool {
        SystemPreferences.readBool(domain: nil, key: "AppleShowAllExtensions")
    }

    // MARK: - Dock Auto-hide

    func toggleDockAutohide() {
        let target = !dockAutohide
        performBooleanAction(
            key: "dock",
            title: "Dock Auto-hide",
            target: target,
            apply: { [weak self] in self?.dockAutohide = $0 },
            operation: {
                let result = await Shell.execute(
                    "/usr/bin/defaults",
                    ["write", "com.apple.dock", "autohide", "-bool", target ? "true" : "false"]
                )
                guard result.success else { return false }
                return await SystemPreferences.reloadProcessIfRunning("Dock")
            },
            read: { Self.readDockAutohide() }
        )
    }

    nonisolated private static func readDockAutohide() -> Bool {
        SystemPreferences.readBool(domain: "com.apple.dock", key: "autohide")
    }

    // MARK: - Stage Manager

    func toggleStageManager() {
        let target = !stageManager
        performBooleanAction(
            key: "stageManager",
            title: "Stage Manager",
            target: target,
            apply: { [weak self] in self?.stageManager = $0 },
            operation: {
                let result = await Shell.execute(
                    "/usr/bin/defaults",
                    ["write", "com.apple.WindowManager", "GloballyEnabled", "-bool", target ? "true" : "false"]
                )
                guard result.success else { return false }
                return await SystemPreferences.reloadProcessIfRunning("WindowManager")
            },
            read: { Self.readStageManager() }
        )
    }

    nonisolated private static func readStageManager() -> Bool {
        SystemPreferences.readBool(domain: "com.apple.WindowManager", key: "GloballyEnabled")
    }

    // MARK: - Low Power Mode

    func toggleLowPowerMode() {
        let target = !lowPowerMode
        NSApp.activate(ignoringOtherApps: true)
        guard beginAction("lowPower") else { return }
        lowPowerMode = target

        Task { [weak self] in
            let result = await Self.offMain { LowPowerMode.setEnabled(target) }
            let actual = await Self.offMain { () -> Bool in
                if case .success = result {
                    for _ in 0..<30 {
                        let current = Self.readLowPowerMode()
                        if current == target { return current }
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                }
                return Self.readLowPowerMode()
            }
            guard let self else { return }

            self.lowPowerMode = actual
            self.retireProbes(for: "lowPower")
            self.busyActions.remove("lowPower")
            switch result {
            case .success where actual == target:
                self.showFeedback(
                    "Low Power Mode is \(actual ? "on" : "off").",
                    symbol: "checkmark.circle.fill"
                )
            case .success:
                self.showFeedback(
                    "macOS didn’t apply the Low Power Mode change.",
                    symbol: "exclamationmark.triangle.fill",
                    isError: true,
                    control: .lowPowerMode
                )
            case .cancelled:
                self.showFeedback(
                    "Low Power Mode wasn’t changed.",
                    symbol: "xmark.circle"
                )
            case .failure(let message):
                self.showFeedback(
                    "Couldn’t change Low Power Mode: \(message)",
                    symbol: "exclamationmark.triangle.fill",
                    isError: true,
                    control: .lowPowerMode
                )
            }
        }
    }

    nonisolated private static func readLowPowerMode() -> Bool {
        ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    /// `pmset -g` can omit `lowpowermode` even when supported; fall back to `pmset -g custom`.
    nonisolated private static func lowPowerModeSupported() -> Bool {
        if SystemParsing.lowPowerModeValue(in: Shell.run("/usr/bin/pmset", ["-g"])) != nil {
            return true
        }
        return SystemParsing.lowPowerModeValue(
            in: Shell.run("/usr/bin/pmset", ["-g", "custom"])
        ) != nil
    }

    // MARK: - Audio output

    func selectAudioDevice(_ id: AudioDeviceID) {
        guard beginAction("audio") else { return }
        let access = outputAudio
        Task { [weak self] in
            let selected = await Self.offMain { access.select(id) }
            guard let snapshot = await self?.settledSnapshot(access, action: "audio"), let self else { return }
            self.audioDevices = snapshot.devices
            self.audioOutputID = snapshot.current
            self.muteState = snapshot.mute
            self.finishAction(
                "audio",
                success: selected && snapshot.current == id,
                successMessage: "Audio output: \(self.audioOutputName).",
                failureMessage: "Couldn’t switch audio output."
            )
            self.refreshOutput()
        }
    }

    // MARK: - AirDrop visibility (Off / Contacts Only / Everyone)

    nonisolated static let airDropModes = ["Off", "Contacts Only", "Everyone"]

    func setAirDrop(_ mode: String) {
        guard Self.airDropModes.contains(mode), beginAction("airDrop") else { return }
        let previous = airDropMode
        airDropMode = mode
        Task { [weak self] in
            let result = await Shell.execute(
                "/usr/bin/defaults",
                ["write", "com.apple.sharingd", "DiscoverableMode", "-string", mode]
            )
            var reloadSucceeded = false
            if result.success {
                reloadSucceeded = await SystemPreferences.reloadSharingDaemon()
            }
            let actual = await Self.offMain { Self.readAirDrop() }
            guard let self else { return }
            self.airDropMode = result.success ? actual : previous
            self.finishAction(
                "airDrop",
                success: reloadSucceeded && actual == mode,
                successMessage: "AirDrop: \(actual).",
                failureMessage: "Couldn’t change AirDrop visibility."
            )
        }
    }

    nonisolated private static func readAirDrop() -> String {
        guard let value = SystemPreferences.readString(domain: "com.apple.sharingd", key: "DiscoverableMode"),
              Self.airDropModes.contains(value) else {
            return "Off"
        }
        return value
    }

    // MARK: - Momentary actions

    func clearClipboard() {
        NSPasteboard.general.clearContents()
        showFeedback("Clipboard cleared.", symbol: "clipboard.fill", control: .clearClipboard)
    }

    func ejectAllDisks() {
        guard beginAction("eject") else { return }
        Task { [weak self] in
            let result = await Shell.execute(
                "/usr/bin/osascript",
                ["-e", "tell application \"Finder\" to eject (every disk whose ejectable is true)"]
            )
            guard let self else { return }
            self.finishAction(
                "eject",
                success: result.success,
                successMessage: "Ejectable disks were ejected.",
                failureMessage: result.isAutomationDenied
                    ? "Allow Automation in Settings."
                    : "One or more disks couldn’t be ejected."
            )
        }
    }

    func sleepNow() {
        Shell.spawn("/usr/bin/pmset", ["sleepnow"])
    }

    func startScreenSaver() {
        Shell.spawn("/usr/bin/open",
                    ["-a", "/System/Library/CoreServices/ScreenSaverEngine.app"])
    }

    func lockScreen() {
        guard beginAction("lockScreen") else { return }
        Task { [weak self] in
            let succeeded = await Self.offMain { ScreenLock.lock() }
            guard let self else { return }
            self.finishAction(
                "lockScreen",
                success: succeeded,
                successMessage: "Screen locked.",
                failureMessage: ScreenLock.isAvailable
                    ? "Couldn’t lock the screen."
                    : "Lock Screen isn’t available on this macOS version."
            )
        }
    }

    func sleepDisplay() {
        Shell.spawn("/usr/bin/pmset", ["displaysleepnow"])
    }

    static func makeEmptyTrashAlert(fromLink: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = fromLink ? "A link wants to empty the Trash" : "Empty the Trash?"
        alert.informativeText = "This permanently deletes every item in the Trash and cannot be undone."
        let cancel = alert.addButton(withTitle: "Cancel")
        let emptyButton = alert.addButton(withTitle: "Empty Trash")
        emptyButton.hasDestructiveAction = true
        LinkRunner.configureCancelDefault(on: alert, cancelButton: cancel)
        return alert
    }

    func emptyTrash(fromLink: Bool = false, onCancel: (@MainActor () -> Void)? = nil) {
        let alert = Self.makeEmptyTrashAlert(fromLink: fromLink)
        guard alertPresenter(alert) == .alertSecondButtonReturn else {
            onCancel?()
            return
        }
        guard beginAction("emptyTrash") else { return }

        Task { [weak self] in
            let result = await Shell.execute(
                "/usr/bin/osascript",
                ["-e", "tell application \"Finder\" to empty trash"],
                timeout: 300
            )
            guard let self else { return }
            self.finishAction(
                "emptyTrash",
                success: result.success,
                successMessage: "Trash emptied.",
                failureMessage: result.isAutomationDenied
                    ? "Allow Automation in Settings."
                    : "Couldn’t empty the Trash."
            )
        }
    }
}
