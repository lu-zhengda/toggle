import AppKit
import XCTest
@testable import Toggle

/// Stands in for the system: the settings a link may change, read by both the
/// session effects and the on-demand probes.
private final class LinkSystem: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [ToggleID: Bool] = [:]
    private var log: [String] = []
    private var readable = true
    let writeDelay: UInt64

    init(writeDelay: UInt64 = 0) {
        self.writeDelay = writeDelay
    }

    subscript(id: ToggleID) -> Bool {
        get { lock.withLock { values[id, default: false] } }
        set { lock.withLock { values[id] = newValue } }
    }

    var writes: [String] { lock.withLock { log } }

    func setReadable(_ value: Bool) {
        lock.withLock { readable = value }
    }

    private func record(_ id: ToggleID, _ value: Bool) {
        lock.withLock {
            log.append("\(id.rawValue)=\(value)")
            values[id] = value
        }
    }

    var effects: SessionEffects {
        SessionEffects(
            read: { id in self[id] },
            write: { id, value in
                if self.writeDelay > 0 { try? await Task.sleep(nanoseconds: self.writeDelay) }
                self.record(id, value)
                return true
            },
            power: { PowerAssertion(types: []) }
        )
    }

    var probes: [RefreshProbe] {
        [
            RefreshProbe(key: "darkMode") {
                self.lock.withLock { self.readable } ? .darkMode(self[.darkMode]) : .unreadable
            },
            RefreshProbe(key: "hiddenFiles") { .hiddenFiles(self[.hiddenFiles]) },
            RefreshProbe(key: "desktopIcons") { .desktopIconsVisible(!self[.hideDesktopIcons]) },
            RefreshProbe(key: "wifi") { .wifi(isOn: true, available: false, networkName: nil) },
        ]
    }
}

final class ToggleLinkTests: XCTestCase {
    private func link(_ text: String) throws -> ToggleLink? {
        ToggleLink(url: try XCTUnwrap(URL(string: text)))
    }

    func testGrammarAcceptsEveryDocumentedForm() throws {
        XCTAssertEqual(try link("toggle://dark-mode"), ToggleLink(id: .darkMode))
        XCTAssertEqual(try link("toggle://dark-mode/toggle"), ToggleLink(id: .darkMode))
        XCTAssertEqual(try link("toggle://dark-mode/on"), ToggleLink(id: .darkMode, target: .set(true)))
        XCTAssertEqual(try link("TOGGLE://Dark_Mode/OFF"), ToggleLink(id: .darkMode, target: .set(false)))
        XCTAssertEqual(try link("toggle:wi-fi/off"), ToggleLink(id: .wifi, target: .set(false)))
        XCTAssertEqual(try link("toggle:///wifi/on/"), ToggleLink(id: .wifi, target: .set(true)))
        XCTAssertEqual(
            try link("toggle://keep-awake/on?minutes=90"),
            ToggleLink(id: .keepAwake, target: .set(true), minutes: 90)
        )
        XCTAssertEqual(
            try link("toggle://desktop-icons/off?minutes=30"),
            ToggleLink(id: .hideDesktopIcons, target: .set(false), minutes: 30)
        )
        XCTAssertEqual(
            try link("toggle://presentation/on?minutes=45"),
            ToggleLink(id: .presentation, target: .set(true), minutes: 45)
        )
        XCTAssertEqual(try link("toggle://presentation/off"), ToggleLink(id: .presentation, target: .set(false)))
        XCTAssertEqual(try link("toggle://airdrop/everyone"), ToggleLink(id: .airDrop, target: .airDrop("Everyone")))
        XCTAssertEqual(
            try link("toggle://airdrop/contacts"),
            ToggleLink(id: .airDrop, target: .airDrop("Contacts Only"))
        )
        XCTAssertEqual(try link("toggle://lock-screen"), ToggleLink(id: .lockScreen))
        XCTAssertNotNil(try link("toggle://keep-awake/on?minutes=1440"))
    }

    func testGrammarRejectsWhatItDoesNotName() throws {
        let rejected = [
            "https://dark-mode/on",
            "toggle://",
            "toggle://dark",
            "toggle://dark-mode/dim",
            "toggle://dark-mode/on/extra",
            "toggle://dark-mode/on#later",
            "toggle://dark-mode:80/on",
            "toggle://dark-mode/on?minute=30",
            "toggle://dark-mode/on?minutes=30&minutes=60",
            "toggle://dark-mode/on?minutes=",
            "toggle://dark-mode/on?minutes=-5",
            "toggle://dark-mode/on?minutes=1.5",
            "toggle://dark-mode?minutes=30",
            "toggle://keep-awake/on?minutes=0",
            "toggle://keep-awake/on?minutes=1441",
            "toggle://keep-awake/on?minutes=99999999999999999999",
            "toggle://keep-awake/off?minutes=30",
            "toggle://wifi/on?minutes=30",
            "toggle://wifi/everyone",
            "toggle://airdrop/everyone?minutes=5",
            "toggle://presentation",
            "toggle://presentation/on",
            "toggle://presentation/off?minutes=5",
            "toggle://lock-screen/on",
            "toggle://empty-trash/off",
            "toggle://do-not-disturb/on",
            "toggle://energy",
            "toggle://battery",
            "toggle://pause",
            "toggle://quit",
        ]
        for id in ToggleID.allCases where id.isMomentary || id == .doNotDisturb {
            XCTAssertNil(try link("toggle://\(id.slug)/toggle"))
            XCTAssertNotNil(try link("toggle://\(id.slug)"))
        }
        for text in rejected {
            XCTAssertNil(try link(text), text)
        }
    }

    func testEveryControlHasOneAddressAndEveryOfferedLinkParsesBack() throws {
        XCTAssertEqual(Set(ToggleID.allCases.map(\.slug)).count, ToggleID.allCases.count)
        for id in ToggleID.allCases {
            XCTAssertEqual(ToggleID.linked(id.slug), id)
            XCTAssertNil(id.slug.rangeOfCharacter(from: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz-").inverted))
            let choices = LinkChoice.choices(for: id)
            XCTAssertFalse(choices.isEmpty, id.slug)
            XCTAssertEqual(Set(choices.map(\.id)).count, choices.count)
            for choice in choices {
                XCTAssertEqual(try link(choice.link.url), choice.link, choice.link.url)
            }
        }
        XCTAssertEqual(LinkChoice.choices(for: .lockScreen).map(\.link.url), ["toggle://lock-screen"])
        XCTAssertEqual(
            LinkChoice.choices(for: .keepAwake).map(\.link.url),
            ["toggle://keep-awake", "toggle://keep-awake/on", "toggle://keep-awake/on?minutes=60", "toggle://keep-awake/off"]
        )
        XCTAssertEqual(
            LinkChoice.choices(for: .airDrop).map(\.title), ["Toggle", "Contacts Only", "Everyone", "Off"]
        )
        XCTAssertEqual(LinkChoice.choices(for: .hiddenFiles).map(\.title), ["Toggle", "Show", "Hide"])
        XCTAssertEqual(
            LinkChoice.choices(for: .presentation).map(\.link.url),
            ["toggle://presentation/on?minutes=60", "toggle://presentation/off"]
        )
    }

    func testPlanOnlyActsWhenTheSystemDiffersFromTheLink() throws {
        func plan(_ text: String, isOn: Bool? = nil, airDrop: String = "Off", timed: Bool = false) throws -> LinkStep {
            LinkStep.plan(try XCTUnwrap(try link(text)), isOn: isOn, airDropMode: airDrop, timed: timed)
        }
        XCTAssertEqual(try plan("toggle://wifi", isOn: true), .press)
        XCTAssertEqual(try plan("toggle://wifi/on", isOn: true), .none)
        XCTAssertEqual(try plan("toggle://wifi/on", isOn: false), .press)
        XCTAssertEqual(try plan("toggle://wifi/off", isOn: false), .none)
        XCTAssertEqual(try plan("toggle://wifi/off", isOn: true), .press)

        XCTAssertEqual(try plan("toggle://airdrop/everyone", isOn: true, airDrop: "Everyone"), .none)
        XCTAssertEqual(try plan("toggle://airdrop/everyone", isOn: true, airDrop: "Contacts Only"), .airDrop("Everyone"))
        XCTAssertEqual(try plan("toggle://airdrop/on", isOn: true, airDrop: "Everyone"), .none)
        XCTAssertEqual(try plan("toggle://airdrop/off", isOn: true, airDrop: "Everyone"), .press)

        XCTAssertEqual(try plan("toggle://keep-awake/on", isOn: true), .none)
        XCTAssertEqual(try plan("toggle://keep-awake/on?minutes=20", isOn: true), .keepAwake(minutes: 20))
        XCTAssertEqual(try plan("toggle://keep-awake/off", isOn: true), .press)

        XCTAssertEqual(try plan("toggle://dark-mode/on?minutes=30", isOn: false), .session(.darkMode, minutes: 30))
        XCTAssertEqual(try plan("toggle://dark-mode/on?minutes=30", isOn: true), .none)
        XCTAssertEqual(
            try plan("toggle://dark-mode/on?minutes=30", isOn: true, timed: true), .session(.darkMode, minutes: 30)
        )
        XCTAssertEqual(try plan("toggle://dark-mode/off?minutes=30", isOn: true, timed: true), .press)
        XCTAssertEqual(try plan("toggle://dark-mode/on", isOn: true, timed: true), .none)

        XCTAssertEqual(try plan("toggle://presentation/on?minutes=45"), .session(.presentation, minutes: 45))
        XCTAssertEqual(try plan("toggle://presentation/off"), .none)
        XCTAssertEqual(try plan("toggle://presentation/off", isOn: true, timed: true), .press)
    }

    private func repositoryFile(_ name: String) throws -> String {
        var url = URL(fileURLWithPath: #filePath)
        while url.path != "/", !FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path) {
            url.deleteLastPathComponent()
        }
        return try String(contentsOf: url.appendingPathComponent(name), encoding: .utf8)
    }

    func testPackagedSchemeMatchesTheParser() throws {
        let script = try repositoryFile("build-app.sh")
        XCTAssertTrue(script.contains("URL_SCHEME=\"\(ToggleLink.scheme)\""))
        XCTAssertTrue(script.contains("<key>CFBundleURLSchemes</key>"))
    }

    func testReadmeListsEveryControlAndOnlyLinksThatParse() throws {
        let readme = try repositoryFile("README.md")
        for id in ToggleID.allCases {
            XCTAssertTrue(readme.contains("`\(id.slug)`"), "README does not list \(id.slug)")
        }
        let examples = readme.components(separatedBy: "\"").filter { $0.hasPrefix("toggle://") }
        XCTAssertGreaterThanOrEqual(examples.count, 7)
        for example in examples {
            XCTAssertNotNil(try link(example), example)
        }
    }

    /// A link reads its control through the probe named after the control's
    /// action key. Without one it would act on whatever the panel last showed.
    @MainActor
    func testEveryControlWithSystemStateHasAProbeALinkCanRead() {
        let keys = Set(SystemController.liveProbes(preferredAirPodsID: nil).map(\.key))
        let inProcess: Set<ToggleID> = [.keepAwake, .presentation]
        for id in ToggleID.allCases where !id.isMomentary && !inProcess.contains(id) {
            XCTAssertTrue(keys.contains(id.actionKey), "\(id.rawValue) has no probe keyed \(id.actionKey)")
        }
    }
}

@MainActor
final class LinkRunnerTests: XCTestCase {
    private struct Rig {
        let system: LinkSystem
        let controller: SystemController
        let runner: LinkRunner
        let defaults: UserDefaults
    }

    private func makeRig(writeDelay: UInt64 = 0) throws -> Rig {
        let suite = "Toggle.LinkTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: LinkRunner.enabledKey)
        let system = LinkSystem(writeDelay: writeDelay)
        let controller = SystemController(
            sessionEffects: system.effects,
            sessionDefaults: defaults,
            energy: EnergyMonitor(source: .inert, defaults: defaults)
        )
        let runner = LinkRunner(
            controller: controller, defaults: defaults, probes: system.probes, patienceNanoseconds: 2_000_000_000
        )
        return Rig(system: system, controller: controller, runner: runner, defaults: defaults)
    }

    private func run(_ text: String, on rig: Rig) async throws {
        await rig.runner.run(try XCTUnwrap(URL(string: text)))
        XCTAssertTrue(rig.controller.busyActions.isEmpty)
    }

    func testOnAndOffCompareAgainstTheSystemAndNotTheLastValueShown() async throws {
        let rig = try makeRig()
        rig.system[.darkMode] = true
        XCTAssertFalse(rig.controller.darkMode)

        try await run("toggle://dark-mode/on", on: rig)
        XCTAssertEqual(rig.system.writes, [])
        XCTAssertTrue(rig.controller.darkMode)

        try await run("toggle://dark-mode/off", on: rig)
        try await run("toggle://dark-mode/off", on: rig)
        XCTAssertEqual(rig.system.writes, ["darkMode=false"])
        XCTAssertFalse(rig.controller.darkMode)
        XCTAssertNil(rig.controller.feedback.flatMap { $0.isError ? $0 : nil })
    }

    func testBareLinkFlipsTheRealSettingEvenWhenTheShownValueIsStale() async throws {
        let rig = try makeRig()
        rig.system[.hiddenFiles] = true
        try await run("toggle://hidden-files", on: rig)
        XCTAssertEqual(rig.system.writes, ["hiddenFiles=false"])
        XCTAssertFalse(rig.controller.showHiddenFiles)
    }

    func testLinksSentTogetherAllApplyInOrder() async throws {
        let rig = try makeRig(writeDelay: 30_000_000)
        let texts = ["toggle://hidden-files/on", "toggle://desktop-icons/off", "toggle://dark-mode/on", "toggle://hidden-files/off"]
        var last: Task<Void, Never>?
        for text in texts {
            last = rig.runner.open(try XCTUnwrap(URL(string: text)))
        }
        await last?.value
        XCTAssertTrue(rig.controller.busyActions.isEmpty)
        XCTAssertEqual(
            rig.system.writes,
            ["hiddenFiles=true", "hideDesktopIcons=true", "darkMode=true", "hiddenFiles=false"]
        )
        XCTAssertTrue(rig.controller.failures.isEmpty)
    }

    func testTimedLinksStartExtendAndEndATemporaryChange() async throws {
        let rig = try makeRig()
        try await run("toggle://dark-mode/on?minutes=30", on: rig)
        let first = try XCTUnwrap(rig.controller.temporary[.darkMode])
        XCTAssertEqual(first.end.timeIntervalSinceNow, 30 * 60, accuracy: 5)
        XCTAssertFalse(first.original)

        try await run("toggle://dark-mode/on?minutes=90", on: rig)
        let extended = try XCTUnwrap(rig.controller.temporary[.darkMode])
        XCTAssertEqual(extended.end.timeIntervalSinceNow, 90 * 60, accuracy: 5)
        XCTAssertEqual(rig.system.writes, ["darkMode=true"])

        try await run("toggle://dark-mode/off", on: rig)
        XCTAssertNil(rig.controller.temporary[.darkMode])
        XCTAssertEqual(rig.system.writes, ["darkMode=true", "darkMode=false"])

        try await run("toggle://dark-mode/off?minutes=30", on: rig)
        XCTAssertNil(rig.controller.temporary[.darkMode])
        XCTAssertEqual(rig.system.writes.count, 2)
    }

    func testPresentationLinkStartsAndEndsWithoutTouchingKeepAwake() async throws {
        let rig = try makeRig()
        try await run("toggle://presentation/off", on: rig)
        XCTAssertEqual(rig.system.writes, [])

        try await run("toggle://presentation/on?minutes=45", on: rig)
        let session = try XCTUnwrap(rig.controller.temporary[.presentation])
        XCTAssertEqual(session.end.timeIntervalSinceNow, 45 * 60, accuracy: 5)
        XCTAssertNotNil(rig.controller.presentationPower)
        XCTAssertTrue(rig.system[.hideDesktopIcons])
        XCTAssertFalse(rig.controller.keepAwake)

        try await run("toggle://presentation/off", on: rig)
        XCTAssertNil(rig.controller.temporary[.presentation])
        XCTAssertNil(rig.controller.presentationPower)
        XCTAssertFalse(rig.system[.hideDesktopIcons])
    }

    func testKeepAwakeLinkSetsATimerAndPlainOnLeavesItAlone() async throws {
        let rig = try makeRig()
        defer { rig.controller.setKeepAwake(false) }
        try await run("toggle://keep-awake/on?minutes=7", on: rig)
        XCTAssertTrue(rig.controller.keepAwake)
        let until = try XCTUnwrap(rig.controller.keepAwakeUntil)
        XCTAssertEqual(until.timeIntervalSinceNow, 7 * 60, accuracy: 5)

        try await run("toggle://keep-awake/on", on: rig)
        XCTAssertEqual(rig.controller.keepAwakeUntil, until)

        try await run("toggle://keep-awake/off", on: rig)
        XCTAssertFalse(rig.controller.keepAwake)
        try await run("toggle://keep-awake/off", on: rig)
        XCTAssertFalse(rig.controller.keepAwake)
    }

    func testTurnedOffLinksChangeNothingAndStayQuiet() async throws {
        let rig = try makeRig()
        XCTAssertTrue(LinkRunner.isEnabled(in: rig.defaults))
        rig.defaults.removeObject(forKey: LinkRunner.enabledKey)
        XCTAssertFalse(LinkRunner.isEnabled(in: rig.defaults))
        XCTAssertNil(rig.runner.open(try XCTUnwrap(URL(string: "toggle://dark-mode/on"))))
        try await run("toggle://dark-mode/on", on: rig)
        rig.defaults.set(false, forKey: LinkRunner.enabledKey)
        XCTAssertFalse(LinkRunner.isEnabled(in: rig.defaults))
        try await run("toggle://dark-mode/on", on: rig)
        try await run("toggle://nonsense", on: rig)
        XCTAssertEqual(rig.system.writes, [])
        XCTAssertNil(rig.controller.feedback)
    }

    func testLinksThatCannotRunFailVisiblyWithoutChangingAnything() async throws {
        let rig = try makeRig()
        try await run("toggle://nonsense/on", on: rig)
        XCTAssertEqual(rig.controller.failures.last?.message, "Unknown link.")

        rig.system.setReadable(false)
        try await run("toggle://dark-mode", on: rig)
        XCTAssertEqual(rig.controller.failures.last?.message, "Couldn’t read Dark Mode.")
        XCTAssertEqual(rig.controller.failures.last?.control, .darkMode)

        try await run("toggle://wifi/off", on: rig)
        XCTAssertEqual(rig.controller.failures.last?.message, "Wi-Fi unavailable.")
        XCTAssertEqual(rig.system.writes, [])

        rig.system.setReadable(true)
        try await run("toggle://dark-mode/on", on: rig)
        XCTAssertFalse(rig.controller.hasFailure(.darkMode))
    }

    func testAnEditThatStartsDuringAReadDropsThatRead() async throws {
        let rig = try makeRig()
        let hold = ProbeHold()
        defer { hold.release() }
        let probes = [RefreshProbe(key: "darkMode") {
            hold.wait()
            return .darkMode(true)
        }]
        let reading = Task { await rig.controller.fresh(.darkMode, probes: probes) }
        await Task.yield()
        XCTAssertTrue(rig.controller.beginAction("darkMode"))
        hold.release()
        let outcome = await reading.value
        XCTAssertEqual(outcome, .superseded)
        XCTAssertFalse(rig.controller.darkMode)
        rig.controller.finishAction("darkMode", success: true, successMessage: "", failureMessage: "")

        let slow = await rig.controller.fresh(
            .darkMode,
            probes: [RefreshProbe(key: "darkMode") {
                Thread.sleep(forTimeInterval: 0.3)
                return .darkMode(true)
            }],
            timeoutNanoseconds: 20_000_000
        )
        XCTAssertEqual(slow, .unreadable)
        let untracked = await rig.controller.fresh(.keepAwake, probes: [])
        XCTAssertEqual(untracked, .current)
    }

    func testSiblingEditDuringProbeForcesAnotherRead() async throws {
        let rig = try makeRig()
        let hold = ProbeHold()
        defer { hold.release() }
        let started = expectation(description: "First Finder read started")
        let system = rig.system
        let probe = RefreshProbe(key: "hiddenFiles") {
            let stale = system[.hiddenFiles]
            if !stale {
                started.fulfill()
                hold.wait()
            }
            return .hiddenFiles(stale)
        }
        let runner = LinkRunner(controller: rig.controller, defaults: rig.defaults, probes: [probe])
        let task = try XCTUnwrap(runner.open(try XCTUnwrap(URL(string: "toggle://hidden-files/off"))))
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(rig.controller.beginAction("desktopIcons"))
        system[.hiddenFiles] = true
        hold.release()
        try await Task.sleep(nanoseconds: 50_000_000)
        rig.controller.finishAction("desktopIcons", success: true, successMessage: "", failureMessage: "")
        await task.value
        XCTAssertEqual(system.writes, ["hiddenFiles=false"])
        XCTAssertTrue(rig.controller.failures.isEmpty)
    }

    func testFreshReadNeedsBothAudioProbesBeforePublishing() async throws {
        let rig = try makeRig()
        let mute = RefreshProbe(key: "mute") { .mute(.allMuted) }
        let failed = await rig.controller.fresh(.mute, probes: [mute, RefreshProbe(key: "audio") { .unreadable }])
        XCTAssertEqual(failed, .unreadable)
        XCTAssertFalse(rig.controller.muted)
        let current = await rig.controller.fresh(.mute, probes: [
            mute, RefreshProbe(key: "audio") { .audio(devices: [], current: 42) },
            RefreshProbe(key: "airPods") { .unreadable },
        ])
        XCTAssertEqual(current, .current)
        XCTAssertTrue(rig.controller.muted)
        XCTAssertEqual(rig.controller.audioOutputID, 42)
        XCTAssertEqual(ToggleActions.isOn(.mute, controller: rig.controller), true)

        let unsupported = await rig.controller.fresh(.mute, probes: [
            RefreshProbe(key: "mute") { .mute(.unavailable) },
            RefreshProbe(key: "audio") { .audio(devices: [], current: 43) },
        ])
        XCTAssertEqual(unsupported, .current)
        XCTAssertEqual(rig.controller.audioOutputID, 43)
        XCTAssertNil(ToggleActions.isOn(.mute, controller: rig.controller))
    }

    func testOlderRefreshCannotReplaceTheValueALinkRead() async throws {
        let rig = try makeRig()
        for full in [true, false] {
            let hold = ProbeHold()
            defer { hold.release() }
            let started = expectation(description: "Older read started")
            let stale = [RefreshProbe(key: "darkMode") {
                started.fulfill()
                hold.wait()
                return .darkMode(false)
            }]
            if full { rig.controller.refresh(probes: stale) } else { rig.controller.refreshTargeted(stale) }
            await fulfillment(of: [started], timeout: 2)
            let outcome = await rig.controller.fresh(
                .darkMode, probes: [RefreshProbe(key: "darkMode") { .darkMode(true) }]
            )
            XCTAssertEqual(outcome, .current)
            hold.release()
            try await Task.sleep(nanoseconds: 80_000_000)
            XCTAssertTrue(rig.controller.darkMode, full ? "full refresh" : "targeted refresh")
            rig.controller.darkMode = false
        }
    }

    func testRefreshDuringALinkReadMakesTheLinkReadAgain() async throws {
        let rig = try makeRig()
        let hold = ProbeHold()
        defer { hold.release() }
        let started = expectation(description: "Link read started")
        let system = rig.system
        let probe = RefreshProbe(key: "darkMode") {
            let value = system[.darkMode]
            if !value {
                started.fulfill()
                hold.wait()
            }
            return .darkMode(value)
        }
        let runner = LinkRunner(controller: rig.controller, defaults: rig.defaults, probes: [probe])
        let task = try XCTUnwrap(runner.open(try XCTUnwrap(URL(string: "toggle://dark-mode/off"))))
        await fulfillment(of: [started], timeout: 2)
        system[.darkMode] = true
        rig.controller.refreshTargeted([RefreshProbe(key: "darkMode") { .darkMode(true) }])
        hold.release()
        await task.value
        XCTAssertEqual(system.writes, ["darkMode=false"])
        XCTAssertTrue(rig.controller.failures.isEmpty)
    }

    /// The simulated input cannot be muted, so a press reaches the controller
    /// and stops there. No real microphone is read or written.
    func testMuteMicLinkReadsInputAndRunsWithoutConfirmationLikeMute() async throws {
        XCTAssertEqual(ToggleID.micMute.slug, "mute-mic")
        XCTAssertEqual(
            LinkChoice.choices(for: .micMute).map(\.link.url),
            ["toggle://mute-mic", "toggle://mute-mic/on", "toggle://mute-mic/off"]
        )
        XCTAssertNil(ToggleLink(id: .micMute, target: .set(true), minutes: 5))

        let rig = try makeRig()
        var prompts: [LinkConfirmation] = []
        func runner(_ probes: [RefreshProbe]) -> LinkRunner {
            LinkRunner(controller: rig.controller, defaults: rig.defaults, probes: probes, confirm: { confirmation in
                prompts.append(confirmation)
                return false
            })
        }
        let mic = AudioDevice(id: .max - 1, name: "Desk Mic")
        rig.controller.inputAudio = AudioAccess(
            devices: { [mic] },
            current: { mic.id },
            select: { _ in false },
            muteState: { _ in .unavailable },
            setMuted: { _, _ in
                XCTFail("An input without mute was written")
                return .notAttempted
            }
        )
        let probes = [
            RefreshProbe(key: "audioInput") { .audioInput(devices: [mic], current: mic.id) },
            RefreshProbe(key: "micMute") { .micMute(.allMuted) },
        ]
        let link = try XCTUnwrap(URL(string: "toggle://mute-mic/on"))
        await runner(probes).run(link)
        XCTAssertTrue(rig.controller.micMuted)
        XCTAssertTrue(rig.controller.micMuteAvailable)
        XCTAssertEqual(rig.controller.audioInputID, mic.id)
        XCTAssertNil(rig.controller.feedback)

        await runner(probes).run(try XCTUnwrap(URL(string: "toggle://mute-mic/off")))
        XCTAssertTrue(rig.controller.busyActions.isEmpty)
        XCTAssertEqual(rig.controller.failures.map(\.message), ["Input doesn’t support mute."])
        XCTAssertEqual(rig.controller.failures.map(\.control), [.micMute])

        await runner([
            RefreshProbe(key: "audioInput") { .audioInput(devices: [], current: 0) },
            RefreshProbe(key: "micMute") { .micMute(.unavailable) },
        ]).run(link)
        XCTAssertEqual(rig.controller.failures.map(\.message), ["Mute Mic unavailable."])
        XCTAssertEqual(prompts, [])
    }

    func testDoNotDisturbLinkReadsTheLiveFocusFirst() async throws {
        let rig = try makeRig()
        let work = FocusStatus(isActive: true, modeIdentifier: "com.apple.focus.work", modeName: "Work")
        let active = await rig.controller.fresh(
            .doNotDisturb, probes: [RefreshProbe(key: "doNotDisturb") { .focus(work) }]
        )
        XCTAssertEqual(active, .current)
        XCTAssertEqual(rig.controller.doNotDisturbActive, true)
        XCTAssertEqual(rig.controller.activeFocusName, "Work")
        let missing = await rig.controller.fresh(.doNotDisturb, probes: [])
        XCTAssertEqual(missing, .unreadable)
    }

    func testFailedRestoreBlocksTimedLinksAndExplainsWhy() async throws {
        let rig = try makeRig()
        var session = TemporarySession(setting: .darkMode, original: false, end: Date())
        session.needsRetry = true
        rig.system[.darkMode] = true
        rig.controller.temporary[.darkMode] = session
        for state in ["on", "off"] {
            try await run("toggle://dark-mode/\(state)?minutes=30", on: rig)
            XCTAssertEqual(rig.controller.failures.last?.message, "Restore Dark Mode before starting another timer.")
            XCTAssertTrue(rig.controller.hasFailure(.darkMode))
            XCTAssertEqual(rig.controller.temporary[.darkMode], session)
            XCTAssertEqual(rig.system.writes, [])
        }
        try await run("toggle://dark-mode/off", on: rig)
        XCTAssertNil(rig.controller.temporary[.darkMode])
        XCTAssertEqual(rig.system.writes, ["darkMode=false"])
    }

    func testColdLinkRunsAfterRecoveryRestoresTheOriginalValue() async throws {
        let rig = try makeRig()
        let session = TemporarySession(setting: .darkMode, original: false, end: Date())
        rig.defaults.set(try JSONEncoder().encode([session]), forKey: TemporarySession.storageKey)
        rig.system[.darkMode] = true
        let recovery = Task {
            try? await Task.sleep(nanoseconds: 80_000_000)
            await rig.controller.recoverSessions()
        }
        let url = try XCTUnwrap(URL(string: "toggle://dark-mode/on"))
        let task = try XCTUnwrap(rig.runner.open(url, after: recovery))
        await task.value
        XCTAssertEqual(rig.system.writes, ["darkMode=false", "darkMode=true"])
        XCTAssertNil(rig.controller.temporary[.darkMode])
        await recovery.value
    }

    func testQueueRejectsOverflowAndRecoversCapacity() async throws {
        let rig = try makeRig()
        let url = try XCTUnwrap(URL(string: "toggle://dark-mode/off"))
        let batch = (0..<LinkRunner.capacity).compactMap { _ in rig.runner.open(url) }
        XCTAssertEqual(batch.count, LinkRunner.capacity)
        for _ in 0..<100 { XCTAssertNil(rig.runner.open(url)) }
        XCTAssertEqual(rig.controller.failures.map(\.message), ["Too many links."])
        await batch.last?.value
        let next = try XCTUnwrap(rig.runner.open(url))
        await next.value
        XCTAssertEqual(rig.system.writes, [])
    }

    func testRiskyLinksRequireConfirmationAndCancelWithoutActing() async throws {
        let rig = try makeRig()
        var prompts: [LinkConfirmation] = []
        let runner = LinkRunner(
            controller: rig.controller,
            defaults: rig.defaults,
            probes: [RefreshProbe(key: "airDrop") { .airDrop("Off") }],
            confirm: { confirmation in
                prompts.append(confirmation)
                return false
            }
        )
        await runner.run(try XCTUnwrap(URL(string: "toggle://airdrop/off")))
        XCTAssertEqual(prompts, [])
        await runner.run(try XCTUnwrap(URL(string: "toggle://airdrop/everyone")))
        let expected = LinkConfirmation(
            title: "A link wants to set AirDrop to Everyone",
            action: "Set AirDrop to Everyone"
        )
        XCTAssertEqual(prompts, [expected])
        XCTAssertEqual(rig.controller.airDropMode, "Off")
        XCTAssertTrue(rig.controller.busyActions.isEmpty)
        for id: ToggleID in [.wifi, .airDrop, .lowPowerMode, .screenSaver, .lockScreen,
                             .sleepDisplay, .sleepNow, .clearClipboard, .ejectAllDisks] {
            let confirmation = try XCTUnwrap(LinkStep.press.confirmation(for: id, isOn: true), id.title)
            XCTAssertTrue(confirmation.title.hasPrefix("A link wants to "), confirmation.title)
            let alert = LinkRunner.makeAlert(for: confirmation)
            XCTAssertEqual(alert.messageText, confirmation.title)
            XCTAssertEqual(alert.informativeText, "")
            XCTAssertEqual(alert.buttons.map(\.title), ["Cancel", confirmation.action])
            XCTAssertEqual(alert.buttons.first?.keyEquivalent, "\r")
            XCTAssertEqual(alert.buttons.last?.hasDestructiveAction, true)
        }
        XCTAssertEqual(
            LinkStep.press.confirmation(for: .wifi, isOn: true),
            LinkConfirmation(title: "A link wants to turn off Wi-Fi", action: "Turn Off Wi-Fi")
        )
        XCTAssertNil(LinkStep.press.confirmation(for: .keepAwake, isOn: false))

        let emptyBluetooth = SystemController.makeBluetoothOffAlert(
            BluetoothConnectionSummary(names: [], hasInputDevice: false),
            fromLink: true
        )
        XCTAssertEqual(emptyBluetooth.messageText, "A link wants to turn off Bluetooth")
        XCTAssertEqual(emptyBluetooth.informativeText, "")
        XCTAssertFalse(emptyBluetooth.showsSuppressionButton)
        XCTAssertEqual(emptyBluetooth.buttons.map(\.title), ["Cancel", "Turn Off Bluetooth"])
        XCTAssertEqual(emptyBluetooth.buttons.first?.keyEquivalent, "\r")
        XCTAssertEqual(emptyBluetooth.buttons.last?.hasDestructiveAction, true)

        let panelBluetooth = SystemController.makeBluetoothOffAlert(
            BluetoothConnectionSummary(names: ["Keyboard"], hasInputDevice: true),
            fromLink: false
        )
        XCTAssertEqual(panelBluetooth.messageText, "Turn off Bluetooth?")
        XCTAssertTrue(panelBluetooth.showsSuppressionButton)

        let linkTrash = SystemController.makeEmptyTrashAlert(fromLink: true)
        XCTAssertEqual(linkTrash.messageText, "A link wants to empty the Trash")
        XCTAssertEqual(linkTrash.buttons.map(\.title), ["Cancel", "Empty Trash"])
        XCTAssertEqual(linkTrash.buttons.first?.keyEquivalent, "\r")
        XCTAssertEqual(linkTrash.buttons.last?.hasDestructiveAction, true)
        XCTAssertEqual(SystemController.makeEmptyTrashAlert(fromLink: false).messageText, "Empty the Trash?")

        let wifiConfirmation = try XCTUnwrap(LinkStep.press.confirmation(for: .wifi, isOn: true))
        for alert in [
            LinkRunner.makeAlert(for: wifiConfirmation), emptyBluetooth, linkTrash,
            panelBluetooth, SystemController.makeEmptyTrashAlert(fromLink: false),
        ] {
            try assertEscapeAndCommandPeriodCancel(alert)
        }
    }

    private func assertEscapeAndCommandPeriodCancel(_ alert: NSAlert) throws {
        final class Spy: NSObject {
            var clicks = 0
            @objc func clicked(_ sender: Any?) { clicks += 1 }
        }
        let cancel = try XCTUnwrap(alert.buttons.first)
        XCTAssertTrue(alert.window.defaultButtonCell === cancel.cell)
        let spy = Spy()
        cancel.target = spy
        cancel.action = #selector(Spy.clicked(_:))

        for (index, modifiers) in [NSEvent.ModifierFlags(), .capsLock].enumerated() {
            let escape = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: alert.window.windowNumber,
                context: nil,
                characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false,
                keyCode: 53
            ))
            XCTAssertTrue(alert.window.performKeyEquivalent(with: escape), alert.messageText)
            XCTAssertEqual(spy.clicks, index + 1, alert.messageText)
        }

        for (index, modifiers) in [NSEvent.ModifierFlags.command, [.command, .capsLock]].enumerated() {
            let commandPeriod = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: alert.window.windowNumber,
                context: nil,
                characters: ".",
                charactersIgnoringModifiers: ".",
                isARepeat: false,
                keyCode: 47
            ))
            XCTAssertTrue(alert.window.performKeyEquivalent(with: commandPeriod), alert.messageText)
            XCTAssertEqual(spy.clicks, index + 3, alert.messageText)
        }
    }

    func testCancelDrainsQueueBlocksStreamAndResumesAfterPauseForGeneralPrompt() async throws {
        let rig = try makeRig()
        var clock: UInt64 = 10_000_000_000
        var prompts: [LinkConfirmation] = []
        let probes = rig.system.probes + [RefreshProbe(key: "airDrop") { .airDrop("Off") }]
        let runner = LinkRunner(
            controller: rig.controller,
            defaults: rig.defaults,
            probes: probes,
            now: { clock }
        ) { confirmation in
            prompts.append(confirmation)
            return false
        }

        let first = try XCTUnwrap(runner.open(try XCTUnwrap(URL(string: "toggle://airdrop/everyone"))))
        let second = try XCTUnwrap(runner.open(try XCTUnwrap(URL(string: "toggle://airdrop/contacts"))))
        let third = try XCTUnwrap(runner.open(try XCTUnwrap(URL(string: "toggle://dark-mode/on"))))
        await first.value
        await second.value
        await third.value

        XCTAssertEqual(prompts.map(\.title), ["A link wants to set AirDrop to Everyone"])
        XCTAssertEqual(rig.system.writes, [])
        XCTAssertTrue(rig.controller.failures.isEmpty)

        for _ in 0..<5 {
            clock += 2_000_000_000
            XCTAssertNil(runner.open(try XCTUnwrap(URL(string: "toggle://airdrop/everyone"))))
            XCTAssertNil(runner.open(try XCTUnwrap(URL(string: "toggle://dark-mode/on"))))
        }
        XCTAssertEqual(prompts.count, 1)
        XCTAssertEqual(rig.system.writes, [])

        clock += LinkRunner.cancelPauseNanoseconds
        let resumed = try XCTUnwrap(runner.open(try XCTUnwrap(URL(string: "toggle://dark-mode/on"))))
        await resumed.value
        XCTAssertEqual(rig.system.writes, ["darkMode=true"])

        let deliberate = try XCTUnwrap(runner.open(try XCTUnwrap(URL(string: "toggle://airdrop/everyone"))))
        await deliberate.value
        XCTAssertEqual(prompts.count, 2)
    }

    func testCancelDrainsQueueBlocksStreamAndResumesAfterPauseForBluetoothOff() async throws {
        let rig = try makeRig()
        rig.controller.bluetoothAvailable = true
        rig.controller.bluetoothSummaryReader = {
            BluetoothConnectionSummary(names: ["Keyboard"], hasInputDevice: true)
        }
        var alerts: [NSAlert] = []
        rig.controller.alertPresenter = { alert in
            alerts.append(alert)
            return .alertFirstButtonReturn
        }

        var clock: UInt64 = 10_000_000_000
        var generalPrompts: [LinkConfirmation] = []
        let probes = rig.system.probes + [
            RefreshProbe(key: "bluetooth") { .bluetooth(true) },
            RefreshProbe(key: "airDrop") { .airDrop("Off") },
        ]
        let runner = LinkRunner(
            controller: rig.controller,
            defaults: rig.defaults,
            probes: probes,
            now: { clock }
        ) { confirmation in
            generalPrompts.append(confirmation)
            return false
        }

        let first = try XCTUnwrap(runner.open(try XCTUnwrap(URL(string: "toggle://bluetooth/off"))))
        let second = try XCTUnwrap(runner.open(try XCTUnwrap(URL(string: "toggle://airdrop/everyone"))))
        let third = try XCTUnwrap(runner.open(try XCTUnwrap(URL(string: "toggle://dark-mode/on"))))
        await first.value
        await second.value
        await third.value

        XCTAssertEqual(alerts.map(\.messageText), ["A link wants to turn off Bluetooth"])
        XCTAssertEqual(alerts.first?.showsSuppressionButton, false)
        XCTAssertEqual(generalPrompts, [])
        XCTAssertEqual(rig.system.writes, [])
        XCTAssertTrue(rig.controller.busyActions.isEmpty)

        for _ in 0..<5 {
            clock += 2_000_000_000
            XCTAssertNil(runner.open(try XCTUnwrap(URL(string: "toggle://bluetooth/off"))))
            XCTAssertNil(runner.open(try XCTUnwrap(URL(string: "toggle://dark-mode/on"))))
        }
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(rig.system.writes, [])

        clock += LinkRunner.cancelPauseNanoseconds
        let resumed = try XCTUnwrap(runner.open(try XCTUnwrap(URL(string: "toggle://dark-mode/on"))))
        await resumed.value
        XCTAssertEqual(rig.system.writes, ["darkMode=true"])
    }

    func testCancelDrainsQueueBlocksStreamAndResumesAfterPauseForEmptyTrash() async throws {
        let rig = try makeRig()
        var alerts: [NSAlert] = []
        rig.controller.alertPresenter = { alert in
            alerts.append(alert)
            return .alertFirstButtonReturn
        }

        var clock: UInt64 = 10_000_000_000
        var generalPrompts: [LinkConfirmation] = []
        let probes = rig.system.probes + [RefreshProbe(key: "airDrop") { .airDrop("Off") }]
        let runner = LinkRunner(
            controller: rig.controller,
            defaults: rig.defaults,
            probes: probes,
            now: { clock }
        ) { confirmation in
            generalPrompts.append(confirmation)
            return false
        }

        let first = try XCTUnwrap(runner.open(try XCTUnwrap(URL(string: "toggle://empty-trash"))))
        let second = try XCTUnwrap(runner.open(try XCTUnwrap(URL(string: "toggle://airdrop/everyone"))))
        let third = try XCTUnwrap(runner.open(try XCTUnwrap(URL(string: "toggle://dark-mode/on"))))
        await first.value
        await second.value
        await third.value

        XCTAssertEqual(alerts.map(\.messageText), ["A link wants to empty the Trash"])
        XCTAssertEqual(generalPrompts, [])
        XCTAssertEqual(rig.system.writes, [])
        XCTAssertTrue(rig.controller.busyActions.isEmpty)

        for _ in 0..<5 {
            clock += 2_000_000_000
            XCTAssertNil(runner.open(try XCTUnwrap(URL(string: "toggle://empty-trash"))))
            XCTAssertNil(runner.open(try XCTUnwrap(URL(string: "toggle://dark-mode/on"))))
        }
        XCTAssertEqual(alerts.count, 1)
        XCTAssertEqual(rig.system.writes, [])

        clock += LinkRunner.cancelPauseNanoseconds
        let resumed = try XCTUnwrap(runner.open(try XCTUnwrap(URL(string: "toggle://dark-mode/on"))))
        await resumed.value
        XCTAssertEqual(rig.system.writes, ["darkMode=true"])
    }

    func testCopyPutsTheLinkOnThePasteboard() throws {
        let board = NSPasteboard(name: NSPasteboard.Name("Toggle.LinkTests.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let choice = try XCTUnwrap(LinkChoice.choices(for: .darkMode).last)
        LinkCommands.copy(choice, to: board)
        XCTAssertEqual(board.string(forType: .string), "toggle://dark-mode/off")
    }
}
