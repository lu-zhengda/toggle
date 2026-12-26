import Foundation

extension SystemController {
    func togglePreference(_ setting: TemporarySetting) {
        let id = setting.preference
        guard !endingSessions, !endIfTemporary(id), beginAction(id.actionKey) else { return }
        let previous = sessionValue(id)
        let target = !previous
        updateSessionValue(id, target)
        Task {
            let written = await sessionEffects.apply(id, target)
            let observed = await sessionEffects.read(id)
            updateSessionValue(id, observed ?? previous)
            let visible = id == .hideDesktopIcons ? !target : target
            let state = id == .darkMode ? (target ? "on" : "off") : (visible ? "shown" : "hidden")
            finishAction(
                id.actionKey, success: written && observed == target,
                successMessage: "\(id.title) \(state).", failureMessage: "Couldn’t change \(id.title)."
            )
        }
    }

    func selectSessionOption(_ choice: String, for setting: TemporarySetting) {
        guard !endingSessions else { return }
        if choice == SessionMenu.keep {
            guard canPerform(setting.id), let active = temporary[setting.id],
                  setting != .presentation || active.needsRetry else { return }
            removeSession(setting.id)
            clearFailure(for: setting.id)
        } else if choice == SessionMenu.stop {
            _ = endIfTemporary(setting.id)
        } else if let end = SessionMenu.deadline(for: choice, now: Date()) {
            Task { await startSession(setting, until: end) }
        }
    }

    func endIfTemporary(_ id: ToggleID) -> Bool {
        guard temporary[id] != nil else { return false }
        Task { await restoreSession(id) }
        return true
    }

    func startSession(_ setting: TemporarySetting, until end: Date) async {
        let id = setting.id
        let preference = setting.preference
        guard end > Date(), !endingSessions, canPerform(id) else { return }
        if let conflict = sceneController?.temporaryTimerConflict(for: id) {
            showFeedback(conflict, symbol: "timer", isError: true, control: id)
            return
        }
        if var active = temporary[id] {
            guard !active.needsRetry else { return }
            active.end = end
            temporary[id] = active
            saveSessions()
            return
        }
        guard !temporary.values.contains(where: { $0.setting.preference == preference }) else {
            let message = id == .presentation
                ? "End the Desktop Icons timer to present."
                : "End Presentation to set a desktop timer."
            showFeedback(message, symbol: "timer", isError: true, control: id)
            return
        }
        guard beginAction(id.actionKey) else { return }
        startingSessions.insert(id)
        defer { startingSessions.remove(id) }
        let expected = sessionValue(preference)
        let failure = "Couldn’t start \(id.title)."
        guard let original = await sessionEffects.read(preference), !endingSessions else {
            finishAction(id.actionKey, success: false, successMessage: "", failureMessage: failure)
            return
        }
        updateSessionValue(preference, original)
        guard setting == .presentation || original == expected else {
            finishAction(id.actionKey, success: false, successMessage: "", failureMessage: "Setting changed. Try again.")
            return
        }
        if setting == .presentation {
            guard let power = sessionEffects.power() else {
                finishAction(id.actionKey, success: false, successMessage: "", failureMessage: failure)
                return
            }
            presentationPower = power
        }

        let session = TemporarySession(setting: setting, original: original, end: end)
        temporary[id] = session
        saveSessions()
        var succeeded = true
        if session.shouldRestore {
            let written = await sessionEffects.apply(preference, session.applied)
            let observed = await sessionEffects.read(preference)
            if let observed { updateSessionValue(preference, observed) }
            succeeded = written && observed == session.applied
            if !succeeded {
                if id == .presentation { presentationPower = nil }
                _ = await restore(session, current: observed)
            }
        }
        finishAction(id.actionKey, success: succeeded, successMessage: "\(id.title) timer started.", failureMessage: failure)
    }

    /// Restore only what this session changed, and only if the user hasn't
    /// since changed it in another app. An unreadable preference is left alone.
    func restoreSession(_ id: ToggleID) async {
        guard let session = temporary[id], beginAction(id.actionKey) else { return }
        let preference = session.setting.preference
        if id == .presentation { presentationPower = nil }
        let current = session.shouldRestore ? await sessionEffects.read(preference) : nil
        let restored = await restore(session, current: current)
        finishAction(
            id.actionKey, success: restored, successMessage: "\(id.title) timer ended.",
            failureMessage: "Couldn’t restore \(preference.title)."
        )
    }

    private func restore(_ session: TemporarySession, current: Bool?) async -> Bool {
        let id = session.id
        let preference = session.setting.preference
        var restored = !session.shouldRestore
        if session.shouldRestore, let current {
            updateSessionValue(preference, current)
            if current == session.applied {
                if preference != .darkMode {
                    temporary[id]?.reloadPending = true
                    saveSessions()
                }
                _ = await sessionEffects.write(preference, session.original)
                if let actual = await sessionEffects.read(preference) {
                    updateSessionValue(preference, actual)
                    restored = actual == session.original
                }
            } else {
                restored = true
            }
        }
        if restored, temporary[id]?.reloadPending == true {
            temporary[id]?.applied = session.original
            saveSessions()
            restored = await sessionEffects.reloadFinder()
        }
        if restored {
            removeSession(id)
        } else {
            temporary[id]?.needsRetry = true
            saveSessions()
        }
        return restored
    }

    private func removeSession(_ id: ToggleID) {
        if id == .presentation { presentationPower = nil }
        if id == .presentation || id == .hideDesktopIcons {
            let other: ToggleID = id == .presentation ? .hideDesktopIcons : .presentation
            if failures.contains(where: { $0.control == other && $0.symbol == "timer" }) {
                clearFailure(for: other)
            }
        }
        temporary.removeValue(forKey: id)
        saveSessions()
    }

    private func sessionValue(_ id: ToggleID) -> Bool {
        switch id {
        case .darkMode: darkMode
        case .hiddenFiles: showHiddenFiles
        case .hideDesktopIcons: hideDesktopIcons
        default: false
        }
    }

    private func updateSessionValue(_ id: ToggleID, _ value: Bool) {
        switch id {
        case .darkMode: darkMode = value
        case .hiddenFiles: showHiddenFiles = value
        case .hideDesktopIcons: hideDesktopIcons = value
        default: break
        }
    }

    func reconcileTemporaryChange(key: String) {
        guard let active = temporary.values.first(where: { $0.setting.preference.actionKey == key }),
              !busyActions.contains(active.id.actionKey), !busyActions.contains(key),
              active.shouldRestore, !active.needsRetry,
              sessionValue(active.setting.preference) != active.applied else { return }
        if active.id == .presentation {
            temporary[active.id]?.applied = active.original
            saveSessions()
        } else {
            removeSession(active.id)
        }
    }

    private func saveSessions() {
        if temporary.isEmpty {
            sessionDefaults.removeObject(forKey: TemporarySession.storageKey)
        } else if let data = try? JSONEncoder().encode(Array(temporary.values)) {
            sessionDefaults.set(data, forKey: TemporarySession.storageKey)
        }
        scheduleSessionCheck()
    }

    func scheduleSessionCheck() {
        sessionWatch?.cancel()
        sessionWatch = nil
        sessionClock = Date()
        guard !endingSessions else { return }
        let deadlines = temporary.values.filter { !$0.needsRetry }.map(\.end)
        guard !deadlines.isEmpty else { return }
        let next = deadlines.map { deadline -> TimeInterval in
            if deadline <= sessionClock { return 0.25 }
            return KeepAwakeMenu.nextDisplayChange(until: deadline, now: sessionClock) ?? 1
        }.min() ?? 60
        sessionWatch = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(next * 1_000_000_000)) } catch { return }
            guard let self, !self.endingSessions, !Task.isCancelled else { return }
            self.sessionWatch = nil
            await self.checkSessionDeadlines(now: Date())
        }
    }

    func checkSessionDeadlines(now: Date) async {
        guard !endingSessions else { return }
        let due = temporary.values.filter { !$0.needsRetry && $0.end <= now }
        for session in due where temporary[session.id] == session {
            await restoreSession(session.id)
        }
        scheduleSessionCheck()
    }

    /// An unexpected exit releases power assertions but may leave a Finder
    /// or appearance preference behind. Finish that restore on the next launch.
    func recoverSessions() async {
        guard let data = sessionDefaults.data(forKey: TemporarySession.storageKey),
              let old = try? JSONDecoder().decode([TemporarySession].self, from: data) else { return }
        for session in old { temporary[session.id] = session }
        await finishSessions()
    }

    func finishSessions(terminating: Bool = false) async {
        endingSessions = true
        sessionWatch?.cancel()
        defer { endingSessions = terminating }
        while !startingSessions.isEmpty {
            do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
        }
        for id in Array(temporary.keys) {
            while temporary[id] != nil, !ActionGate.accepts(id.actionKey, while: busyActions) {
                do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
            }
            await restoreSession(id)
        }
    }
}
