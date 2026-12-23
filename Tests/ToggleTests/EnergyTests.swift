import AppKit
import SwiftUI
import XCTest
@testable import Toggle

@MainActor
final class EnergyTests: XCTestCase {
    private let english = Locale(identifier: "en_US")

    // MARK: - Power reading

    func testDesktopReportsLoadInWatts() {
        let reading = PowerReading(registry: [
            "BatteryInstalled": false,
            "ExternalConnected": true,
            "CurrentCapacity": 0,
            "MaxCapacity": 0,
            "PowerTelemetryData": ["SystemLoad": 34033, "SystemPowerIn": 34033],
        ])
        XCTAssertFalse(reading.hasBattery)
        XCTAssertFalse(reading.onBattery)
        XCTAssertNil(reading.percent)
        XCTAssertEqual(reading.watts ?? 0, 34.033, accuracy: 0.001)
        let report = EnergyReport(power: reading, systemWatts: 34.033)
        XCTAssertEqual(report.unit, .watts)
        XCTAssertEqual(report.title, "Energy")
        XCTAssertEqual(report.symbol, "bolt.fill")
        XCTAssertNil(report.status)
    }

    func testNotebookOnBatteryReportsChargePerHour() throws {
        let draining = NSNumber(value: UInt64(bitPattern: -1500))
        let reading = PowerReading(registry: [
            "BatteryInstalled": true,
            "ExternalConnected": false,
            "IsCharging": false,
            "CurrentCapacity": 62,
            "MaxCapacity": 100,
            "AppleRawMaxCapacity": 6000,
            "Voltage": 12000,
            "Amperage": draining,
            "TimeRemaining": 190,
            "PowerTelemetryData": ["SystemLoad": 17000],
        ])
        XCTAssertTrue(reading.hasBattery)
        XCTAssertTrue(reading.onBattery)
        XCTAssertEqual(reading.percent, 62)
        XCTAssertEqual(reading.minutesRemaining, 190)
        XCTAssertEqual(try XCTUnwrap(reading.watts), 18, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(reading.capacityWattHours), 72, accuracy: 0.001)
        let report = EnergyReport(power: reading, agentWatts: 6, appWatts: 3, systemWatts: 9)
        XCTAssertEqual(report.unit, .percentPerHour(capacityWattHours: 72))
        XCTAssertEqual(report.unit.text(report.totalWatts, locale: english), "25%/hr")
        XCTAssertEqual(report.title, "Battery")
        XCTAssertEqual(report.symbol, "battery.50percent")
        XCTAssertEqual(report.status, "62% · 3h 10m left")
    }

    func testChargingNotebookSpeaksWattsAndIgnoresUnknownTime() {
        let reading = PowerReading(registry: [
            "BatteryInstalled": true,
            "ExternalConnected": true,
            "IsCharging": true,
            "CurrentCapacity": 80,
            "MaxCapacity": 100,
            "AppleRawMaxCapacity": 6000,
            "Voltage": 12500,
            "Amperage": 2100,
            "TimeRemaining": 65535,
            "PowerTelemetryData": ["SystemLoad": 21500],
        ])
        XCTAssertFalse(reading.onBattery)
        XCTAssertNil(reading.minutesRemaining)
        XCTAssertEqual(reading.watts ?? 0, 21.5, accuracy: 0.001)
        let report = EnergyReport(power: reading, systemWatts: 21.5)
        XCTAssertEqual(report.unit, .watts)
        XCTAssertEqual(report.status, "80% · Charging")
        XCTAssertEqual(report.symbol, "battery.100percent.bolt")
    }

    func testCapacityInMilliampHoursStillYieldsAPercentage() {
        let reading = PowerReading(registry: [
            "BatteryInstalled": true,
            "ExternalConnected": false,
            "CurrentCapacity": 2500,
            "MaxCapacity": 5000,
            "Voltage": 11400,
            "Amperage": -1000,
        ])
        XCTAssertEqual(reading.percent, 50)
        XCTAssertEqual(reading.capacityWattHours ?? 0, 57, accuracy: 0.001)
        XCTAssertEqual(reading.watts ?? 0, 11.4, accuracy: 0.001)
    }

    func testMissingRegistryMeansNothingIsKnown() {
        XCTAssertEqual(PowerReading(registry: [:]), PowerReading())
        XCTAssertNil(EnergyReport().headline)
    }

    func testAmountsAreShortAndLocalized() {
        XCTAssertEqual(EnergyUnit.watts.text(34.03, locale: english), "34 W")
        XCTAssertEqual(EnergyUnit.watts.text(3.44, locale: english), "3.4 W")
        XCTAssertEqual(EnergyUnit.watts.text(0.04, locale: english), "0.0 W")
        let perHour = EnergyUnit.percentPerHour(capacityWattHours: 72)
        XCTAssertEqual(perHour.text(6.8, locale: english), "9.4%/hr")
        XCTAssertEqual(perHour.text(9, locale: english), "12%/hr")
        XCTAssertEqual(perHour.number(6.8, locale: Locale(identifier: "de_DE")), "9,4")
        XCTAssertEqual(EnergyReport.duration(45), "45m")
        XCTAssertEqual(EnergyReport.duration(120), "2h")
    }

    func testEverySymbolExists() {
        let names = [
            "bolt", "bolt.fill", "battery.0percent", "battery.25percent", "battery.50percent",
            "battery.75percent", "battery.100percent", "battery.100percent.bolt",
            "sparkles", "app.dashed", "pause.fill", "play.fill", "xmark", "chevron.backward",
        ]
        for name in names {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
    }

    // MARK: - Attribution

    func testAgentWorkIsChargedToTheAgentNotItsTerminal() throws {
        let report = EnergyAttribution.report(
            power: desktop(watts: 30), earlier: snapshot(at: 0, energy: 0), later: snapshot(at: 2, energy: 2),
            apps: apps, ownPID: 900
        )
        XCTAssertTrue(report.measured)
        let agent = try XCTUnwrap(report.consumers.first { $0.id == "agent:Claude Code" })
        XCTAssertEqual(agent.kind, .agent)
        XCTAssertEqual(agent.pids, [130, 140, 150])
        XCTAssertEqual(agent.watts, 3, accuracy: 0.001)
        XCTAssertFalse(agent.canControl)
        XCTAssertNil(agent.appPID)

        let terminal = try XCTUnwrap(report.consumers.first { $0.id == "app:100" })
        XCTAssertEqual(terminal.pids, [100, 110, 120])
        XCTAssertEqual(terminal.watts, 2, accuracy: 0.001)
        XCTAssertTrue(terminal.canControl)

        let browser = try XCTUnwrap(report.consumers.first { $0.id == "app:200" })
        XCTAssertEqual(browser.pids, [200, 220, 210])
        XCTAssertEqual(browser.watts, 3, accuracy: 0.001)

        XCTAssertEqual(report.agentWatts, 5, accuracy: 0.001)
        XCTAssertEqual(report.appWatts, 8, accuracy: 0.001)
        XCTAssertEqual(report.systemWatts, 17, accuracy: 0.001)
        XCTAssertEqual(report.totalWatts, 30, accuracy: 0.001)
        XCTAssertEqual(report.headline, EnergyUnit.watts.text(30))
    }

    func testControlsAreOfferedOnlyWhereTheyAreSafe() throws {
        let report = EnergyAttribution.report(
            power: desktop(watts: 30), earlier: snapshot(at: 0, energy: 0), later: snapshot(at: 2, energy: 2),
            apps: apps, ownPID: 900
        )
        func consumer(_ id: String) throws -> EnergyConsumer {
            try XCTUnwrap(report.consumers.first { $0.id == id }, id)
        }
        XCTAssertTrue(try consumer("app:200").canControl)
        XCTAssertFalse(try consumer("app:500").canControl, "Finder")
        XCTAssertFalse(try consumer("app:900").canControl, "Toggle itself")
        XCTAssertFalse(try consumer("app:600").canControl, "menu bar app")
        XCTAssertEqual(try consumer("app:700").kind, .agent, "an assistant app counts as an agent")
        XCTAssertTrue(try consumer("app:700").canControl)
        XCTAssertNil(report.consumers.first { $0.id == "app:400" }, "background helpers are system")
        XCTAssertEqual(try consumer("app:800").name, "Codex", "an app is never mistaken for a command")
        XCTAssertNotNil(try consumer("app:800").appPID)
    }

    func testNewAndReplacedProcessesCountInFull() throws {
        var earlier = snapshot(at: 0, energy: 0)
        earlier.samples[210] = nil
        earlier.samples[220]?.started = 1
        earlier.samples[220]?.energy = 9_000_000_000
        let report = EnergyAttribution.report(
            power: desktop(watts: 30), earlier: earlier, later: snapshot(at: 2, energy: 2),
            apps: apps, ownPID: 900
        )
        let browser = try XCTUnwrap(report.consumers.first { $0.id == "app:200" })
        XCTAssertEqual(browser.watts, 3, accuracy: 0.001)
    }

    func testWithoutAnEarlierSnapshotOnlyTheTotalIsKnown() {
        let report = EnergyAttribution.report(
            power: desktop(watts: 30), earlier: nil, later: snapshot(at: 2, energy: 2), apps: apps, ownPID: 900
        )
        XCTAssertFalse(report.measured)
        XCTAssertTrue(report.consumers.isEmpty)
        XCTAssertEqual(report.totalWatts, 30, accuracy: 0.001)
    }

    func testUnknownTotalFallsBackToObservedSystemWork() {
        let report = EnergyAttribution.report(
            power: PowerReading(), earlier: snapshot(at: 0, energy: 0), later: snapshot(at: 2, energy: 2),
            apps: apps, ownPID: 900
        )
        XCTAssertEqual(report.systemWatts, 2, accuracy: 0.001)
    }

    func testAgentCommandsMatchExactNamesOnly() {
        XCTAssertEqual(AgentCatalog.agentName(forProcess: "claude"), "Claude Code")
        XCTAssertEqual(AgentCatalog.agentName(forProcess: "Codex"), "Codex")
        XCTAssertNil(AgentCatalog.agentName(forProcess: "claude-helper"))
        XCTAssertNil(AgentCatalog.agentName(forProcess: "node"))
    }

    // MARK: - Rows, window, keyboard

    func testRowsDropNoiseKeepPausedAndCapTheList() {
        var report = EnergyReport()
        report.consumers = (0..<12).map { consumer("app:\($0)", watts: Double(12 - $0)) }
            + [consumer("app:quiet", watts: 0.01), consumer("app:held", watts: 0)]
        let held = PausedConsumer(
            consumer: consumer("app:held", watts: 4.5), processes: [], until: Date(timeIntervalSince1970: 60)
        )
        let rows = EnergyRows.visible(report: report, paused: ["app:held": held])
        XCTAssertEqual(rows.count, EnergyRows.limit)
        XCTAssertFalse(rows.contains { $0.id == "app:quiet" })
        let row = rows.first { $0.id == "app:held" }
        XCTAssertEqual(row?.pausedUntil, held.until)
        XCTAssertEqual(row?.consumer.watts, 4.5, "a paused app keeps the place it had")
        XCTAssertEqual(rows.map(\.id).prefix(3), ["app:0", "app:1", "app:2"])

        let gone = EnergyRows.visible(report: EnergyReport(), paused: ["app:held": held])
        XCTAssertEqual(gone.map(\.id), ["app:held"])
    }

    func testRowsHoldTheirOrderUnderThePointer() {
        var report = EnergyReport()
        report.consumers = [consumer("app:a", watts: 1), consumer("app:b", watts: 5), consumer("app:c", watts: 3)]
        let free = EnergyRows.visible(report: report, paused: [:], previous: ["app:a", "app:b"])
        XCTAssertEqual(free.map(\.id), ["app:b", "app:c", "app:a"])
        let held = EnergyRows.visible(report: report, paused: [:], previous: ["app:a", "app:b"], holdOrder: true)
        XCTAssertEqual(held.map(\.id), ["app:a", "app:b", "app:c"])
    }

    func testBaselineSmoothsThenFallsBackToTheLastVisit() {
        XCTAssertNil(EnergyWindow.baseline(in: []))
        XCTAssertNil(EnergyWindow.baseline(in: [100]))
        XCTAssertEqual(EnergyWindow.baseline(in: [100, 102]), 0)
        XCTAssertEqual(EnergyWindow.baseline(in: [88, 90, 92, 94, 96, 98, 100]), 1)
        XCTAssertEqual(EnergyWindow.baseline(in: [40, 100]), 0, "a recent visit still gives a first answer")
        XCTAssertNil(EnergyWindow.baseline(in: [-400, 100]), "an old visit does not")
        XCTAssertNil(EnergyWindow.baseline(in: [99.8, 100]), "too close to divide by")
    }

    func testKeyboardMovesThroughTargetsAndStopsAtTheEnds() {
        let targets: [EnergyTarget] = [.lowPower, .consumer("a"), .consumer("b")]
        XCTAssertEqual(EnergyKeyboard.moved(nil, in: targets, by: 1), .lowPower)
        XCTAssertEqual(EnergyKeyboard.moved(nil, in: targets, by: -1), .consumer("b"))
        XCTAssertEqual(EnergyKeyboard.moved(.lowPower, in: targets, by: 1), .consumer("a"))
        XCTAssertEqual(EnergyKeyboard.moved(.consumer("b"), in: targets, by: 1), .consumer("b"))
        XCTAssertEqual(EnergyKeyboard.moved(.consumer("gone"), in: targets, by: 1), .lowPower)
        XCTAssertNil(EnergyKeyboard.moved(.lowPower, in: [], by: 1))
    }

    func testPageKeysPauseQuitAndLeave() throws {
        let log = SignalLog()
        var report = EnergyReport(power: desktop(watts: 10), appWatts: 5, systemWatts: 5, measured: true)
        report.consumers = [consumer("app:200", watts: 5, pids: [200, 210], appPID: 200, canControl: true)]
        let monitor = EnergyMonitor(showing: report, source: log.source(), defaults: try freshDefaults())
        let controller = SystemController(energy: monitor)
        var page = EnergyNavigation(isOpen: true)
        XCTAssertTrue(page.handle(.downArrow, controller: controller))
        XCTAssertEqual(page.target, .consumer("app:200"))
        XCTAssertTrue(page.handle(.space, controller: controller))
        XCTAssertTrue(monitor.isPaused("app:200"))
        XCTAssertTrue(page.handle(.space, controller: controller))
        XCTAssertFalse(monitor.isPaused("app:200"))
        XCTAssertTrue(page.handle(.delete, controller: controller))
        XCTAssertEqual(log.quits, [200])
        XCTAssertFalse(page.handle(KeyEquivalent("x"), controller: controller))
        XCTAssertTrue(page.handle(.escape, controller: controller))
        XCTAssertEqual(page, EnergyNavigation())
    }

    // MARK: - Pause

    func testPauseStopsParentsFirstAndWakesChildrenFirst() throws {
        let log = SignalLog()
        let defaults = try freshDefaults()
        let monitor = EnergyMonitor(source: log.source(), defaults: defaults)
        let target = consumer("app:200", watts: 5, pids: [200, 210, 220], appPID: 200, canControl: true)
        let now = Date(timeIntervalSince1970: 1000)
        monitor.pause(target, now: now)
        XCTAssertEqual(log.signals, [.init(200, SIGSTOP), .init(210, SIGSTOP), .init(220, SIGSTOP)])
        XCTAssertEqual(monitor.paused["app:200"]?.until, now.addingTimeInterval(60))
        XCTAssertEqual(monitor.rows.first?.pausedUntil, now.addingTimeInterval(60))
        XCTAssertNotNil(defaults.data(forKey: EnergyMonitor.pausedKey))

        monitor.pause(target, now: now)
        XCTAssertEqual(log.signals.count, 3, "a second pause does nothing")

        log.reset()
        monitor.resume("app:200")
        XCTAssertEqual(log.signals, [.init(220, SIGCONT), .init(210, SIGCONT), .init(200, SIGCONT)])
        XCTAssertTrue(monitor.paused.isEmpty)
        XCTAssertNil(defaults.data(forKey: EnergyMonitor.pausedKey))
    }

    func testPauseRefusesProtectedTargetsAndNeverStopsToggle() throws {
        let log = SignalLog()
        let monitor = EnergyMonitor(source: log.source(), defaults: try freshDefaults())
        monitor.pause(consumer("agent:Claude Code", watts: 5, pids: [130, 140]))
        XCTAssertTrue(log.signals.isEmpty)
        monitor.pause(consumer("app:1", watts: 5, pids: [1, getpid(), 200], appPID: 200, canControl: true))
        XCTAssertEqual(log.signals, [.init(200, SIGSTOP)])
    }

    func testResumeSkipsAProcessThatWasReplaced() throws {
        let log = SignalLog()
        let monitor = EnergyMonitor(source: log.source(), defaults: try freshDefaults())
        monitor.pause(consumer("app:200", watts: 5, pids: [200, 210], appPID: 200, canControl: true))
        log.restart(210)
        log.reset()
        monitor.resume("app:200")
        XCTAssertEqual(log.signals, [.init(200, SIGCONT)])
    }

    func testQuitWakesTheAppBeforeAskingItToQuit() throws {
        let log = SignalLog()
        let monitor = EnergyMonitor(source: log.source(), defaults: try freshDefaults())
        let target = consumer("app:200", watts: 5, pids: [200], appPID: 200, canControl: true)
        monitor.pause(target)
        monitor.quit(target)
        XCTAssertEqual(log.signals, [.init(200, SIGSTOP), .init(200, SIGCONT)])
        XCTAssertEqual(log.quits, [200])
        monitor.quit(consumer("agent:Claude Code", watts: 5, pids: [130]))
        XCTAssertEqual(log.quits, [200])
    }

    func testAnInterruptedPauseIsUndoneOnTheNextLaunch() throws {
        let defaults = try freshDefaults()
        let first = SignalLog()
        let crashed = EnergyMonitor(source: first.source(), defaults: defaults)
        crashed.pause(consumer("app:200", watts: 5, pids: [200, 210], appPID: 200, canControl: true))

        let second = SignalLog()
        second.restart(210)
        let relaunched = EnergyMonitor(source: second.source(), defaults: defaults)
        relaunched.recover()
        XCTAssertEqual(second.signals, [.init(200, SIGCONT)])
        XCTAssertNil(defaults.data(forKey: EnergyMonitor.pausedKey))
        relaunched.recover()
        XCTAssertEqual(second.signals.count, 1)
    }

    func testQuittingToggleWakesEverything() throws {
        let log = SignalLog()
        let monitor = EnergyMonitor(source: log.source(), defaults: try freshDefaults())
        monitor.pause(consumer("app:200", watts: 5, pids: [200], appPID: 200, canControl: true))
        monitor.pause(consumer("app:300", watts: 5, pids: [300], appPID: 300, canControl: true))
        log.reset()
        monitor.resumeAll()
        XCTAssertEqual(Set(log.signals), [.init(200, SIGCONT), .init(300, SIGCONT)])
        XCTAssertTrue(monitor.paused.isEmpty)
    }

    func testHidingTheReadingStopsSamplingAndPersists() throws {
        let defaults = try freshDefaults()
        let monitor = EnergyMonitor(source: SignalLog().source(), defaults: defaults)
        XCTAssertTrue(monitor.isShown)
        monitor.isEnabled = false
        XCTAssertFalse(monitor.isShown)
        XCTAssertFalse(EnergyMonitor(source: SignalLog().source(), defaults: defaults).isShown)
        var unsupported = SignalLog().source()
        unsupported.supported = false
        XCTAssertFalse(EnergyMonitor(source: unsupported, defaults: try freshDefaults()).isShown)
    }

    func testSamplingComparesSnapshotsAndPublishesRows() async throws {
        let log = SignalLog()
        var source = log.source()
        let feed = SnapshotFeed([snapshot(at: 0, energy: 0), snapshot(at: 2, energy: 2)])
        let reading = desktop(watts: 30)
        source.power = { reading }
        source.processes = { feed.next() }
        source.apps = { [apps] in apps }
        let monitor = EnergyMonitor(source: source, defaults: try freshDefaults())
        await monitor.sample()
        XCTAssertEqual(monitor.report?.measured, false)
        XCTAssertEqual(monitor.report?.headline, EnergyUnit.watts.text(30))
        await monitor.sample()
        XCTAssertEqual(monitor.report?.measured, true)
        XCTAssertEqual(monitor.rows.first?.id, "agent:Claude Code")
        XCTAssertEqual(monitor.title, "Energy")
    }

    func testSamplingRunsOnlyWhileAPanelIsOnScreen() async throws {
        _ = NSApplication.shared
        let feed = SnapshotFeed([snapshot(at: 0, energy: 0)])
        var source = SignalLog().source()
        source.processes = { feed.next() }
        let monitor = EnergyMonitor(source: source, defaults: try freshDefaults())
        monitor.interval = .milliseconds(20)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let view = NSView(frame: .zero)
        window.contentView = view
        monitor.attach(view)
        window.orderFrontRegardless()
        monitor.setVisible(true)
        try await waitUntil { feed.served > 2 }

        window.orderOut(nil)
        try await Task.sleep(for: .milliseconds(500))
        let afterClose = feed.served
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(feed.served, afterClose, "nothing is read once the panel is gone")

        window.orderFrontRegardless()
        monitor.setVisible(true)
        try await waitUntil { feed.served > afterClose + 1 }
        monitor.setVisible(false)
        try await Task.sleep(for: .milliseconds(500))
        let afterStop = feed.served
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(feed.served, afterStop)
        window.orderOut(nil)
    }

    func testPageLaysOutEveryState() throws {
        _ = NSApplication.shared
        var power = PowerReading()
        power.watts = 30
        var report = EnergyReport(power: power, agentWatts: 4, appWatts: 6, systemWatts: 20, measured: true)
        report.consumers = [
            consumer("agent:Claude Code", watts: 4, pids: [130]),
            consumer("app:200", watts: 6, pids: [200], appPID: 200, canControl: true),
        ]
        let held = PausedConsumer(
            consumer: report.consumers[1], processes: [], until: Date().addingTimeInterval(30)
        )
        let measured = EnergyMonitor(showing: report, paused: [held], defaults: try freshDefaults())
        let waiting = EnergyMonitor(showing: EnergyReport(power: power, systemWatts: 30), defaults: try freshDefaults())
        var heights: [CGFloat] = []
        for monitor in [waiting, measured] {
            let controller = SystemController(energy: monitor)
            let host = NSHostingView(rootView: EnergyPage(
                controller: controller, monitor: monitor, focused: .consumer("app:200"), onBack: {}
            ).frame(width: ContentView.width - 24))
            host.layoutSubtreeIfNeeded()
            heights.append(host.fittingSize.height)
        }
        XCTAssertGreaterThan(heights[0], 150)
        XCTAssertLessThan(heights[1], 520, "the page fits the panel without scrolling")
        XCTAssertEqual(measured.rows.map(\.id), ["app:200", "agent:Claude Code"])
    }

    // MARK: - Live system

    func testLiveSnapshotSeesThisProcess() throws {
        try XCTSkipUnless(ProcessEnergy.isSupported, "per-process energy is not reported here")
        let snapshot = ProcessEnergy.snapshot()
        let own = try XCTUnwrap(snapshot.samples[getpid()])
        XCTAssertGreaterThan(own.energy ?? 0, 0)
        XCTAssertEqual(ProcessEnergy.startStamp(of: getpid()), own.started)
        XCTAssertFalse(own.name.isEmpty)
        _ = ProcessEnergy.power()
    }

    func testLivePauseStopsAndResumesARealProcess() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate() }
        let pid = child.processIdentifier
        let monitor = EnergyMonitor(source: .live, defaults: try freshDefaults())
        let target = consumer("app:\(pid)", watts: 1, pids: [pid], appPID: pid, canControl: true)
        monitor.pause(target)
        try await waitForStatus(of: pid, Self.stopped)
        monitor.resume(target.id)
        try await waitForStatus(of: pid, Self.running)
    }

    // MARK: - Fixtures

    private static let running: UInt32 = 2
    private static let stopped: UInt32 = 4

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition())
    }

    private func waitForStatus(of pid: pid_t, _ expected: UInt32) async throws {
        var status: UInt32 = 0
        for _ in 0..<100 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size { status = info.pbi_status }
            if status == expected { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("process status \(status), expected \(expected)")
    }

    nonisolated private func desktop(watts: Double) -> PowerReading {
        var reading = PowerReading()
        reading.watts = watts
        return reading
    }

    private func consumer(
        _ id: String, watts: Double, pids: [pid_t] = [], appPID: pid_t? = nil, canControl: Bool = false
    ) -> EnergyConsumer {
        EnergyConsumer(
            id: id, kind: id.hasPrefix("agent") ? .agent : .app, name: id, watts: watts,
            pids: pids, appPID: appPID, canControl: canControl
        )
    }

    private var apps: [RunningAppInfo] {
        [
            RunningAppInfo(pid: 100, name: "Terminal", bundleID: "com.apple.Terminal", regular: true, background: false),
            RunningAppInfo(pid: 200, name: "Browser", bundleID: "org.example.browser", regular: true, background: false),
            RunningAppInfo(pid: 400, name: "Helper", bundleID: "org.example.helper", regular: false, background: true),
            RunningAppInfo(pid: 500, name: "Finder", bundleID: "com.apple.finder", regular: true, background: false),
            RunningAppInfo(pid: 600, name: "Menu Extra", bundleID: "org.example.menu", regular: false, background: false),
            RunningAppInfo(pid: 700, name: "Claude", bundleID: "com.anthropic.claudefordesktop", regular: true, background: false),
            RunningAppInfo(pid: 800, name: "Codex", bundleID: "com.openai.codex", regular: true, background: false),
            RunningAppInfo(pid: 900, name: "Toggle", bundleID: "org.example.toggle", regular: false, background: false),
        ]
    }

    /// Every process has spent `energy` joules. A shell under Terminal runs an
    /// agent that runs a build, and a browser has a child and a service of its own.
    nonisolated private func snapshot(at time: TimeInterval, energy joules: UInt64) -> ProcessSnapshot {
        let rows: [(pid_t, pid_t, pid_t, String, Bool)] = [
            (100, 1, 100, "Terminal", true),
            (110, 100, 100, "login", false),
            (120, 110, 100, "zsh", true),
            (130, 120, 100, "claude", true),
            (140, 130, 100, "swift-build", true),
            (150, 140, 100, "swift-frontend", true),
            (200, 1, 200, "Browser", true),
            (210, 200, 200, "Browser Helper", true),
            (220, 1, 200, "Browser Service", true),
            (300, 1, 300, "indexer", true),
            (400, 1, 400, "Helper", true),
            (500, 1, 500, "Finder", true),
            (600, 1, 600, "Menu Extra", true),
            (700, 1, 700, "Claude", true),
            (800, 1, 800, "Codex", true),
            (900, 1, 900, "Toggle", true),
        ]
        var samples: [pid_t: ProcessSample] = [:]
        for (pid, parent, responsible, name, readable) in rows {
            samples[pid] = ProcessSample(
                pid: pid, parent: parent, responsible: responsible, started: 7, name: name,
                energy: readable ? joules * 1_000_000_000 : nil
            )
        }
        return ProcessSnapshot(time: time, samples: samples)
    }

    private func freshDefaults() throws -> UserDefaults {
        let suite = "ToggleEnergyTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}

private struct SentSignal: Hashable {
    var pid: pid_t
    var signal: Int32

    init(_ pid: pid_t, _ signal: Int32) {
        self.pid = pid
        self.signal = signal
    }
}

private final class SnapshotFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [ProcessSnapshot]

    private var count = 0

    init(_ queue: [ProcessSnapshot]) { self.queue = queue }

    var served: Int { lock.lock(); defer { lock.unlock() }; return count }

    func next() -> ProcessSnapshot {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return queue.count > 1 ? queue.removeFirst() : queue[0]
    }
}

/// Records what a monitor would have done to the system.
private final class SignalLog: @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [SentSignal] = []
    private var quit: [pid_t] = []
    private var restarted = Set<pid_t>()

    var signals: [SentSignal] { lock.lock(); defer { lock.unlock() }; return sent }
    var quits: [pid_t] { lock.lock(); defer { lock.unlock() }; return quit }

    func reset() { lock.lock(); sent = []; lock.unlock() }
    func restart(_ pid: pid_t) { lock.lock(); restarted.insert(pid); lock.unlock() }

    func source() -> EnergySource {
        EnergySource(
            supported: true,
            hasBattery: false,
            power: { PowerReading() },
            processes: { ProcessSnapshot(time: 0, samples: [:]) },
            apps: { [] },
            startStamp: { [self] pid in
                lock.lock()
                defer { lock.unlock() }
                return restarted.contains(pid) ? 99 : 7
            },
            signal: { [self] pid, signal in
                lock.lock()
                sent.append(SentSignal(pid, signal))
                lock.unlock()
            },
            quit: { [self] pid in
                lock.lock()
                quit.append(pid)
                lock.unlock()
                return true
            },
            icon: { _ in nil }
        )
    }
}
