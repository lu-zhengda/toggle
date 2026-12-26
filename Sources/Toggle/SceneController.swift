import AppKit
import Combine
import Foundation

/// Owns saved scenes and the transactional snapshot/apply/restore lifecycle of the active scene.
@MainActor
final class SceneController: ObservableObject {
    @Published private(set) var scenes: [ToggleScene]
    @Published private(set) var active: ActiveSceneSession?
    @Published private(set) var isBusy = false
    @Published private(set) var busyLabel: String?
    @Published private(set) var clock = Date()
    @Published private(set) var feedback: SceneFeedback?

    private let system: SystemController?
    let effects: SceneEffects
    let defaults: UserDefaults
    private let persist: Bool
    private let onSystemChange: @MainActor () -> Void
    private var powerAssertion: PowerAssertion?
    private var timerWatch: Task<Void, Never>?
    private var feedbackTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var clockObserver: NSObjectProtocol?
    private var ending = false

    static let preview: SceneController = {
        let suite = "Toggle.ScenePreview.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        return SceneController(effects: .live, defaults: defaults, persist: false)
    }()

    var hasPendingScene: Bool {
        active != nil || isBusy
    }

    init(
        system: SystemController? = nil,
        effects: SceneEffects = .live,
        defaults: UserDefaults = .standard,
        persist: Bool = true,
        onSystemChange: @escaping @MainActor () -> Void = {}
    ) {
        self.system = system
        self.effects = effects
        self.defaults = defaults
        self.persist = persist
        self.onSystemChange = onSystemChange
        self.scenes = persist ? Self.loadScenes(from: defaults) : ToggleScene.starters
        system?.sceneController = self
    }

    func startClockObservers() {
        guard wakeObserver == nil, clockObserver == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.checkDeadline(now: Date())
            }
        }
        clockObserver = NotificationCenter.default.addObserver(
            forName: .NSSystemClockDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.checkDeadline(now: Date())
            }
        }
    }

    func stopClockObservers() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        if let clockObserver {
            NotificationCenter.default.removeObserver(clockObserver)
            self.clockObserver = nil
        }
        timerWatch?.cancel()
        timerWatch = nil
    }

    // MARK: - Scene activation and clean restoration

    func activate(
        _ scene: ToggleScene,
        minutes: Int? = nil,
        now: Date = Date()
    ) async {
        guard !ending, !isBusy else { return }

        if let current = active, current.sceneID == scene.id {
            if current.needsRetry || minutes == nil {
                await restoreActive()
            } else if let minutes {
                updateDeadline(minutes: minutes, now: now)
            }
            return
        }

        if let conflict = conflictingTemporary(for: scene) {
            let message = conflict == .presentation
                ? "End Presentation first."
                : "End \(conflict.title) timer first."
            showFeedback(message, symbol: "timer", isError: true)
            return
        }

        let keys = editKeys(for: scene)
        guard system?.beginSceneEdit(keys) != false else {
            showFeedback("Setting in use. Try again.", symbol: "timer", isError: true)
            return
        }
        isBusy = true
        busyLabel = "Applying…"
        feedback = nil
        defer { finishEdit(keys) }

        if active != nil {
            busyLabel = "Restoring…"
            let restoredPrevious = await restoreActiveInternal()
            guard restoredPrevious, !ending else { return }
            busyLabel = "Applying…"
        }

        let availableRules = scene.systemRules.filter { effects.isAvailable($0.key) }
        var entries: [SceneSnapshotEntry] = []
        for rule in availableRules {
            switch await effects.snapshot(rule.key) {
            case .value(let original, let targetID):
                guard !ending else { return }
                entries.append(
                    SceneSnapshotEntry(
                        key: rule.key,
                        original: original,
                        applied: rule.target,
                        targetID: targetID
                    )
                )
            case .unavailable:
                guard !ending else { return }
                continue
            case .failed:
                guard !ending else { return }
                showFeedback("Couldn’t read \(rule.key.title).", symbol: "exclamationmark.triangle.fill", isError: true)
                return
            }
        }

        if scene.holdsKeepAwake {
            guard let assertion = effects.power(scene.name) else {
                showFeedback("Couldn’t start \(scene.name).", symbol: "exclamationmark.triangle.fill", isError: true)
                return
            }
            powerAssertion = assertion
        }

        let duration = minutes ?? scene.defaultMinutes
        let deadline = duration > 0 ? now.addingTimeInterval(TimeInterval(duration) * 60) : nil
        var session = ActiveSceneSession(
            sceneID: scene.id,
            sceneName: scene.name,
            symbol: scene.symbol,
            tint: scene.tint,
            entries: [],
            holdKeepAwake: scene.holdsKeepAwake,
            end: deadline
        )
        var verified = true
        var wroteFinder = false
        for entry in entries {
            if entry.shouldRestore {
                /// An earlier write may have waited for consent. Never claim a
                /// change made by somebody else while we were waiting.
                guard await effects.read(entry.key, entry.targetID) == entry.original, !ending else {
                    verified = false
                    break
                }
            }
            session.entries.append(entry)
            active = session
            guard entry.shouldRestore else { continue }
            /// Journal the attempt before crossing the system boundary, but
            /// never include a later write that we might not reach.
            saveActiveSession()
            let finder = entry.key.isFinderPreference
            guard await effects.write(entry.key, entry.applied, entry.targetID, !finder) else {
                verified = false
                break
            }
            wroteFinder = wroteFinder || finder
        }
        active = session
        saveActiveSession()
        if verified, wroteFinder, !(await effects.reloadFinder()) { verified = false }
        if verified {
            for entry in entries {
                if await effects.read(entry.key, entry.targetID) != entry.applied { verified = false }
            }
        }

        if verified && !ending {
            showFeedback("\(scene.name) active.", symbol: scene.symbol)
        } else {
            await restoreActiveInternal(rollback: true)
        }
    }

    func restoreActive() async {
        guard active != nil, !isBusy else { return }
        isBusy = true
        busyLabel = "Restoring…"
        let keys = editKeys()
        /// Let a manual override finish before deciding which values still belong to us.
        while system?.beginSceneEdit(keys) == false {
            do { try await Task.sleep(for: .milliseconds(50)) } catch {
                isBusy = false
                busyLabel = nil
                scheduleTimer()
                return
            }
        }
        defer { finishEdit(keys) }
        await restoreActiveInternal()
    }

    func keepChanges() {
        guard let session = active, !isBusy else { return }
        powerAssertion = nil
        active = nil
        saveActiveSession()
        timerWatch?.cancel()
        timerWatch = nil
        showFeedback("Kept \(session.sceneName) settings.", symbol: "checkmark.circle.fill")
    }

    func updateDeadline(minutes: Int, now: Date = Date()) {
        guard var current = active, !current.needsRetry, !isBusy else { return }
        guard ToggleScene.allowedDurations.contains(minutes) else { return }
        current.end = minutes > 0 ? now.addingTimeInterval(TimeInterval(minutes * 60)) : nil
        active = current
        saveActiveSession()
        scheduleTimer()
    }

    func checkDeadline(now: Date) async {
        guard !ending else { return }
        clock = now
        if let current = active, !current.needsRetry, let end = current.end, end <= now {
            await restoreActive()
            return
        }
        scheduleTimer()
    }

    /// Restores any scene left behind by an unexpected exit. Power assertions are
    /// already released by macOS on exit, so recovery only restores preferences.
    func recoverScene() async {
        guard persist,
              let data = defaults.data(forKey: ActiveSceneSession.storageKey),
              var old = try? JSONDecoder().decode(ActiveSceneSession.self, from: data) else { return }
        old.holdKeepAwake = false
        active = old
        await restoreActive()
    }

    func finishForTermination() async {
        ending = true
        timerWatch?.cancel()
        timerWatch = nil
        while isBusy {
            do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
        }
        await restoreActive()
    }

    func dismissFeedback() {
        feedbackTask?.cancel()
        feedback = nil
    }

    // MARK: - Scene catalog management

    func saveScene(_ scene: ToggleScene) {
        guard let clean = scene.sanitized() else { return }
        if let index = scenes.firstIndex(where: { $0.id == clean.id }) {
            scenes[index] = clean
        } else {
            scenes.append(clean)
        }
        saveScenes()
    }

    func deleteScene(id: String) {
        guard active?.sceneID != id else { return }
        scenes.removeAll { $0.id == id }
        saveScenes()
    }

    func moveScene(id: String, by offset: Int) {
        guard let index = scenes.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard scenes.indices.contains(target) else { return }
        scenes.swapAt(index, target)
        saveScenes()
    }

    func restoreDefaultScenes() {
        guard active == nil else { return }
        scenes = ToggleScene.starters
        saveScenes()
    }

    func scene(withID id: String) -> ToggleScene? {
        scenes.first { $0.id == id }
    }

    /// Returns a conflict message if a temporary timer for `id` would fight over a
    /// preference currently managed by the active scene.
    func temporaryTimerConflict(for id: ToggleID) -> String? {
        guard let active else { return nil }
        let ownsPreference = active.entries.contains { entry in
            entry.key.conflictingTemporaryIDs.contains(id)
        }
        guard ownsPreference else { return nil }
        return "End \(active.sceneName) first."
    }

    func reportConflict(_ message: String) {
        showFeedback(message, symbol: "timer", isError: true)
    }

    // MARK: - Private helpers

    /// Rollback, expiry and recovery share the same ownership check. An earlier
    /// write can suspend for a permission prompt, so read each setting just
    /// before restoring it. An unreadable setting stays on the retry list.
    @discardableResult
    private func restoreActiveInternal(rollback: Bool = false) async -> Bool {
        guard var session = active else { return true }
        powerAssertion = nil
        session.holdKeepAwake = false
        for index in session.entries.indices {
            let entry = session.entries[index]
            guard entry.shouldRestore else { continue }
            guard let current = await effects.read(entry.key, entry.targetID) else {
                session.entries[index].needsRetry = true
                continue
            }
            if current == entry.applied {
                if entry.key.requiresReload {
                    session.entries[index].reloadPending = true
                    active = session
                    saveActiveSession()
                }
                _ = await effects.write(entry.key, entry.original, entry.targetID, false)
                let observed = await effects.read(entry.key, entry.targetID)
                guard observed == entry.original else {
                    if observed == entry.applied { session.entries[index].reloadPending = false }
                    session.entries[index].needsRetry = true
                    continue
                }
            }
            session.entries[index].applied = entry.original
            session.entries[index].needsRetry = false
            active = session
            saveActiveSession()
        }

        /// A restored preference and a restarted service are separate
        /// obligations. Retrying a restart must never repeat a preference write.
        var finderResult: Bool?
        for index in session.entries.indices where session.entries[index].reloadPending == true {
            let key = session.entries[index].key
            let reloaded: Bool
            if key.isFinderPreference {
                if finderResult == nil { finderResult = await effects.reloadFinder() }
                reloaded = finderResult == true
            } else {
                reloaded = await effects.reloadService(key)
            }
            session.entries[index].reloadPending = !reloaded
            session.entries[index].needsRetry = !reloaded || session.entries[index].shouldRestore
        }

        active = session.needsRetry ? session : nil
        saveActiveSession()
        if session.needsRetry {
            showFeedback(
                "Couldn’t restore \(session.sceneName).",
                symbol: "exclamationmark.triangle.fill",
                isError: true,
                canRetry: true
            )
        } else if rollback {
            showFeedback("Couldn’t start \(session.sceneName).", symbol: "exclamationmark.triangle.fill", isError: true)
        } else {
            showFeedback("Restored \(session.sceneName).", symbol: "arrow.uturn.backward.circle.fill")
        }
        return !session.needsRetry
    }

    private func editKeys(for scene: ToggleScene? = nil) -> Set<String> {
        let restoring = active?.entries.filter { $0.shouldRestore || $0.reloadPending == true }.map(\.key) ?? []
        let applying = scene?.systemRules.map(\.key) ?? []
        return Set((restoring + applying).compactMap { ToggleID(rawValue: $0.rawValue)?.actionKey })
    }

    private func finishEdit(_ keys: Set<String>) {
        system?.endSceneEdit(keys)
        isBusy = false
        busyLabel = nil
        scheduleTimer()
        onSystemChange()
    }

    private func conflictingTemporary(for scene: ToggleScene) -> ToggleID? {
        guard let system else { return nil }
        for rule in scene.systemRules {
            for id in rule.key.conflictingTemporaryIDs where system.temporary[id] != nil {
                return id
            }
        }
        return nil
    }

    private func scheduleTimer() {
        timerWatch?.cancel()
        timerWatch = nil
        clock = Date()
        guard !ending, let current = active, !current.needsRetry, let deadline = current.end else { return }
        let delay: TimeInterval
        if deadline <= clock {
            delay = 0.25
        } else {
            delay = KeepAwakeMenu.nextDisplayChange(until: deadline, now: clock) ?? 1
        }
        timerWatch = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
            guard let self, !self.ending, !Task.isCancelled else { return }
            self.timerWatch = nil
            await self.checkDeadline(now: Date())
        }
    }

    private func showFeedback(
        _ message: String,
        symbol: String,
        isError: Bool = false,
        canRetry: Bool = false
    ) {
        let value = SceneFeedback(message: message, symbol: symbol, isError: isError, canRetry: canRetry)
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: isError
                    ? NSAccessibilityPriorityLevel.high.rawValue
                    : NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
        feedback = value
        feedbackTask?.cancel()
        guard !isError else { return }
        feedbackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self, self.feedback == value else { return }
            self.feedback = nil
        }
    }

    private func saveActiveSession() {
        guard persist else { return }
        if let active, let data = try? JSONEncoder().encode(active) {
            defaults.set(data, forKey: ActiveSceneSession.storageKey)
        } else {
            defaults.removeObject(forKey: ActiveSceneSession.storageKey)
        }
    }

    private func saveScenes() {
        guard persist else { return }
        if let data = try? JSONEncoder().encode(scenes) {
            defaults.set(data, forKey: ActiveSceneSession.scenesStorageKey)
        }
    }

    static func loadScenes(from defaults: UserDefaults) -> [ToggleScene] {
        guard let data = defaults.data(forKey: ActiveSceneSession.scenesStorageKey),
              let decoded = try? JSONDecoder().decode([ToggleScene].self, from: data) else {
            return ToggleScene.starters
        }
        var seen = Set<String>()
        return decoded.compactMap { scene in
            guard let clean = scene.sanitized(), seen.insert(clean.id).inserted else { return nil }
            return clean
        }
    }
}
