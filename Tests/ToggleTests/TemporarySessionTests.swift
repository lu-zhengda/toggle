import AppKit
import XCTest
@testable import Toggle

@MainActor
private final class SessionFixture {
    var values: [ToggleID: Bool] = [:]
    var writes: [Bool] = []
    var unreadable = false
    var blockWrites = false
    var reportWriteFailure = false
    var readDelay: UInt64 = 0
    var writeDelay: UInt64 = 0
    var powerAvailable = true
    var reloads = 0
    var canReload = true

    var effects: SessionEffects {
        SessionEffects(
            read: { id in await self.read(id) },
            write: { id, value in await self.write(id, value: value) },
            power: { self.powerAvailable ? PowerAssertion(types: []) : nil },
            reloadFinder: { await MainActor.run {
                self.reloads += 1
                return self.canReload
            } }
        )
    }

    private func read(_ id: ToggleID) async -> Bool? {
        if readDelay > 0 { try? await Task.sleep(nanoseconds: readDelay) }
        return unreadable ? nil : values[id, default: false]
    }

    private func write(_ id: ToggleID, value: Bool) async -> Bool {
        writes.append(value)
        if writeDelay > 0 { try? await Task.sleep(nanoseconds: writeDelay) }
        guard !blockWrites else { return false }
        values[id] = value
        return !reportWriteFailure
    }
}

@MainActor
final class TemporarySessionTests: XCTestCase {
    private var later: Date { Date().addingTimeInterval(600) }

    private func makeController(_ fixture: SessionFixture) throws -> SystemController {
        _ = NSApplication.shared
        let suite = "Toggle.SessionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return SystemController(sessionEffects: fixture.effects, sessionDefaults: defaults)
    }

    private func waitForAction(_ controller: SystemController) async throws {
        for _ in 0..<100 where !controller.busyActions.isEmpty {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(controller.busyActions.isEmpty)
    }

    func testExternalChangeDuringSiblingFinderEditRetiresTimer() async throws {
        let fixture = SessionFixture()
        let controller = try makeController(fixture)
        await controller.startSession(.hiddenFiles, until: later)
        XCTAssertTrue(controller.beginAction("fileExtensions"))
        fixture.values[.hiddenFiles] = false
        await controller.refreshTargeted([RefreshProbe(key: "hiddenFiles") { .hiddenFiles(false) }])[0].value
        controller.finishAction("fileExtensions", success: true, successMessage: "", failureMessage: "")
        XCTAssertNil(controller.temporary[.hiddenFiles])
        fixture.values[.hiddenFiles] = true
        await controller.finishSessions()
        XCTAssertEqual(fixture.writes, [true])
    }

    func testQuitCannotStartAnotherTimerWhileScenesAreRestoring() async throws {
        let fixture = SessionFixture()
        let controller = try makeController(fixture)
        await controller.finishSessions(terminating: true)
        await controller.startSession(.darkMode, until: later)
        XCTAssertTrue(fixture.writes.isEmpty)
        XCTAssertFalse(controller.hasPendingSessions)
    }

    func testReloadOnlyRetryAfterExpiryPreservesNewFinderChoice() async throws {
        for setting in [TemporarySetting.presentation, .hiddenFiles, .hideDesktopIcons] {
            let fixture = SessionFixture()
            let controller = try makeController(fixture)
            await controller.startSession(setting, until: later)
            fixture.canReload = false
            await controller.checkSessionDeadlines(now: later.addingTimeInterval(1))
            XCTAssertEqual(controller.temporary[setting.id]?.needsRetry, true)
            XCTAssertNil(controller.presentationPower)
            fixture.values[setting.preference] = true
            fixture.canReload = true
            let recovered = SystemController(sessionEffects: fixture.effects, sessionDefaults: controller.sessionDefaults)
            await recovered.recoverSessions()
            XCTAssertEqual(fixture.reloads, 3)
            XCTAssertEqual(fixture.writes, [true, false])
            XCTAssertFalse(recovered.hasPendingSessions)
        }
    }

    func testTimerExtendsWithoutReapplyingAndRestoresAtDeadline() async throws {
        let system = SessionFixture()
        let controller = try makeController(system)
        let initial = later
        let extended = initial.addingTimeInterval(600)
        await controller.startSession(.hiddenFiles, until: initial)
        XCTAssertTrue(controller.showHiddenFiles)
        XCTAssertNotNil(controller.sessionDefaults.data(forKey: TemporarySession.storageKey))
        await controller.startSession(.hiddenFiles, until: extended)
        await controller.checkSessionDeadlines(now: initial)
        XCTAssertEqual(system.writes, [true])
        XCTAssertEqual(controller.temporary[.hiddenFiles]?.end, extended)
        await controller.checkSessionDeadlines(now: extended)
        XCTAssertFalse(controller.showHiddenFiles)
        XCTAssertEqual(system.writes, [true, false])
        XCTAssertTrue(controller.temporary.isEmpty)
        XCTAssertNil(controller.sessionDefaults.data(forKey: TemporarySession.storageKey))
        XCTAssertNil(controller.sessionWatch)
    }

    func testLightModeRestoresDarkAndKeepMakesAChangePermanent() async throws {
        let system = SessionFixture()
        let controller = try makeController(system)
        system.values[.darkMode] = true
        controller.darkMode = true
        await controller.startSession(.darkMode, until: later)
        XCTAssertFalse(controller.darkMode)
        await controller.restoreSession(.darkMode)
        XCTAssertTrue(controller.darkMode)
        await controller.startSession(.darkMode, until: later)
        controller.selectSessionOption(SessionMenu.keep, for: .darkMode)
        await controller.finishSessions()
        XCTAssertFalse(controller.darkMode)
        XCTAssertEqual(system.writes, [false, true, false])
        XCTAssertFalse(controller.hasPendingSessions)
    }

    func testTimerStopsOnExternalChangeWithoutWritingAgain() async throws {
        let system = SessionFixture()
        let controller = try makeController(system)
        await controller.startSession(.hideDesktopIcons, until: later)
        XCTAssertTrue(controller.hideDesktopIcons)
        XCTAssertEqual(ToggleActions.isOn(.hideDesktopIcons, controller: controller), false)
        system.values[.hideDesktopIcons] = false
        await controller.finishSessions()
        XCTAssertFalse(controller.hideDesktopIcons)
        XCTAssertEqual(system.writes, [true])
        XCTAssertTrue(controller.temporary.isEmpty)
    }

    func testRefreshRetiresOnlyTheTimerThatChanged() async throws {
        let system = SessionFixture()
        let controller = try makeController(system)
        await controller.startSession(.darkMode, until: later)
        await controller.startSession(.hiddenFiles, until: later)
        let reads = controller.refresh(probes: [
            RefreshProbe(key: "darkMode") { .darkMode(false) },
            RefreshProbe(key: "hiddenFiles") { .unreadable },
        ])
        for read in reads { await read.value }
        XCTAssertNil(controller.temporary[.darkMode])
        XCTAssertNotNil(controller.temporary[.hiddenFiles])
        XCTAssertTrue(controller.showHiddenFiles)
        XCTAssertEqual(system.writes, [true, true])
        await controller.finishSessions()
        XCTAssertEqual(system.writes, [true, true, false])
    }

    func testPowerFailureAndStaleStateCannotStartATimer() async throws {
        let system = SessionFixture()
        let controller = try makeController(system)
        system.powerAvailable = false
        await controller.startSession(.presentation, until: later)
        XCTAssertNil(controller.presentationPower)
        system.values[.hiddenFiles] = true
        await controller.startSession(.hiddenFiles, until: later)
        XCTAssertTrue(controller.showHiddenFiles)
        XCTAssertEqual(controller.feedback?.control, .hiddenFiles)
        XCTAssertTrue(system.writes.isEmpty)
        XCTAssertTrue(controller.temporary.isEmpty)
    }

    func testUnverifiableRestoreSurvivesUntilRetry() async throws {
        let system = SessionFixture()
        let controller = try makeController(system)
        await controller.startSession(.hiddenFiles, until: later)
        system.unreadable = true
        await controller.restoreSession(.hiddenFiles)
        XCTAssertEqual(controller.temporary[.hiddenFiles]?.needsRetry, true)
        XCTAssertTrue(controller.feedback?.isError == true)
        XCTAssertNil(controller.sessionWatch)
        XCTAssertEqual(system.writes, [true])
        let options = ToggleActions.options(for: .hiddenFiles, controller: controller, menuMinutes: [])
        XCTAssertEqual(options.map(\.id), [SessionMenu.stop, SessionMenu.keep])
        system.unreadable = false
        await controller.restoreSession(.hiddenFiles)
        XCTAssertEqual(system.writes, [true, false])
        XCTAssertTrue(controller.temporary.isEmpty)
        XCTAssertFalse(controller.showHiddenFiles)
    }

    func testFailedWriteRollsBackIfPreferenceChanged() async throws {
        let system = SessionFixture()
        let controller = try makeController(system)
        system.reportWriteFailure = true
        await controller.startSession(.presentation, until: later)
        XCTAssertEqual(system.writes, [true, false])
        XCTAssertFalse(controller.hideDesktopIcons)
        XCTAssertTrue(controller.temporary.isEmpty)
        XCTAssertNil(controller.presentationPower)
        XCTAssertEqual(controller.feedback?.isError, true)
    }

    func testInterruptedSessionRecoversWithoutReacquiringPower() async throws {
        let system = SessionFixture()
        let controller = try makeController(system)
        await controller.startSession(.presentation, until: later)
        await controller.startSession(.darkMode, until: later)
        let recovered = SystemController(sessionEffects: system.effects, sessionDefaults: controller.sessionDefaults)
        system.powerAvailable = false
        await recovered.recoverSessions()
        XCTAssertTrue(recovered.temporary.isEmpty)
        XCTAssertNil(recovered.presentationPower)
        XCTAssertNil(recovered.sessionDefaults.data(forKey: TemporarySession.storageKey))
        XCTAssertEqual(system.values[.darkMode], false)
        XCTAssertEqual(system.values[.hideDesktopIcons], false)
        controller.sessionWatch?.cancel()
    }

    func testPresentationKeepsExistingPowerTimerAndAlreadyHiddenIcons() async throws {
        let system = SessionFixture()
        let controller = try makeController(system)
        controller.keepAwake = true
        let keepUntil = later
        controller.keepAwakeUntil = keepUntil
        system.values[.hideDesktopIcons] = true
        XCTAssertTrue(ToggleActions.needsChoice(.presentation, controller: controller))
        await controller.startSession(.presentation, until: later)
        XCTAssertFalse(ToggleActions.needsChoice(.presentation, controller: controller))
        XCTAssertNotNil(controller.presentationPower)
        XCTAssertEqual(controller.temporary[.presentation]?.shouldRestore, false)
        await controller.finishSessions()
        XCTAssertNil(controller.presentationPower)
        XCTAssertTrue(controller.keepAwake)
        XCTAssertEqual(controller.keepAwakeUntil, keepUntil)
        XCTAssertTrue(controller.hideDesktopIcons)
        XCTAssertTrue(system.writes.isEmpty)
    }

    func testDesktopPreferenceHasOnlyOneTimerAndManualChangeWins() async throws {
        let system = SessionFixture()
        let controller = try makeController(system)
        await controller.startSession(.presentation, until: later)
        await controller.startSession(.hideDesktopIcons, until: later)
        XCTAssertNil(controller.temporary[.hideDesktopIcons])
        XCTAssertEqual(controller.temporary.count, 1)
        controller.toggleHideDesktopIcons()
        try await waitForAction(controller)
        XCTAssertEqual(controller.temporary[.presentation]?.shouldRestore, false)
        XCTAssertNotNil(controller.presentationPower)
        await controller.finishSessions()
        XCTAssertEqual(system.writes, [true, false])
        XCTAssertNil(controller.presentationPower)
    }

    func testEndDuringPendingWriteWaitsForTheChangeAndRestoresIt() async throws {
        let system = SessionFixture()
        let controller = try makeController(system)
        system.writeDelay = 50_000_000
        let start = Task { await controller.startSession(.hiddenFiles, until: later) }
        for _ in 0..<100 where system.writes.isEmpty { try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(controller.hasPendingSessions)
        await controller.finishSessions()
        await start.value
        XCTAssertEqual(system.writes, [true, false])
        XCTAssertFalse(controller.hasPendingSessions)
        XCTAssertFalse(controller.showHiddenFiles)
    }

    func testQuitDuringInitialReadNeverStartsAChange() async throws {
        let system = SessionFixture()
        let controller = try makeController(system)
        system.readDelay = 40_000_000
        let start = Task { await controller.startSession(.hiddenFiles, until: later) }
        for _ in 0..<100 where !controller.hasPendingSessions { try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(controller.hasPendingSessions)
        await controller.finishSessions()
        await start.value
        XCTAssertTrue(system.writes.isEmpty)
        XCTAssertFalse(controller.hasPendingSessions)
    }

    func testRealTimerTaskFiresWithoutPanelOrRefresh() async throws {
        let system = SessionFixture()
        let controller = try makeController(system)
        await controller.startSession(.hiddenFiles, until: Date().addingTimeInterval(0.08))
        for _ in 0..<100 where controller.hasPendingSessions { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(system.writes, [true, false])
        XCTAssertFalse(controller.hasPendingSessions)
    }

    func testDueTimerWaitsForAnOverlappingFinderAction() async throws {
        let system = SessionFixture()
        let controller = try makeController(system)
        let end = later
        await controller.startSession(.hiddenFiles, until: end)
        XCTAssertTrue(controller.beginAction("fileExtensions"))
        await controller.checkSessionDeadlines(now: end)
        XCTAssertEqual(system.writes, [true])
        XCTAssertTrue(controller.hasPendingSessions)
        controller.finishAction("fileExtensions", success: true, successMessage: "Changed", failureMessage: "")
        await controller.checkSessionDeadlines(now: end)
        XCTAssertEqual(system.writes, [true, false])
        XCTAssertFalse(controller.hasPendingSessions)
    }

    func testFailedRestoreCanBeDismissedAndRetriedAfterRelaunch() async throws {
        let system = SessionFixture()
        let controller = try makeController(system)
        await controller.startSession(.presentation, until: later)
        system.blockWrites = true
        await controller.finishSessions()
        XCTAssertNil(controller.presentationPower)
        XCTAssertEqual(controller.temporary[.presentation]?.needsRetry, true)
        controller.dismissFeedback()
        XCTAssertNil(controller.feedback)
        XCTAssertNotNil(controller.sessionDefaults.data(forKey: TemporarySession.storageKey))
        system.blockWrites = false
        let next = SystemController(sessionEffects: system.effects, sessionDefaults: controller.sessionDefaults)
        await next.recoverSessions()
        XCTAssertEqual(system.values[.hideDesktopIcons], false)
        XCTAssertFalse(next.hasPendingSessions)
        XCTAssertNil(next.sessionDefaults.data(forKey: TemporarySession.storageKey))
    }

    func testDurationsAndTomorrowAcrossDaylightSaving() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 22)))
        let tomorrow = try XCTUnwrap(SessionMenu.deadline(for: "tomorrow", now: now, calendar: calendar))
        XCTAssertEqual(calendar.component(.hour, from: tomorrow), 8)
        XCTAssertEqual(calendar.component(.day, from: tomorrow), 8)
        XCTAssertEqual(tomorrow.timeIntervalSince(now), 9 * 3600)
        XCTAssertEqual(SessionMenu.deadline(for: "15", now: now), now.addingTimeInterval(900))
        XCTAssertNil(SessionMenu.deadline(for: "0", now: now))
        XCTAssertNil(SessionMenu.deadline(for: "-1", now: now))
        XCTAssertNil(SessionMenu.deadline(for: "99", now: now))
    }

    func testMissingFinderKeysDifferFromFailuresAndInversionIsConsistent() throws {
        let domain = "Toggle.FinderTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        func read(_ id: ToggleID) -> Bool? { SessionEffects.finderValue(id, domain: domain) }
        XCTAssertEqual(read(.hideDesktopIcons), false)
        XCTAssertEqual(read(.hiddenFiles), false)
        defaults.set("NO\n", forKey: "CreateDesktop")
        defaults.set("YES", forKey: "AppleShowAllFiles")
        XCTAssertEqual(read(.hideDesktopIcons), true)
        XCTAssertEqual(read(.hiddenFiles), true)
        defaults.set(1, forKey: "CreateDesktop")
        defaults.set("bad read", forKey: "AppleShowAllFiles")
        XCTAssertEqual(read(.hideDesktopIcons), false)
        XCTAssertNil(read(.hiddenFiles))
        XCTAssertNil(read(.bluetooth))
    }
}
