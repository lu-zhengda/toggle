import AppKit
import SwiftUI
import XCTest
@testable import Toggle

@MainActor
private final class SceneFixture {
    var values: [SceneSettingKey: SceneValue] = [
        .hideDesktopIcons: .bool(false),
        .dockAutohide: .bool(false),
        .darkMode: .bool(false),
        .mute: .bool(false),
        .airDrop: .string("Contacts Only"),
        .nightShift: .bool(false),
        .trueTone: .bool(false),
        .stageManager: .bool(false),
        .hiddenFiles: .bool(false),
        .fileExtensions: .bool(false),
    ]
    var unavailable: Set<SceneSettingKey> = []
    var unreadable: Set<SceneSettingKey> = []
    var failingWrites: Set<SceneSettingKey> = []
    var writes: [(SceneSettingKey, SceneValue, Bool)] = []
    var journal: UserDefaults?
    var checkpoints: [Data] = []
    var reloads: [SceneSettingKey] = []
    var finderReloads = 0
    var finderReloadFails = false
    var powerAvailable = true
    var powerAcquisitions = 0
    var writeDelay: UInt64 = 0

    var effects: SceneEffects {
        SceneEffects(
            isAvailable: { key in !self.unavailable.contains(key) },
            read: { key in await self.read(key) },
            write: { key, value, reload in await self.write(key, value: value, reload: reload) },
            reloadFinder: { await self.reloadFinder() },
            power: { _ in
                guard self.powerAvailable else { return nil }
                self.powerAcquisitions += 1
                return PowerAssertion(types: [])
            }
        )
    }

    private func read(_ key: SceneSettingKey) async -> SceneValue? {
        guard !unreadable.contains(key) else { return nil }
        return values[key]
    }

    private func write(_ key: SceneSettingKey, value: SceneValue, reload: Bool) async -> Bool {
        if let data = journal?.data(forKey: ActiveSceneSession.storageKey) { checkpoints.append(data) }
        writes.append((key, value, reload))
        if writeDelay > 0 { try? await Task.sleep(nanoseconds: writeDelay) }
        guard !failingWrites.contains(key) else { return false }
        values[key] = value
        return true
    }

    private func reloadFinder() async -> Bool {
        finderReloads += 1
        return !finderReloadFails
    }
}

@MainActor
final class SceneTests: XCTestCase {
    private func freshDefaults() throws -> UserDefaults {
        let suite = "Toggle.SceneTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    func testStartersAndSanitizationRejectInvalidScenes() throws {
        let defaults = try freshDefaults()
        let controller = SceneController(defaults: defaults)
        XCTAssertEqual(controller.scenes.map(\.name), ["Share", "Focus", "Night"])
        XCTAssertTrue(controller.scenes.allSatisfy { $0.sanitized() == $0 })

        let blankName = ToggleScene(
            id: "x", name: "   ", symbol: "sparkles", tint: .blue, defaultMinutes: 60,
            rules: [SceneRule(key: .darkMode, target: .bool(true))]
        )
        XCTAssertNil(blankName.sanitized())

        let emptyRules = ToggleScene(
            id: "x", name: "Empty", symbol: "sparkles", tint: .blue, defaultMinutes: 60, rules: []
        )
        XCTAssertNil(emptyRules.sanitized())

        let mismatchedType = ToggleScene(
            id: "x", name: "Bad", symbol: "not-a-symbol", tint: .blue, defaultMinutes: 999,
            rules: [
                SceneRule(key: .darkMode, target: .string("dark")),
                SceneRule(key: .mute, target: .bool(true)),
                SceneRule(key: .mute, target: .bool(false)),
            ]
        )
        let cleaned = try XCTUnwrap(mismatchedType.sanitized())
        XCTAssertEqual(cleaned.symbol, "sparkles")
        XCTAssertEqual(cleaned.defaultMinutes, 60)
        XCTAssertEqual(cleaned.rules, [SceneRule(key: .mute, target: .bool(true))])

        var draft = SceneEditorDraft.blank()
        XCTAssertFalse(draft.canSave)
        draft.name = "Call"
        XCTAssertTrue(draft.canSave)
        XCTAssertEqual(draft.buildScene()?.name, "Call")
    }

    func testSnapshotAppliesOnlyChangedSettingsAndRestoresCleanly() async throws {
        let fixture = SceneFixture()
        fixture.values[.airDrop] = .string("Off")
        let defaults = try freshDefaults()
        var refreshCount = 0
        let controller = SceneController(
            effects: fixture.effects,
            defaults: defaults,
            onSystemChange: { refreshCount += 1 }
        )
        let share = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.share" })
        let now = Date()

        await controller.activate(share, now: now)
        XCTAssertEqual(controller.active?.sceneID, "builtin.share")
        XCTAssertEqual(fixture.values[.hideDesktopIcons], .bool(true))
        XCTAssertEqual(fixture.values[.dockAutohide], .bool(true))
        XCTAssertEqual(fixture.values[.airDrop], .string("Off"))
        XCTAssertEqual(fixture.powerAcquisitions, 1)
        XCTAssertEqual(fixture.writes.map(\.0), [.hideDesktopIcons, .dockAutohide])
        XCTAssertEqual(fixture.finderReloads, 1)
        XCTAssertEqual(refreshCount, 1)
        XCTAssertNotNil(defaults.data(forKey: ActiveSceneSession.storageKey))

        await controller.restoreActive()
        XCTAssertNil(controller.active)
        XCTAssertEqual(fixture.values[.hideDesktopIcons], .bool(false))
        XCTAssertEqual(fixture.values[.dockAutohide], .bool(false))
        XCTAssertEqual(fixture.values[.airDrop], .string("Off"))
        XCTAssertEqual(fixture.writes.map(\.0), [.hideDesktopIcons, .dockAutohide, .hideDesktopIcons, .dockAutohide])
        XCTAssertEqual(fixture.finderReloads, 2)
        XCTAssertEqual(refreshCount, 2)
        XCTAssertNil(defaults.data(forKey: ActiveSceneSession.storageKey))
    }

    func testMultipleFinderPreferencesBatchIntoSingleFinderReload() async throws {
        let fixture = SceneFixture()
        let controller = SceneController(effects: fixture.effects, defaults: try freshDefaults())
        let cleanDesktop = ToggleScene(
            id: "custom.clean",
            name: "Clean",
            symbol: "sparkles",
            tint: .teal,
            defaultMinutes: 30,
            rules: [
                SceneRule(key: .hideDesktopIcons, target: .bool(true)),
                SceneRule(key: .hiddenFiles, target: .bool(true)),
                SceneRule(key: .fileExtensions, target: .bool(true)),
            ]
        )

        await controller.activate(cleanDesktop)
        XCTAssertEqual(fixture.finderReloads, 1)
        XCTAssertTrue(fixture.writes.allSatisfy { !$0.2 })

        await controller.restoreActive()
        XCTAssertEqual(fixture.finderReloads, 2)
        XCTAssertEqual(fixture.values[.hideDesktopIcons], .bool(false))
        XCTAssertEqual(fixture.values[.hiddenFiles], .bool(false))
        XCTAssertEqual(fixture.values[.fileExtensions], .bool(false))
    }

    func testManualOverrideIsPreservedOnRestore() async throws {
        let fixture = SceneFixture()
        let controller = SceneController(effects: fixture.effects, defaults: try freshDefaults())
        let focus = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.focus" })

        await controller.activate(focus)
        XCTAssertEqual(fixture.values[.darkMode], .bool(true))
        XCTAssertEqual(fixture.values[.mute], .bool(true))

        fixture.values[.darkMode] = .bool(false)
        fixture.writes.removeAll()

        await controller.restoreActive()
        XCTAssertNil(controller.active)
        XCTAssertEqual(fixture.values[.darkMode], .bool(false))
        XCTAssertEqual(fixture.values[.mute], .bool(false))
        XCTAssertEqual(fixture.values[.airDrop], .string("Contacts Only"))
        XCTAssertFalse(fixture.writes.map(\.0).contains(.darkMode))
    }

    func testSwitchingScenesRestoresFirstBaselineBeforeSnapshottingSecond() async throws {
        let fixture = SceneFixture()
        let controller = SceneController(effects: fixture.effects, defaults: try freshDefaults())
        let focus = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.focus" })
        let share = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.share" })

        await controller.activate(focus)
        XCTAssertEqual(fixture.values[.darkMode], .bool(true))
        XCTAssertEqual(fixture.values[.mute], .bool(true))

        await controller.activate(share)
        XCTAssertEqual(controller.active?.sceneID, "builtin.share")
        XCTAssertEqual(fixture.values[.darkMode], .bool(false))
        XCTAssertEqual(fixture.values[.mute], .bool(false))
        XCTAssertEqual(fixture.values[.hideDesktopIcons], .bool(true))
        XCTAssertEqual(fixture.values[.dockAutohide], .bool(true))
        XCTAssertEqual(fixture.values[.airDrop], .string("Off"))

        await controller.restoreActive()
        XCTAssertNil(controller.active)
        XCTAssertEqual(fixture.values[.hideDesktopIcons], .bool(false))
        XCTAssertEqual(fixture.values[.dockAutohide], .bool(false))
        XCTAssertEqual(fixture.values[.airDrop], .string("Contacts Only"))
    }

    func testActiveSceneRetapRestoresAndExplicitDurationExtendsWithoutRewriting() async throws {
        let fixture = SceneFixture()
        let controller = SceneController(effects: fixture.effects, defaults: try freshDefaults())
        let focus = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.focus" })
        let start = Date()

        await controller.activate(focus, minutes: 30, now: start)
        let writesAfterStart = fixture.writes.count
        let firstEnd = try XCTUnwrap(controller.active?.end)
        XCTAssertEqual(firstEnd.timeIntervalSince(start), 30 * 60, accuracy: 1)

        await controller.activate(focus, minutes: 120, now: start)
        XCTAssertEqual(fixture.writes.count, writesAfterStart)
        let extendedEnd = try XCTUnwrap(controller.active?.end)
        XCTAssertEqual(extendedEnd.timeIntervalSince(start), 120 * 60, accuracy: 1)

        await controller.checkDeadline(now: firstEnd)
        XCTAssertNotNil(controller.active)

        await controller.checkDeadline(now: extendedEnd)
        XCTAssertNil(controller.active)
        XCTAssertEqual(fixture.values[.darkMode], .bool(false))

        await controller.activate(focus, minutes: 60, now: start)
        XCTAssertNotNil(controller.active)
        await controller.activate(focus, now: start)
        XCTAssertNil(controller.active)
    }

    func testKeepChangesClearsSessionWithoutRevertingPreferences() async throws {
        let fixture = SceneFixture()
        let defaults = try freshDefaults()
        let controller = SceneController(effects: fixture.effects, defaults: defaults)
        let focus = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.focus" })

        await controller.activate(focus)
        fixture.writes.removeAll()
        controller.keepChanges()

        XCTAssertNil(controller.active)
        XCTAssertTrue(fixture.writes.isEmpty)
        XCTAssertEqual(fixture.values[.darkMode], .bool(true))
        XCTAssertNil(defaults.data(forKey: ActiveSceneSession.storageKey))
    }

    func testTemporarySessionConflictBlocksActivationCleanly() async throws {
        let rig = try makeLinkRig()
        let fixture = rig.fixture
        let controller = rig.scenes
        let share = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.share" })
        await rig.controller.startSession(.presentation, until: Date().addingTimeInterval(900))
        fixture.writes.removeAll()
        await controller.activate(share)
        XCTAssertNil(controller.active)
        XCTAssertTrue(fixture.writes.isEmpty)
        XCTAssertEqual(controller.feedback?.message, "End Presentation first.")
        XCTAssertEqual(controller.feedback?.isError, true)
    }

    func testUnavailableHardwareSettingIsSkippedGracefully() async throws {
        let fixture = SceneFixture()
        fixture.unavailable.insert(.trueTone)
        let controller = SceneController(effects: fixture.effects, defaults: try freshDefaults())
        let night = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.night" })

        await controller.activate(night)
        XCTAssertEqual(controller.active?.entries.map(\.key), [.darkMode, .nightShift])
        XCTAssertEqual(fixture.values[.darkMode], .bool(true))
        XCTAssertEqual(fixture.values[.nightShift], .bool(true))
        XCTAssertEqual(fixture.values[.trueTone], .bool(false))

        await controller.restoreActive()
        XCTAssertNil(controller.active)
        XCTAssertEqual(fixture.values[.darkMode], .bool(false))
        XCTAssertEqual(fixture.values[.nightShift], .bool(false))
    }

    func testUnreadableSnapshotFailsClosedBeforeWritingAnything() async throws {
        let fixture = SceneFixture()
        fixture.unreadable.insert(.dockAutohide)
        let controller = SceneController(effects: fixture.effects, defaults: try freshDefaults())
        let share = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.share" })

        await controller.activate(share)
        XCTAssertNil(controller.active)
        XCTAssertTrue(fixture.writes.isEmpty)
        XCTAssertEqual(fixture.powerAcquisitions, 0)
        XCTAssertEqual(controller.feedback?.isError, true)
    }

    func testEverySceneSettingRestoresOrRetainsExactlyTheUnreadableChange() async throws {
        let defaults = try freshDefaults()
        for key in SceneSettingKey.allCases where key != .keepAwake {
            for original in key.choices {
                for target in key.choices {
                    let fixture = SceneFixture()
                    fixture.values[key] = original
                    let controller = SceneController(effects: fixture.effects, defaults: defaults)
                    var scene = ToggleScene.starters[0]
                    scene.rules = [SceneRule(key: key, target: target)]
                    await controller.activate(scene, minutes: 0)
                    XCTAssertEqual(fixture.values[key], target)
                    XCTAssertEqual(fixture.writes.count, original == target ? 0 : 1)
                    fixture.unreadable.insert(key)
                    await controller.restoreActive()
                    let pending = controller.active?.entries.filter(\.needsRetry).map(\.key) ?? []
                    XCTAssertEqual(pending, original == target ? [] : [key])
                    fixture.unreadable.remove(key)
                    let recovery = SceneController(effects: fixture.effects, defaults: defaults)
                    await recovery.recoverScene()
                    XCTAssertEqual(fixture.values[key], original)
                    XCTAssertEqual(fixture.writes.count, original == target ? 0 : 2)
                    XCTAssertNil(recovery.active)
                    XCTAssertNil(defaults.data(forKey: ActiveSceneSession.storageKey))
                }
            }
        }
    }

    func testServiceRetryDoesNotReplayThePreferenceWrite() async throws {
        for key in [SceneSettingKey.dockAutohide, .stageManager, .airDrop] {
            let fixture = SceneFixture()
            var effects = fixture.effects
            effects.reloadService = { service in
                await MainActor.run {
                    fixture.reloads.append(service)
                    return fixture.reloads.count == 2
                }
            }
            let controller = SceneController(effects: effects, defaults: try freshDefaults())
            var scene = ToggleScene.starters[0]
            scene.rules = [SceneRule(key: key, target: try XCTUnwrap(key.choices.first))]
            await controller.activate(scene)
            await controller.restoreActive()
            XCTAssertEqual(controller.active?.needsRetry, true)
            await controller.restoreActive()
            XCTAssertNil(controller.active)
            XCTAssertEqual(fixture.reloads, [key, key])
            XCTAssertEqual(fixture.writes.count, 2)
        }
    }

    func testRecoveryOwnsOnlyAttemptedWritesAtEveryInterruption() async throws {
        for scene in ToggleScene.starters {
            let fixture = SceneFixture()
            let baseline = fixture.values
            let defaults = try freshDefaults()
            fixture.journal = defaults
            let controller = SceneController(effects: fixture.effects, defaults: defaults)
            await controller.activate(scene)
            await controller.restoreActive()
            let keys = scene.systemRules.map(\.key)
            XCTAssertEqual(fixture.checkpoints.count, keys.count * 2)
            for (index, data) in fixture.checkpoints.enumerated() {
                let pending = index < keys.count ? Array(keys.prefix(index + 1)) : Array(keys.dropFirst(index - keys.count))
                let restored = SceneFixture()
                for rule in scene.systemRules { restored.values[rule.key] = rule.target }
                defaults.set(data, forKey: ActiveSceneSession.storageKey)
                let recovery = SceneController(effects: restored.effects, defaults: defaults)
                await recovery.recoverScene()
                XCTAssertEqual(restored.writes.map(\.0), pending, "\(scene.name) write \(index)")
                for rule in scene.systemRules {
                    XCTAssertEqual(restored.values[rule.key], pending.contains(rule.key) ? baseline[rule.key] : rule.target)
                }
            }
        }
    }

    func testApplyDoesNotClaimAnExternalChangeDuringAnEarlierWrite() async throws {
        let fixture = SceneFixture()
        var effects = fixture.effects
        effects.write = { key, value, target, reload in
            if key == .darkMode { await MainActor.run { fixture.values[.mute] = .bool(true) } }
            return await fixture.effects.write(key, value, target, reload)
        }
        let controller = SceneController(effects: effects, defaults: try freshDefaults())
        await controller.activate(try XCTUnwrap(controller.scene(withID: "builtin.focus")))
        XCTAssertNil(controller.active)
        XCTAssertEqual(fixture.writes.map(\.0), [.darkMode, .darkMode])
        XCTAssertEqual(fixture.values[.mute], .bool(true))
    }

    func testFinderReloadFailureSurvivesRelaunchWithoutRewritingAnOverride() async throws {
        let fixture = SceneFixture()
        let defaults = try freshDefaults()
        let controller = SceneController(effects: fixture.effects, defaults: defaults)
        await controller.activate(try XCTUnwrap(controller.scene(withID: "builtin.share")))
        fixture.finderReloadFails = true
        await controller.restoreActive()
        XCTAssertEqual(controller.active?.entries.filter(\.needsRetry).map(\.key), [.hideDesktopIcons])
        XCTAssertEqual(controller.feedback?.canRetry, true)
        fixture.values[.hideDesktopIcons] = .bool(true)
        fixture.finderReloadFails = false
        fixture.writes.removeAll()
        let recovered = SceneController(effects: fixture.effects, defaults: defaults)
        await recovered.recoverScene()
        XCTAssertEqual(fixture.finderReloads, 3)
        XCTAssertTrue(fixture.writes.isEmpty)
        XCTAssertNil(recovered.active)
    }

    func testFailedActivationPreservesAnInterveningAirDropChoice() async throws {
        let fixture = SceneFixture()
        var effects = fixture.effects
        effects.read = { key, _ in
            await MainActor.run {
                if key == .airDrop, fixture.writes.contains(where: { $0.0 == key }) {
                    fixture.values[key] = .string("Everyone")
                }
                return fixture.values[key]
            }
        }
        let controller = SceneController(effects: effects, defaults: try freshDefaults())
        let focus = try XCTUnwrap(controller.scene(withID: "builtin.focus"))
        await controller.activate(focus)
        XCTAssertEqual(fixture.writes.filter { $0.0 == .airDrop }.map { $0.1 }, [.string("Off")])
        XCTAssertNil(controller.active)
        XCTAssertEqual(fixture.values[.darkMode], .bool(false))
    }

    func testRollbackDefersUnreadableSettingsUntilRecovery() async throws {
        let fixture = SceneFixture()
        var effects = fixture.effects
        effects.read = { key, _ in
            if key == .airDrop, await MainActor.run(body: { fixture.writes.contains { $0.0 == key } }) { return nil }
            return await fixture.effects.read(key, nil)
        }
        let defaults = try freshDefaults()
        let controller = SceneController(effects: effects, defaults: defaults)
        await controller.activate(try XCTUnwrap(controller.scene(withID: "builtin.focus")))
        XCTAssertEqual(fixture.writes.filter { $0.0 == .airDrop }.count, 1)
        XCTAssertEqual(controller.active?.needsRetry, true)
        let recovered = SceneController(effects: fixture.effects, defaults: defaults)
        await recovered.recoverScene()
        XCTAssertNil(recovered.active)
        XCTAssertEqual(fixture.values[.airDrop], .string("Contacts Only"))
    }

    func testRestoreChecksEachSettingAfterEarlierWrites() async throws {
        let fixture = SceneFixture()
        var effects = fixture.effects
        effects.write = { key, value, targetID, reload in
            if key == .darkMode, value == .bool(false) {
                await MainActor.run { fixture.values[.airDrop] = .string("Everyone") }
            }
            return await fixture.effects.write(key, value, targetID, reload)
        }
        let controller = SceneController(effects: effects, defaults: try freshDefaults())
        await controller.activate(try XCTUnwrap(controller.scene(withID: "builtin.focus")))
        await controller.restoreActive()
        XCTAssertEqual(fixture.values[.airDrop], .string("Everyone"))
        XCTAssertNil(controller.active)
    }

    func testPartialWriteFailureRollsBackAlreadyChangedSettings() async throws {
        let fixture = SceneFixture()
        fixture.failingWrites.insert(.dockAutohide)
        let controller = SceneController(effects: fixture.effects, defaults: try freshDefaults())
        let share = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.share" })

        await controller.activate(share)
        XCTAssertNil(controller.active)
        XCTAssertEqual(fixture.values[.hideDesktopIcons], .bool(false))
        XCTAssertEqual(fixture.values[.dockAutohide], .bool(false))
        XCTAssertEqual(fixture.values[.airDrop], .string("Contacts Only"))
        XCTAssertEqual(controller.feedback?.isError, true)
        XCTAssertEqual(controller.feedback?.canRetry, false)
    }

    func testFailedRestoreMarksNeedsRetryAndRecoversAfterRelaunch() async throws {
        let fixture = SceneFixture()
        let defaults = try freshDefaults()
        let controller = SceneController(effects: fixture.effects, defaults: defaults)
        let focus = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.focus" })

        await controller.activate(focus)
        fixture.unreadable.insert(.darkMode)
        await controller.restoreActive()

        XCTAssertEqual(controller.active?.needsRetry, true)
        XCTAssertEqual(controller.feedback?.canRetry, true)
        XCTAssertEqual(fixture.values[.mute], .bool(false))
        XCTAssertEqual(fixture.values[.darkMode], .bool(true))

        let relaunched = SceneController(effects: fixture.effects, defaults: defaults)
        fixture.unreadable.remove(.darkMode)
        let powerBefore = fixture.powerAcquisitions
        await relaunched.recoverScene()

        XCTAssertNil(relaunched.active)
        XCTAssertEqual(fixture.values[.darkMode], .bool(false))
        XCTAssertEqual(fixture.powerAcquisitions, powerBefore)
        XCTAssertNil(defaults.data(forKey: ActiveSceneSession.storageKey))
    }

    func testRetryRestoreOnlyRewritesRemainingFailedSetting() async throws {
        let fixture = SceneFixture()
        let controller = SceneController(effects: fixture.effects, defaults: try freshDefaults())
        let focus = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.focus" })

        await controller.activate(focus)
        fixture.writes.removeAll()
        fixture.failingWrites.insert(.darkMode)
        await controller.restoreActive()

        XCTAssertEqual(controller.active?.needsRetry, true)
        XCTAssertEqual(fixture.values[.mute], .bool(false))
        XCTAssertEqual(fixture.values[.airDrop], .string("Contacts Only"))
        XCTAssertEqual(fixture.values[.darkMode], .bool(true))

        fixture.writes.removeAll()
        fixture.failingWrites.remove(.darkMode)
        await controller.restoreActive()

        XCTAssertNil(controller.active)
        XCTAssertEqual(fixture.writes.map(\.0), [.darkMode])
        XCTAssertEqual(fixture.values[.darkMode], .bool(false))
    }

    func testFailedRollbackKeepsRetryStateWhenRestoreCannotVerify() async throws {
        let fixture = SceneFixture()
        let defaults = try freshDefaults()
        let controller = SceneController(effects: fixture.effects, defaults: defaults)
        let focus = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.focus" })

        fixture.failingWrites.insert(.mute)
        await controller.activate(focus)
        XCTAssertNil(controller.active)
        XCTAssertEqual(fixture.values[.darkMode], .bool(false))

        let badRollback = ToggleScene(
            id: "custom.rollback",
            name: "Rollback",
            symbol: "sparkles",
            tint: .indigo,
            defaultMinutes: 30,
            rules: [
                SceneRule(key: .darkMode, target: .bool(true)),
                SceneRule(key: .mute, target: .bool(true)),
            ]
        )
        fixture.failingWrites = [.mute]
        let customEffects = SceneEffects(
            isAvailable: fixture.effects.isAvailable,
            read: { key in
                let count = await MainActor.run { fixture.writes.count }
                if key == .darkMode, count >= 2 { return nil }
                return await fixture.effects.read(key, nil)
            },
            write: { key, value, reload in
                await fixture.effects.write(key, value, nil, reload)
            },
            reloadFinder: fixture.effects.reloadFinder,
            power: fixture.effects.power
        )
        let sticky = SceneController(effects: customEffects, defaults: defaults)
        fixture.writes.removeAll()
        await sticky.activate(badRollback)
        XCTAssertEqual(sticky.active?.needsRetry, true)
        XCTAssertEqual(sticky.feedback?.canRetry, true)
        XCTAssertNotNil(defaults.data(forKey: ActiveSceneSession.storageKey))
    }

    func testSwitchingSceneAbortsIfPreviousSceneCannotRestore() async throws {
        let fixture = SceneFixture()
        let controller = SceneController(effects: fixture.effects, defaults: try freshDefaults())
        let focus = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.focus" })
        let share = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.share" })

        await controller.activate(focus)
        fixture.unreadable.insert(.darkMode)
        await controller.activate(share)

        XCTAssertEqual(controller.active?.sceneID, "builtin.focus")
        XCTAssertEqual(controller.active?.needsRetry, true)
        XCTAssertEqual(fixture.values[.hideDesktopIcons], .bool(false))
        XCTAssertEqual(fixture.values[.dockAutohide], .bool(false))
    }

    func testManualOverrideDuringCrashIsPreservedOnRecovery() async throws {
        let fixture = SceneFixture()
        let defaults = try freshDefaults()
        let controller = SceneController(effects: fixture.effects, defaults: defaults)
        let focus = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.focus" })

        await controller.activate(focus)
        fixture.values[.darkMode] = .bool(false)
        fixture.writes.removeAll()

        let relaunched = SceneController(effects: fixture.effects, defaults: defaults)
        await relaunched.recoverScene()

        XCTAssertNil(relaunched.active)
        XCTAssertEqual(fixture.values[.darkMode], .bool(false))
        XCTAssertEqual(fixture.values[.mute], .bool(false))
        XCTAssertEqual(fixture.values[.airDrop], .string("Contacts Only"))
        XCTAssertFalse(fixture.writes.map(\.0).contains(.darkMode))
    }

    func testActiveSceneBlocksOverlappingTemporaryTimersInBothDirections() async throws {
        let fixture = SceneFixture()
        let controller = SceneController(effects: fixture.effects, defaults: try freshDefaults())
        let share = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.share" })
        let focus = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.focus" })

        await controller.activate(share)
        XCTAssertEqual(controller.temporaryTimerConflict(for: .presentation), "End Share first.")
        XCTAssertEqual(controller.temporaryTimerConflict(for: .hideDesktopIcons), "End Share first.")
        XCTAssertNil(controller.temporaryTimerConflict(for: .darkMode))
        XCTAssertNil(controller.temporaryTimerConflict(for: .hiddenFiles))

        await controller.activate(focus)
        XCTAssertEqual(controller.temporaryTimerConflict(for: .darkMode), "End Focus first.")
        XCTAssertNil(controller.temporaryTimerConflict(for: .presentation))

        await controller.restoreActive()
        XCTAssertNil(controller.temporaryTimerConflict(for: .darkMode))
    }

    func testConcurrentActivationIsIgnoredWhileBusy() async throws {
        let fixture = SceneFixture()
        fixture.writeDelay = 30_000_000
        let controller = SceneController(effects: fixture.effects, defaults: try freshDefaults())
        let focus = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.focus" })
        let share = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.share" })

        let first = Task { await controller.activate(focus) }
        try await Task.sleep(nanoseconds: 5_000_000)
        XCTAssertTrue(controller.isBusy)
        await controller.activate(share)
        await first.value

        XCTAssertEqual(controller.active?.sceneID, "builtin.focus")
        XCTAssertEqual(fixture.values[.hideDesktopIcons], .bool(false))
    }

    func testFinishForTerminationRestoresInFlightScene() async throws {
        let fixture = SceneFixture()
        fixture.writeDelay = 20_000_000
        let controller = SceneController(effects: fixture.effects, defaults: try freshDefaults())
        let focus = try XCTUnwrap(controller.scenes.first { $0.id == "builtin.focus" })

        let startTask = Task { await controller.activate(focus) }
        try await Task.sleep(nanoseconds: 10_000_000)
        await controller.finishForTermination()
        await startTask.value

        XCTAssertNil(controller.active)
        XCTAssertEqual(fixture.values[.darkMode], .bool(false))
        XCTAssertEqual(fixture.values[.mute], .bool(false))
        XCTAssertEqual(fixture.values[.airDrop], .string("Contacts Only"))
    }

    func testSceneCRUDPersistsAndProtectsActiveScene() async throws {
        let fixture = SceneFixture()
        let defaults = try freshDefaults()
        let controller = SceneController(effects: fixture.effects, defaults: defaults)
        let custom = ToggleScene(
            id: "custom.call",
            name: "Call",
            symbol: "video.fill",
            tint: .blue,
            defaultMinutes: 30,
            rules: [SceneRule(key: .mute, target: .bool(false)), SceneRule(key: .keepAwake, target: .bool(true))]
        )

        controller.saveScene(custom)
        XCTAssertEqual(controller.scenes.last?.name, "Call")
        controller.moveScene(id: "custom.call", by: -1)
        XCTAssertEqual(controller.scenes[2].id, "custom.call")

        let reloaded = SceneController(effects: fixture.effects, defaults: defaults)
        XCTAssertEqual(reloaded.scenes.map(\.id), controller.scenes.map(\.id))

        await reloaded.activate(custom)
        reloaded.deleteScene(id: "custom.call")
        XCTAssertNotNil(reloaded.scene(withID: "custom.call"))
        reloaded.restoreDefaultScenes()
        XCTAssertEqual(reloaded.scenes.count, 4)

        await reloaded.restoreActive()
        reloaded.deleteScene(id: "custom.call")
        XCTAssertNil(reloaded.scene(withID: "custom.call"))
        reloaded.restoreDefaultScenes()
        XCTAssertEqual(reloaded.scenes.map(\.id), ToggleScene.starters.map(\.id))
    }

    // MARK: - Links

    private struct LinkRig {
        let fixture: SceneFixture
        let scenes: SceneController
        let controller: SystemController
        let runner: LinkRunner

        @MainActor
        func run(_ text: String) async throws {
            await runner.run(try XCTUnwrap(URL(string: text)))
            XCTAssertTrue(controller.busyActions.isEmpty)
        }
    }

    /// Links and scenes read and write one shared fake system.
    private func makeLinkRig() throws -> LinkRig {
        let fixture = SceneFixture()
        let defaults = try freshDefaults()
        defaults.set(true, forKey: LinkRunner.enabledKey)
        let settings: [ToggleID: SceneSettingKey] = [
            .darkMode: .darkMode, .hiddenFiles: .hiddenFiles, .hideDesktopIcons: .hideDesktopIcons,
        ]
        let shared = fixture.effects
        let controller = SystemController(
            sessionEffects: SessionEffects(
                read: { id in
                    guard let key = settings[id] else { return nil }
                    return await shared.read(key, nil)?.boolValue
                },
                write: { id, value in
                    guard let key = settings[id] else { return false }
                    return await shared.write(key, .bool(value), nil, true)
                },
                power: { PowerAssertion(types: []) }
            ),
            sessionDefaults: defaults,
            energy: EnergyMonitor(source: .inert, defaults: defaults)
        )
        let scenes = SceneController(system: controller, effects: fixture.effects, defaults: defaults)
        func isOn(_ key: SceneSettingKey) -> @Sendable () -> Bool {
            { DispatchQueue.main.sync { MainActor.assumeIsolated { fixture.values[key] == .bool(true) } } }
        }
        let dark = isOn(.darkMode), hiddenFiles = isOn(.hiddenFiles), noIcons = isOn(.hideDesktopIcons)
        let runner = LinkRunner(controller: controller, scenes: scenes, defaults: defaults, probes: [
            RefreshProbe(key: "darkMode") { .darkMode(dark()) },
            RefreshProbe(key: "hiddenFiles") { .hiddenFiles(hiddenFiles()) },
            RefreshProbe(key: "desktopIcons") { .desktopIconsVisible(!noIcons()) },
        ])
        return LinkRig(fixture: fixture, scenes: scenes, controller: controller, runner: runner)
    }

    func testActivationChecksLiveTimersEvenIfPanelWasRenderedEarlier() async throws {
        let rig = try makeLinkRig()
        let focus = try XCTUnwrap(rig.scenes.scene(withID: "builtin.focus"))
        await rig.controller.startSession(.darkMode, until: Date().addingTimeInterval(900))
        await rig.scenes.activate(focus)
        XCTAssertNil(rig.scenes.active)
        XCTAssertEqual(rig.fixture.writes.map(\.0), [.darkMode])
        await rig.controller.finishSessions()
    }

    func testSceneCannotOverlapAnInFlightSiblingAction() async throws {
        let rig = try makeLinkRig()
        let share = try XCTUnwrap(rig.scenes.scene(withID: "builtin.share"))
        XCTAssertTrue(rig.controller.beginAction("hiddenFiles"))
        await rig.scenes.activate(share)
        XCTAssertNil(rig.scenes.active)
        XCTAssertTrue(rig.fixture.writes.isEmpty)
        rig.controller.finishAction("hiddenFiles", success: true, successMessage: "", failureMessage: "")
    }

    func testEverySceneWriteHoldsAllConflictingServicesAndLeavesOtherActionsAlone() async throws {
        let rig = try makeLinkRig()
        let system = rig.controller
        let fixture = rig.fixture
        var effects = fixture.effects
        effects.write = { key, value, targetID, reload in
            await MainActor.run {
                XCTAssertFalse(system.beginAction("darkMode"))
                XCTAssertFalse(system.beginAction("micMute"))
                XCTAssertFalse(system.beginAction("wifi"))
                XCTAssertTrue(system.canPerform(.hiddenFiles))
            }
            return await fixture.effects.write(key, value, targetID, reload)
        }
        let scenes = SceneController(system: system, effects: effects, defaults: try freshDefaults())
        XCTAssertTrue(system.beginAction("dock"))
        await scenes.activate(try XCTUnwrap(scenes.scene(withID: "builtin.focus")))
        XCTAssertEqual(system.busyActions, ["dock"])
        await scenes.restoreActive()
        XCTAssertEqual(fixture.writes.count, 6)
        XCTAssertEqual(system.busyActions, ["dock"])
        system.finishAction("dock", success: true, successMessage: "", failureMessage: "")
    }

    func testDeferredPanelTimerChecksLiveSceneAtExecution() async throws {
        let rig = try makeLinkRig()
        let focus = try XCTUnwrap(rig.scenes.scene(withID: "builtin.focus"))
        await rig.scenes.activate(focus)
        rig.controller.darkMode = true
        await rig.controller.startSession(.darkMode, until: Date().addingTimeInterval(900))
        XCTAssertTrue(rig.controller.temporary.isEmpty)
        XCTAssertEqual(rig.fixture.values[.darkMode], .bool(true))
        await rig.scenes.restoreActive()
    }

    func testLinkWaitsUntilASceneFinishesApplyingOrRestoring() async throws {
        let rig = try makeLinkRig()
        rig.fixture.writeDelay = 40_000_000
        let focus = try XCTUnwrap(rig.scenes.scene(withID: "builtin.focus"))

        let applying = Task { await rig.scenes.activate(focus) }
        while !rig.scenes.isBusy { await Task.yield() }
        try await rig.run("toggle://dark-mode/on")
        await applying.value
        XCTAssertEqual(rig.fixture.writes.filter { $0.0 == .darkMode }.count, 1)
        XCTAssertEqual(rig.fixture.values[.darkMode], .bool(true))

        let restoring = Task { await rig.scenes.restoreActive() }
        while !rig.scenes.isBusy { await Task.yield() }
        try await rig.run("toggle://dark-mode/on")
        await restoring.value
        XCTAssertNil(rig.scenes.active)
        XCTAssertEqual(rig.fixture.values[.darkMode], .bool(true), "the link asked for Dark Mode after the scene ended")
        XCTAssertTrue(rig.controller.failures.isEmpty)
    }

    func testLinkDuringAnActiveSceneCountsAsAManualOverride() async throws {
        let rig = try makeLinkRig()
        let focus = try XCTUnwrap(rig.scenes.scene(withID: "builtin.focus"))
        await rig.scenes.activate(focus)
        try await rig.run("toggle://dark-mode/off")
        XCTAssertEqual(rig.fixture.values[.darkMode], .bool(false))
        XCTAssertNotNil(rig.scenes.active)

        let before = rig.fixture.writes.count
        await rig.scenes.restoreActive()
        XCTAssertNil(rig.scenes.active)
        XCTAssertFalse(rig.fixture.writes.dropFirst(before).contains { $0.0 == .darkMode })
        XCTAssertEqual(rig.fixture.values[.mute], .bool(false))
        XCTAssertEqual(rig.fixture.values[.airDrop], .string("Contacts Only"))
    }

    func testTimedLinkCannotStartATimerOnASettingASceneHolds() async throws {
        let rig = try makeLinkRig()
        defer { rig.controller.setKeepAwake(false) }
        for (sceneID, link, id) in [
            ("builtin.focus", "toggle://dark-mode/off?minutes=30", ToggleID.darkMode),
            ("builtin.share", "toggle://presentation/on?minutes=30", .presentation),
        ] {
            let scene = try XCTUnwrap(rig.scenes.scene(withID: sceneID))
            await rig.scenes.activate(scene, minutes: 60)
            let end = rig.scenes.active?.end
            let writes = rig.fixture.writes.count
            try await rig.run(link)
            XCTAssertEqual(rig.controller.failures.last?.message, "End \(scene.name) first.")
            XCTAssertEqual(rig.controller.failures.last?.control, id)
            XCTAssertTrue(rig.controller.temporary.isEmpty)
            XCTAssertEqual(rig.fixture.writes.count, writes)

            try await rig.run("toggle://keep-awake/on?minutes=5")
            XCTAssertNotNil(rig.controller.keepAwakeUntil)
            XCTAssertEqual(rig.scenes.active?.end, end)
            await rig.scenes.restoreActive()
            XCTAssertTrue(rig.controller.keepAwake)
        }

        try await rig.run("toggle://dark-mode/on?minutes=30")
        XCTAssertNotNil(rig.controller.temporary[.darkMode])
        let focus = try XCTUnwrap(rig.scenes.scene(withID: "builtin.focus"))
        await rig.scenes.activate(focus)
        XCTAssertNil(rig.scenes.active)
        XCTAssertEqual(rig.scenes.feedback?.message, "End Dark Mode timer first.")
    }

    func testNoLinkReachesAScene() throws {
        for text in [
            "toggle://scene", "toggle://scenes", "toggle://scenes/focus", "toggle://scene/focus/on",
            "toggle://share", "toggle://focus/on", "toggle://night?minutes=30", "toggle://builtin.focus",
        ] {
            XCTAssertNil(ToggleLink(url: try XCTUnwrap(URL(string: text))), text)
        }
        for scene in ToggleScene.starters {
            XCTAssertNil(ToggleID.linked(scene.name))
            XCTAssertNil(ToggleID.linked(scene.id))
        }
    }

    func testPreferenceBoolParserHandlesMissingTypesAndInvalidText() {
        XCTAssertEqual(SystemParsing.boolPreference(nil, defaultValue: true), true)
        XCTAssertEqual(SystemParsing.boolPreference(nil, defaultValue: false), false)
        XCTAssertEqual(SystemParsing.boolPreference(true, defaultValue: false), true)
        XCTAssertEqual(SystemParsing.boolPreference(NSNumber(value: 0), defaultValue: true), false)
        XCTAssertEqual(SystemParsing.boolPreference("YES", defaultValue: false), true)
        XCTAssertEqual(SystemParsing.boolPreference("0", defaultValue: true), false)
        XCTAssertNil(SystemParsing.boolPreference("maybe", defaultValue: false))
    }

    // MARK: - Per-device mute & availability

    private final class SimulatedSceneAudio: @unchecked Sendable {
        private let lock = NSLock()
        private var currentUID: String?
        private var states: [String: AudioMuteState]
        private var partialDevices: Set<String> = []
        private var recordedWrites: [(uid: String, muted: Bool)] = []

        init(defaultUID: String?, states: [String: AudioMuteState]) {
            self.currentUID = defaultUID
            self.states = states
        }

        var access: SceneAudioAccess {
            SceneAudioAccess(
                currentDeviceUID: { self.withLock { self.currentUID } },
                muteState: { uid in self.withLock { self.states[uid] ?? .unavailable } },
                setMuted: { muted, uid in
                    self.withLock {
                        self.recordedWrites.append((uid, muted))
                        guard let current = self.states[uid], current.supported else { return .notAttempted }
                        if self.partialDevices.contains(uid) {
                            self.states[uid] = .mixed
                            return .partial
                        }
                        self.states[uid] = muted ? .allMuted : .allUnmuted
                        return .complete
                    }
                }
            )
        }

        var writes: [(uid: String, muted: Bool)] {
            withLock { recordedWrites }
        }

        func state(for uid: String) -> AudioMuteState? {
            withLock { states[uid] }
        }

        func setDefault(_ uid: String?) {
            withLock { currentUID = uid }
        }

        func setState(_ state: AudioMuteState?, for uid: String) {
            withLock {
                if let state {
                    states[uid] = state
                } else {
                    states.removeValue(forKey: uid)
                }
            }
        }

        func setPartial(_ uid: String, enabled: Bool) {
            withLock {
                if enabled { partialDevices.insert(uid) } else { partialDevices.remove(uid) }
            }
        }

        func clearWrites() {
            withLock { recordedWrites.removeAll() }
        }

        private func withLock<T>(_ body: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }
    }

    private func makeAudioSceneEffects(fixture: SceneFixture, audio: SimulatedSceneAudio) -> SceneEffects {
        let base = fixture.effects
        let access = audio.access
        return SceneEffects(
            isAvailable: base.isAvailable,
            snapshot: { key in
                if key == .mute {
                    return await LiveSceneBridge.snapshot(.mute, audio: access)
                }
                return await base.snapshot(key)
            },
            read: { key, targetID in
                if key == .mute {
                    return await LiveSceneBridge.read(.mute, targetID: targetID, audio: access)
                }
                return await base.read(key, targetID)
            },
            write: { key, value, targetID, reload in
                if key == .mute {
                    return await LiveSceneBridge.write(.mute, value: value, targetID: targetID, reload: reload, audio: access)
                }
                return await base.write(key, value, targetID, reload)
            },
            reloadFinder: base.reloadFinder,
            power: base.power
        )
    }

    func testFocusSkipsMuteOnOutputWithoutMuteControl() async throws {
        let fixture = SceneFixture()
        let audio = SimulatedSceneAudio(defaultUID: "hdmi-display", states: ["hdmi-display": .unavailable])
        let controller = SceneController(
            effects: makeAudioSceneEffects(fixture: fixture, audio: audio),
            defaults: try freshDefaults()
        )
        let focus = try XCTUnwrap(controller.scene(withID: "builtin.focus"))

        await controller.activate(focus)
        XCTAssertEqual(controller.active?.sceneID, "builtin.focus")
        XCTAssertEqual(controller.active?.entries.map(\.key), [.darkMode, .airDrop])
        XCTAssertEqual(fixture.values[.darkMode], .bool(true))
        XCTAssertEqual(fixture.values[.airDrop], .string("Off"))
        XCTAssertTrue(audio.writes.isEmpty)
        XCTAssertEqual(controller.feedback?.isError, false)

        await controller.restoreActive()
        XCTAssertNil(controller.active)
        XCTAssertEqual(fixture.values[.darkMode], .bool(false))
        XCTAssertEqual(fixture.values[.airDrop], .string("Contacts Only"))
        XCTAssertTrue(audio.writes.isEmpty)
    }

    func testMuteRestoreTargetsSnapshottedDeviceAfterDefaultOutputChanges() async throws {
        let fixture = SceneFixture()
        let audio = SimulatedSceneAudio(
            defaultUID: "speakers",
            states: ["speakers": .allUnmuted, "headphones": .allUnmuted]
        )
        let controller = SceneController(
            effects: makeAudioSceneEffects(fixture: fixture, audio: audio),
            defaults: try freshDefaults()
        )
        let focus = try XCTUnwrap(controller.scene(withID: "builtin.focus"))

        await controller.activate(focus)
        XCTAssertEqual(audio.state(for: "speakers"), .allMuted)
        XCTAssertEqual(audio.state(for: "headphones"), .allUnmuted)
        XCTAssertEqual(controller.active?.entries.first { $0.key == .mute }?.targetID, "speakers")

        audio.setDefault("headphones")
        audio.clearWrites()

        await controller.restoreActive()
        XCTAssertNil(controller.active)
        XCTAssertEqual(audio.state(for: "speakers"), .allUnmuted)
        XCTAssertEqual(audio.state(for: "headphones"), .allUnmuted)
        XCTAssertEqual(audio.writes.map(\.uid), ["speakers"])

        audio.setDefault("speakers")
        audio.setState(.allMuted, for: "headphones")
        audio.clearWrites()

        await controller.activate(focus)
        XCTAssertEqual(audio.state(for: "speakers"), .allMuted)
        XCTAssertEqual(audio.state(for: "headphones"), .allMuted)

        audio.setDefault("headphones")
        audio.clearWrites()

        await controller.restoreActive()
        XCTAssertNil(controller.active)
        XCTAssertEqual(audio.state(for: "speakers"), .allUnmuted)
        XCTAssertEqual(audio.state(for: "headphones"), .allMuted)
        XCTAssertEqual(audio.writes.map(\.uid), ["speakers"])
    }

    func testMuteRestoreAcrossDisconnectAndCrashRecoveryNeverTouchesNewDefault() async throws {
        let fixture = SceneFixture()
        let defaults = try freshDefaults()
        let audio = SimulatedSceneAudio(
            defaultUID: "usb-headphones",
            states: ["usb-headphones": .allUnmuted, "speakers": .allMuted]
        )
        let effects = makeAudioSceneEffects(fixture: fixture, audio: audio)
        let controller = SceneController(effects: effects, defaults: defaults)
        let focus = try XCTUnwrap(controller.scene(withID: "builtin.focus"))

        await controller.activate(focus)
        XCTAssertEqual(audio.state(for: "usb-headphones"), .allMuted)

        audio.setState(nil, for: "usb-headphones")
        audio.setDefault("speakers")
        audio.clearWrites()

        await controller.restoreActive()
        XCTAssertEqual(controller.active?.needsRetry, true)
        XCTAssertEqual(controller.feedback?.canRetry, true)
        XCTAssertEqual(audio.state(for: "speakers"), .allMuted)
        XCTAssertTrue(audio.writes.isEmpty)

        audio.setState(.allMuted, for: "usb-headphones")
        let relaunched = SceneController(effects: effects, defaults: defaults)
        await relaunched.recoverScene()

        XCTAssertNil(relaunched.active)
        XCTAssertEqual(audio.state(for: "usb-headphones"), .allUnmuted)
        XCTAssertEqual(audio.state(for: "speakers"), .allMuted)
        XCTAssertEqual(audio.writes.map(\.uid), ["usb-headphones"])
    }

    func testPartialMuteWriteRollsBackAndLegacySessionWithoutDeviceUIDNeverMutatesDefault() async throws {
        let fixture = SceneFixture()
        let defaults = try freshDefaults()
        let audio = SimulatedSceneAudio(
            defaultUID: "speakers",
            states: ["speakers": .allUnmuted]
        )
        audio.setPartial("speakers", enabled: true)
        let effects = makeAudioSceneEffects(fixture: fixture, audio: audio)
        let controller = SceneController(effects: effects, defaults: defaults)
        let focus = try XCTUnwrap(controller.scene(withID: "builtin.focus"))

        await controller.activate(focus)
        XCTAssertEqual(controller.active?.needsRetry, true)
        XCTAssertEqual(fixture.values[.darkMode], .bool(false))
        XCTAssertEqual(fixture.values[.airDrop], .string("Contacts Only"))

        audio.setPartial("speakers", enabled: false)
        audio.setState(.allMuted, for: "speakers")
        audio.clearWrites()

        let legacySession = ActiveSceneSession(
            sceneID: "builtin.focus",
            sceneName: "Focus",
            symbol: "moon.stars.fill",
            tint: .purple,
            entries: [
                SceneSnapshotEntry(key: .mute, original: .bool(false), applied: .bool(true), targetID: nil),
            ],
            holdKeepAwake: false,
            end: nil
        )
        defaults.set(try JSONEncoder().encode(legacySession), forKey: ActiveSceneSession.storageKey)

        let recovered = SceneController(effects: effects, defaults: defaults)
        await recovered.recoverScene()
        XCTAssertEqual(recovered.active?.needsRetry, true)
        XCTAssertEqual(audio.state(for: "speakers"), .allMuted)
        XCTAssertTrue(audio.writes.isEmpty)
    }

    func testSceneViewsRenderInLightAndDarkWithoutShadows() async throws {
        _ = NSApplication.shared
        let fixture = SceneFixture()
        let scenes = SceneController(effects: fixture.effects, defaults: try freshDefaults())
        let controller = SystemController()
        let panel = TogglePanelModel(defaults: try freshDefaults())
        let focus = try XCTUnwrap(scenes.scenes.first { $0.id == "builtin.focus" })

        for scheme in [ColorScheme.light, ColorScheme.dark] {
            try assertRendersCleanly(
                ContentView(controller: controller, panel: panel, scenes: scenes, isInteractive: false)
                    .environment(\.colorScheme, scheme),
                size: NSSize(width: ContentView.width, height: 600)
            )
            try assertRendersCleanly(
                SceneDrawerView(scenes: scenes, onBack: {}, onNew: {}, onEdit: { _ in })
                    .padding(12)
                    .frame(width: ContentView.width)
                    .environment(\.colorScheme, scheme),
                size: NSSize(width: ContentView.width, height: 420)
            )
            try assertRendersCleanly(
                SceneEditorView(
                    scenes: scenes,
                    draft: SceneEditorDraft(scene: focus),
                    onCancel: {},
                    onSave: { _ in },
                    onDelete: { _ in }
                )
                .padding(12)
                .frame(width: ContentView.width)
                .environment(\.colorScheme, scheme),
                size: NSSize(width: ContentView.width, height: 500)
            )
        }

        await scenes.activate(focus)
        let active = try XCTUnwrap(scenes.active)
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            try assertRendersCleanly(
                ContentView(controller: controller, panel: panel, scenes: scenes, isInteractive: false)
                    .environment(\.colorScheme, scheme),
                size: NSSize(width: ContentView.width, height: 600)
            )
            try assertRendersCleanly(
                SceneStrip(
                    scenes: scenes,
                    isInteractive: false,
                    onOpenDrawer: {},
                    onOpenActiveOptions: {},
                    onEditScene: { _ in },
                    onNewScene: {}
                )
                .padding(12)
                .frame(width: ContentView.width)
                .background(.regularMaterial)
                .environment(\.colorScheme, scheme),
                size: NSSize(width: ContentView.width, height: 50)
            )
            try assertRendersCleanly(
                ActiveSceneOptionsView(scenes: scenes, active: active, onBack: {}, onEdit: { _ in })
                    .padding(12)
                    .frame(width: ContentView.width)
                    .background(.regularMaterial)
                    .environment(\.colorScheme, scheme),
                size: NSSize(width: ContentView.width, height: 340)
            )
        }
        await scenes.restoreActive()
    }

    private func assertRendersCleanly<V: View>(_ view: V, size: NSSize) throws {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        host.displayIfNeeded()
        if let root = window.contentView {
            assertNoShadow(root)
        }
        host.removeFromSuperview()
    }

    private func assertNoShadow(_ view: NSView) {
        if let layer = view.layer {
            XCTAssertEqual(layer.shadowOpacity, 0, "\(type(of: view))")
        }
        for child in view.subviews {
            assertNoShadow(child)
        }
    }
}
