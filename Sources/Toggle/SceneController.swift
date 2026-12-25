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
        effects: SceneEffects = .live,
        defaults: UserDefaults = .standard,
        persist: Bool = true,
        onSystemChange: @escaping @MainActor () -> Void = {}
    ) {
        self.effects = effects
        self.defaults = defaults
        self.persist = persist
        self.onSystemChange = onSystemChange
        self.scenes = persist ? Self.loadScenes(from: defaults) : ToggleScene.starters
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
        temporaryConflicts: Set<ToggleID> = [],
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

        if let conflict = conflictingTemporary(for: scene, activeTemporary: temporaryConflicts) {
            let message = conflict == .presentation
                ? "End Presentation first."
                : "End \(conflict.title) timer first."
            showFeedback(message, symbol: "timer", isError: true)
            return
        }

        isBusy = true
        busyLabel = "Applying…"
        feedback = nil
        defer {
            isBusy = false
            busyLabel = nil
            scheduleTimer()
        }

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
        let deadline = duration > 0 ? now.addingTimeInterval(TimeInterval(duration * 60)) : nil
        let session = ActiveSceneSession(
            sceneID: scene.id,
            sceneName: scene.name,
            symbol: scene.symbol,
            tint: scene.tint,
            entries: entries,
            holdKeepAwake: scene.holdsKeepAwake,
            end: deadline
        )
        active = session
        saveActiveSession()

        let changed = entries.filter(\.shouldRestore)
        let writeOutcome = await applyChanges(changed.map { ($0.key, $0.applied, $0.targetID) })

        var allVerified = writeOutcome.allSucceeded
        var observedValues: [SceneSettingKey: SceneValue] = [:]
        for entry in changed {
            let observed = await effects.read(entry.key, entry.targetID)
            if let observed { observedValues[entry.key] = observed }
            if observed != entry.applied {
                allVerified = false
            }
        }

        onSystemChange()

        if allVerified && !ending {
            showFeedback("\(scene.name) active.", symbol: scene.symbol)
            return
        }

        powerAssertion = nil
        var rollbackPairs: [(SceneSettingKey, SceneValue, String?)] = []
        for entry in changed {
            let observed = observedValues[entry.key]
            if observed == nil || observed != entry.original {
                rollbackPairs.append((entry.key, entry.original, entry.targetID))
            }
        }
        _ = await applyChanges(rollbackPairs)

        var remaining = entries
        var unrecovered = false
        for index in remaining.indices where remaining[index].shouldRestore {
            let actual = await effects.read(remaining[index].key, remaining[index].targetID)
            if actual == remaining[index].original {
                remaining[index].applied = remaining[index].original
                remaining[index].needsRetry = false
            } else {
                remaining[index].needsRetry = true
                unrecovered = true
            }
        }

        onSystemChange()

        if unrecovered {
            var failed = session
            failed.entries = remaining
            failed.holdKeepAwake = false
            active = failed
            saveActiveSession()
            showFeedback(
                "Couldn’t restore \(scene.name).",
                symbol: "exclamationmark.triangle.fill",
                isError: true,
                canRetry: true
            )
        } else {
            active = nil
            saveActiveSession()
            showFeedback(
                "Couldn’t start \(scene.name).",
                symbol: "exclamationmark.triangle.fill",
                isError: true
            )
        }
    }

    func restoreActive() async {
        guard active != nil, !isBusy else { return }
        isBusy = true
        busyLabel = "Restoring…"
        defer {
            isBusy = false
            busyLabel = nil
            scheduleTimer()
        }
        _ = await restoreActiveInternal()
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
        if active != nil {
            isBusy = true
            _ = await restoreActiveInternal()
            isBusy = false
        }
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

    private func restoreActiveInternal() async -> Bool {
        guard var session = active else { return true }
        powerAssertion = nil
        session.holdKeepAwake = false

        var toWrite: [(Int, SceneSettingKey, SceneValue, String?)] = []
        var anyFailed = false

        for index in session.entries.indices {
            let entry = session.entries[index]
            guard entry.shouldRestore else {
                session.entries[index].needsRetry = false
                continue
            }
            guard let current = await effects.read(entry.key, entry.targetID) else {
                session.entries[index].needsRetry = true
                anyFailed = true
                continue
            }
            if current == entry.applied {
                toWrite.append((index, entry.key, entry.original, entry.targetID))
            } else {
                session.entries[index].applied = entry.original
                session.entries[index].needsRetry = false
            }
        }

        if !toWrite.isEmpty {
            _ = await applyChanges(toWrite.map { ($0.1, $0.2, $0.3) })
            for (index, key, original, targetID) in toWrite {
                let actual = await effects.read(key, targetID)
                if actual == original {
                    session.entries[index].applied = original
                    session.entries[index].needsRetry = false
                } else {
                    session.entries[index].needsRetry = true
                    anyFailed = true
                }
            }
        }

        onSystemChange()

        if anyFailed {
            active = session
            saveActiveSession()
            showFeedback(
                "Couldn’t restore \(session.sceneName).",
                symbol: "exclamationmark.triangle.fill",
                isError: true,
                canRetry: true
            )
            return false
        }

        active = nil
        saveActiveSession()
        showFeedback("Restored \(session.sceneName).", symbol: "arrow.uturn.backward.circle.fill")
        return true
    }

    private struct WriteBatchOutcome {
        var allSucceeded: Bool
    }

    private func applyChanges(_ changes: [(SceneSettingKey, SceneValue, String?)]) async -> WriteBatchOutcome {
        guard !changes.isEmpty else { return WriteBatchOutcome(allSucceeded: true) }
        var allSucceeded = true
        var wroteFinder = false

        for (key, value, targetID) in changes {
            if key.isFinderPreference {
                let wrote = await effects.write(key, value, targetID, false)
                if wrote {
                    wroteFinder = true
                } else {
                    allSucceeded = false
                }
            } else {
                let wrote = await effects.write(key, value, targetID, true)
                if !wrote { allSucceeded = false }
            }
        }

        if wroteFinder {
            let reloaded = await effects.reloadFinder()
            if !reloaded { allSucceeded = false }
        }
        return WriteBatchOutcome(allSucceeded: allSucceeded)
    }

    private func conflictingTemporary(
        for scene: ToggleScene,
        activeTemporary: Set<ToggleID>
    ) -> ToggleID? {
        guard !activeTemporary.isEmpty else { return nil }
        for rule in scene.systemRules {
            for candidate in rule.key.conflictingTemporaryIDs where activeTemporary.contains(candidate) {
                return candidate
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
