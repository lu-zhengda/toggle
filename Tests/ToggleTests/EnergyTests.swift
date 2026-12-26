import AppKit
import SwiftUI
import XCTest
@testable import Toggle

@MainActor
final class EnergyTests: XCTestCase {
    private let english = Locale(identifier: "en_US")

    // MARK: - Power reading

    func testBatteryReadingRejectsNonFiniteOrOutOfRangeTelemetry() {
        for raw in [Double.nan, Double.infinity, Double.greatestFiniteMagnitude] {
            let reading = PowerReading(registry: [
                "BatteryInstalled": true, "MaxCapacity": 100, "CurrentCapacity": raw,
                "PowerTelemetryData": ["SystemLoad": Double.infinity],
            ])
            XCTAssertNil(reading.watts)
            XCTAssertEqual(reading.percent, raw.isFinite ? 100 : nil)
        }
    }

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

    func testReusedAgentPIDDoesNotHideCommandOrChargeOlderChildren() {
        var earlier = snapshot(at: 0, energy: 0)
        var later = snapshot(at: 2, energy: 2)
        earlier.samples[130]?.started = 9
        later.samples[130]?.started = 9
        let stale = RunningAppInfo(pid: 130, name: "Old", bundleID: nil, regular: true, background: false, started: 7)
        for entries in [apps, apps + [stale]] {
            let tally = EnergyAttribution.tally(from: earlier, to: later, apps: entries)
            XCTAssertEqual(tally.joules[.agent("Claude Code")], 2)
        }
    }

    func testAgentWorkIsChargedToTheAgentNotItsTerminal() throws {
        let report = EnergyAttribution.report(
            power: desktop(watts: 30), history: [snapshot(at: 0, energy: 0), snapshot(at: 2, energy: 2)],
            apps: apps, ownPID: 900
        )
        XCTAssertTrue(report.measured)
        let agent = try XCTUnwrap(report.consumers.first { $0.id == "agent:Claude Code" })
        XCTAssertEqual(agent.kind, .agent)
        XCTAssertEqual(agent.watts, 3, accuracy: 0.001, "the agent, its build, and the compiler")
        XCTAssertFalse(agent.canControl)
        XCTAssertNil(agent.app)

        let terminal = try XCTUnwrap(report.consumers.first { $0.id == appID(100) })
        XCTAssertEqual(terminal.app, ProcessIdentity(pid: 100, started: 7))
        XCTAssertEqual(terminal.watts, 2, accuracy: 0.001)
        XCTAssertTrue(terminal.canControl)

        let browser = try XCTUnwrap(report.consumers.first { $0.id == appID(200) })
        XCTAssertEqual(browser.watts, 3, accuracy: 0.001, "a service macOS started for it still counts")

        XCTAssertEqual(report.agentWatts, 5, accuracy: 0.001)
        XCTAssertEqual(report.appWatts, 8, accuracy: 0.001)
        XCTAssertEqual(report.systemWatts, 17, accuracy: 0.001)
        XCTAssertEqual(report.totalWatts, 30, accuracy: 0.001)
        XCTAssertEqual(report.headline, EnergyUnit.watts.text(30))
    }

    func testControlsAreOfferedOnlyWhereTheyAreSafe() throws {
        var later = snapshot(at: 2, energy: 2)
        later.samples[200]?.terminal = true
        let report = EnergyAttribution.report(
            power: desktop(watts: 30), history: [snapshot(at: 0, energy: 0), later], apps: apps, ownPID: 900
        )
        func consumer(_ id: String) throws -> EnergyConsumer {
            try XCTUnwrap(report.consumers.first { $0.id == id }, id)
        }
        XCTAssertTrue(try consumer(appID(100)).canControl)
        XCTAssertFalse(try consumer(appID(200)).canControl, "run from a terminal, so a shell is watching it")
        XCTAssertFalse(try consumer(appID(500)).canControl, "Finder")
        XCTAssertFalse(try consumer(appID(900)).canControl, "Toggle itself")
        XCTAssertFalse(try consumer(appID(600)).canControl, "menu bar app")
        XCTAssertEqual(try consumer(appID(700)).kind, .agent, "an assistant app counts as an agent")
        XCTAssertTrue(try consumer(appID(700)).canControl)
        XCTAssertNil(report.consumers.first { $0.id == appID(400) }, "background helpers are system")
        XCTAssertEqual(try consumer(appID(800)).name, "Codex", "an app is never mistaken for a command")
        XCTAssertNotNil(try consumer(appID(800)).app)
    }

    func testAnAppEntryNamesOnlyTheProcessItWasCheckedAgainst() throws {
        var earlier = snapshot(at: 0, energy: 0)
        var later = snapshot(at: 2, energy: 2)
        earlier.samples[200]?.started = 9
        later.samples[200]?.started = 9
        let stale = EnergyAttribution.report(
            power: desktop(watts: 30), history: [earlier, later], apps: apps, ownPID: 900
        )
        XCTAssertNil(
            stale.consumers.first { $0.app?.pid == 200 },
            "the list still says Browser, but the pid is something else now, so no row borrows the name"
        )
        XCTAssertEqual(stale.appWatts, 5, accuracy: 0.001, "what took over the pid counts as system work")
        XCTAssertEqual(stale.systemWatts, 20, accuracy: 0.001)

        let unchecked = EnergyAttribution.report(
            power: desktop(watts: 30), history: [earlier, later], apps: apps(unchecked: [200]),
            ownPID: 900
        )
        let row = try XCTUnwrap(unchecked.consumers.first { $0.app?.pid == 200 })
        XCTAssertEqual(row.name, "Browser")
        XCTAssertFalse(row.canControl, "an entry that could not be checked gets a row but no buttons")

        let browser = RunningAppInfo(
            pid: 200, name: "Browser", bundleID: "org.example.browser", regular: true, background: false, started: 7
        )
        XCTAssertTrue(browser.describes(ProcessIdentity(pid: 200, started: 7)))
        XCTAssertFalse(browser.describes(ProcessIdentity(pid: 200, started: 9)))
        XCTAssertTrue(browser.isControllable(ownPID: 900))
        XCTAssertFalse(browser.isControllable(ownPID: 200))
    }

    func testNewAndReplacedProcessesCountInFull() throws {
        var earlier = snapshot(at: 0, energy: 0)
        earlier.samples[210] = nil
        earlier.samples[220]?.started = 1
        earlier.samples[220]?.energy = 9_000_000_000
        let report = EnergyAttribution.report(
            power: desktop(watts: 30), history: [earlier, snapshot(at: 2, energy: 2)], apps: apps, ownPID: 900
        )
        let browser = try XCTUnwrap(report.consumers.first { $0.id == appID(200) })
        XCTAssertEqual(browser.watts, 3, accuracy: 0.001)
    }

    func testAMissingEarlierReadingIsNotASpike() throws {
        var earlier = snapshot(at: 0, energy: 0)
        earlier.stamp = 100
        earlier.samples[210]?.energy = nil
        earlier.samples[220] = nil
        var later = snapshot(at: 2, energy: 2)
        later.samples[210]?.energy = 500_000_000_000
        later.samples[220]?.energy = 500_000_000_000
        let report = EnergyAttribution.report(
            power: desktop(watts: 30), history: [earlier, later], apps: apps, ownPID: 900
        )
        let browser = try XCTUnwrap(report.consumers.first { $0.id == appID(200) })
        XCTAssertEqual(browser.watts, 1, accuracy: 0.001, "only the process with a reading on both sides counts")

        later.samples[220]?.started = 150
        let fresh = EnergyAttribution.report(
            power: desktop(watts: 600), history: [earlier, later], apps: apps, ownPID: 900
        )
        XCTAssertEqual(
            try XCTUnwrap(fresh.consumers.first { $0.id == appID(200) }).watts, 251, accuracy: 0.001,
            "a process born inside the interval spent all of its energy there"
        )

        var reset = snapshot(at: 2, energy: 2)
        reset.samples[200]?.energy = 0
        XCTAssertEqual(EnergyAttribution.spent(by: try XCTUnwrap(reset.samples[200]), since: later), 0)
    }

    func testAnExitedWorkersEnergyStaysInTheWindow() async throws {
        var working = snapshot(at: 2, energy: 0)
        working.samples[150]?.energy = 6_000_000_000
        var done = snapshot(at: 4, energy: 0)
        done.samples[150] = nil
        let history = [snapshot(at: 0, energy: 0), working, done]
        let report = EnergyAttribution.report(power: desktop(watts: 30), history: history, apps: apps, ownPID: 900)
        let agent = try XCTUnwrap(report.consumers.first { $0.id == "agent:Claude Code" })
        XCTAssertEqual(agent.watts, 1.5, accuracy: 0.001, "6 J over the 4 s window")

        let feed = SnapshotFeed(history)
        var source = SignalLog().source()
        let reading = desktop(watts: 30)
        source.power = { reading }
        source.processes = { _ in feed.next() }
        source.apps = { [apps] in apps }
        let monitor = EnergyMonitor(source: source, defaults: try freshDefaults())
        for _ in history { await monitor.sample() }
        XCTAssertEqual(monitor.rows.first?.id, "agent:Claude Code")
        XCTAssertEqual(monitor.rows.first?.consumer.watts ?? 0, 1.5, accuracy: 0.001)
    }

    func testTheSplitNeverExceedsTheMeasuredDraw() throws {
        let report = EnergyAttribution.report(
            power: desktop(watts: 5), history: [snapshot(at: 0, energy: 0), snapshot(at: 2, energy: 2)],
            apps: apps, ownPID: 900
        )
        XCTAssertEqual(report.totalWatts, 5, accuracy: 0.001)
        XCTAssertEqual(report.headline, EnergyUnit.watts.text(5))
        XCTAssertEqual(report.agentWatts + report.appWatts + report.systemWatts, 5, accuracy: 0.001)
        XCTAssertEqual(report.agentWatts, 5.0 / 3, accuracy: 0.001, "15 W of estimates shrink to fit 5 W")
        XCTAssertEqual(report.appWatts, 8.0 / 3, accuracy: 0.001)
        XCTAssertEqual(report.systemWatts, 2.0 / 3, accuracy: 0.001)
        XCTAssertEqual(report.consumers.reduce(0) { $0 + $1.watts }, 13.0 / 3, accuracy: 0.001)

        var fixture = EnergyReport(power: desktop(watts: 5), agentWatts: 4, appWatts: 6, systemWatts: 0)
        XCTAssertEqual(fixture.headline, EnergyUnit.watts.text(5), "the headline is the measurement")
        fixture.power = PowerReading()
        XCTAssertEqual(fixture.headline, EnergyUnit.watts.text(10))
    }

    func testWithoutAnEarlierSnapshotOnlyTheTotalIsKnown() {
        let report = EnergyAttribution.report(
            power: desktop(watts: 30), history: [snapshot(at: 2, energy: 2)], apps: apps, ownPID: 900
        )
        XCTAssertFalse(report.measured)
        XCTAssertTrue(report.consumers.isEmpty)
        XCTAssertEqual(report.totalWatts, 30, accuracy: 0.001)
    }

    func testUnknownTotalFallsBackToObservedSystemWork() {
        let report = EnergyAttribution.report(
            power: PowerReading(), history: [snapshot(at: 0, energy: 0), snapshot(at: 2, energy: 2)],
            apps: apps, ownPID: 900
        )
        XCTAssertEqual(report.systemWatts, 2, accuracy: 0.001)
        XCTAssertEqual(report.totalWatts, 15, accuracy: 0.001)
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

    func testHeldRowsKeepEverySlot() {
        let previous = ["app:a", "app:b", "app:c", "app:d"].map { EnergyRow(consumer: consumer($0, watts: 2)) }
        var report = EnergyReport()
        report.consumers = [
            consumer("app:new", watts: 9), consumer("app:d", watts: 7), consumer("app:a", watts: 1),
            consumer("app:b", watts: 0.01),
        ]
        let free = EnergyRows.visible(report: report, paused: [:], previous: previous)
        XCTAssertEqual(free.map(\.id), ["app:new", "app:d", "app:a"])

        let held = EnergyRows.visible(report: report, paused: [:], previous: previous, holdOrder: true)
        XCTAssertEqual(
            held.map(\.id), ["app:a", "app:b", "app:c", "app:d", "app:new"],
            "a row that faded or left keeps its slot, and a newcomer goes last"
        )
        XCTAssertEqual(held.map(\.consumer.watts), [1, 0.01, 0, 7, 9])

        let full = (0..<EnergyRows.limit).map { EnergyRow(consumer: consumer("app:\($0)", watts: 1)) }
        let pause = PausedConsumer(
            consumer: consumer("app:late", watts: 3), processes: [], until: Date(timeIntervalSince1970: 60)
        )
        let crowded = EnergyRows.visible(
            report: report, paused: ["app:late": pause], previous: full, holdOrder: true
        )
        XCTAssertEqual(
            crowded.map(\.id), full.map(\.id) + ["app:late"], "a full list takes no newcomer but a paused one"
        )
    }

    func testRowsUnderThePointerDoNotMove() async throws {
        _ = NSApplication.shared
        func reading(at time: TimeInterval, terminal: UInt64, browser: UInt64) -> ProcessSnapshot {
            var snapshot = snapshot(at: time, energy: 0)
            snapshot.samples[100]?.energy = terminal * 1_000_000_000
            snapshot.samples[200]?.energy = browser * 1_000_000_000
            return snapshot
        }
        let feed = SnapshotFeed([
            reading(at: 0, terminal: 0, browser: 0), reading(at: 2, terminal: 2, browser: 10),
            reading(at: 4, terminal: 30, browser: 12), reading(at: 6, terminal: 60, browser: 14),
        ])
        var source = SignalLog().source()
        let power = desktop(watts: 30)
        source.power = { power }
        source.processes = { _ in feed.next() }
        source.apps = { [apps] in apps }
        let monitor = EnergyMonitor(source: source, defaults: try freshDefaults())
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        let list = NSView(frame: NSRect(x: 20, y: 40, width: 160, height: 80))
        content.addSubview(list)
        window.contentView = content
        monitor.attachList(list)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        monitor.pointer = { _ in NSPoint(x: 5, y: 5) }
        await monitor.sample()
        await monitor.sample()
        XCTAssertEqual(monitor.rows.map(\.id), [appID(200), appID(100)])

        monitor.pointer = { _ in NSPoint(x: 100, y: 80) }
        await monitor.sample()
        XCTAssertEqual(monitor.rows.map(\.id), [appID(200), appID(100)], "no hover event was needed to hold them")
        XCTAssertEqual(monitor.rows.last?.consumer.watts ?? 0, 7.5, accuracy: 0.001, "the numbers still update")

        monitor.pointer = { _ in NSPoint(x: 5, y: 5) }
        await monitor.sample()
        XCTAssertEqual(monitor.rows.map(\.id), [appID(100), appID(200)])
    }

    func testAReusedPIDIsADifferentRow() throws {
        func report(started: UInt64) -> EnergyReport {
            var earlier = snapshot(at: 0, energy: 0)
            var later = snapshot(at: 2, energy: 2)
            earlier.samples[200]?.started = started
            later.samples[200]?.started = started
            return EnergyAttribution.report(
                power: desktop(watts: 30), history: [earlier, later], apps: apps(started: [200: started]),
                ownPID: 900
            )
        }
        let before = report(started: 7)
        let after = report(started: 9)
        let old = try XCTUnwrap(before.consumers.first { $0.app?.pid == 200 })
        let new = try XCTUnwrap(after.consumers.first { $0.app?.pid == 200 })
        XCTAssertEqual(old.id, appID(200, started: 7))
        XCTAssertEqual(new.id, appID(200, started: 9))
        XCTAssertNotEqual(old.id, new.id, "the same pid, started at another time, is another app")

        let previous = EnergyRows.visible(report: before, paused: [:])
        let slot = try XCTUnwrap(previous.firstIndex { $0.id == old.id })
        let held = EnergyRows.visible(report: after, paused: [:], previous: previous, holdOrder: true)
        XCTAssertEqual(held[slot].id, old.id, "the slot under the pointer still belongs to the app that left")
        XCTAssertEqual(held[slot].consumer.app, ProcessIdentity(pid: 200, started: 7))
        XCTAssertEqual(held[slot].consumer.watts, 0)
        XCTAssertFalse(
            held.prefix(previous.count).contains { $0.id == new.id }, "the newcomer takes over no held slot"
        )

        let pause = PausedConsumer(consumer: old, processes: [], until: Date(timeIntervalSince1970: 60))
        let rows = EnergyRows.visible(report: after, paused: [old.id: pause])
        XCTAssertNil(rows.first { $0.id == new.id }?.pausedUntil, "a pause does not carry over to the newcomer")

        let log = SignalLog()
        let monitor = EnergyMonitor(showing: after, source: log.source(), defaults: try freshDefaults())
        let controller = SystemController(energy: monitor)
        var page = EnergyNavigation(isOpen: true, target: .consumer(old.id))
        XCTAssertFalse(page.handle(.delete, controller: controller), "focus on the old app quits nothing")
        XCTAssertTrue(page.handle(.space, controller: controller))
        XCTAssertTrue(log.quits.isEmpty)
        XCTAssertTrue(log.signals.isEmpty)
        XCTAssertTrue(monitor.paused.isEmpty)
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
        report.consumers = [consumer("app:200", watts: 5, app: 200, canControl: true)]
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

    func testPauseTargetsAreTheAppsOwnBundledTree() {
        let table = SignalLog.table
        func family(of pid: pid_t, started: UInt64 = 7, own: pid_t = 900) -> [pid_t] {
            PauseTargets.family(
                of: ProcessIdentity(pid: pid, started: started), bundlePath: SignalLog.bundles[pid], in: table,
                otherApps: [260, 300], ownPID: own, path: { SignalLog.paths[$0] }
            ).map(\.pid)
        }
        XCTAssertEqual(
            family(of: 200), [200, 210, 220],
            "no terminal session, shell, tool, agent, other app, or service macOS started"
        )
        XCTAssertEqual(family(of: 200, own: 210), [200], "never Toggle, nor anything reached through it")
        XCTAssertEqual(family(of: 200, own: 200), [])
        XCTAssertEqual(family(of: 200, started: 99), [], "the pid belongs to something else now")
        XCTAssertEqual(family(of: 1), [])
        XCTAssertEqual(family(of: 230), [], "attached to a terminal")
        XCTAssertEqual(family(of: 300), [300], "no bundle, so only the app itself")
    }

    func testPauseStopsParentsFirstAndWakesChildrenFirst() throws {
        let log = SignalLog()
        let defaults = try freshDefaults()
        let monitor = EnergyMonitor(source: log.source(), defaults: defaults)
        let target = consumer("app:200", watts: 5, app: 200, canControl: true)
        let now = Date(timeIntervalSince1970: 1000)
        monitor.pause(target, now: now)
        XCTAssertEqual(log.signals, [.init(200, SIGSTOP), .init(210, SIGSTOP), .init(220, SIGSTOP)])
        XCTAssertEqual(monitor.paused["app:200"]?.until, now.addingTimeInterval(60))
        XCTAssertEqual(monitor.rows.first?.pausedUntil, now.addingTimeInterval(60))
        XCTAssertEqual(saved(in: defaults), [200, 210, 220])

        monitor.pause(target, now: now)
        XCTAssertEqual(log.signals.count, 3, "a second pause does nothing")

        log.reset()
        monitor.resume("app:200")
        XCTAssertEqual(log.signals, [.init(220, SIGCONT), .init(210, SIGCONT), .init(200, SIGCONT)])
        XCTAssertTrue(monitor.paused.isEmpty)
        XCTAssertNil(defaults.data(forKey: EnergyMonitor.pausedKey))
    }

    func testPauseLeavesWhatWasAlreadySuspendedAlone() throws {
        let log = SignalLog()
        log.suspend(210)
        let defaults = try freshDefaults()
        let monitor = EnergyMonitor(source: log.source(), defaults: defaults)
        monitor.pause(consumer("app:200", watts: 5, app: 200, canControl: true))
        XCTAssertEqual(log.signals, [.init(200, SIGSTOP), .init(220, SIGSTOP)])
        XCTAssertEqual(saved(in: defaults), [200, 220])
        log.reset()
        monitor.resume("app:200")
        XCTAssertEqual(log.signals, [.init(220, SIGCONT), .init(200, SIGCONT)], "the user's own stop stays in force")
        XCTAssertTrue(log.isSuspended(210))

        log.suspend(300)
        log.suspend(200)
        log.reset()
        monitor.pause(consumer("app:300", watts: 5, app: 300, canControl: true))
        monitor.pause(consumer("app:200", watts: 5, app: 200, canControl: true))
        XCTAssertTrue(log.signals.isEmpty, "an app someone else suspended is not paused, helpers included")
        XCTAssertFalse(monitor.isPaused("app:300"), "nothing was stopped, so nothing is paused")
        XCTAssertFalse(monitor.isPaused("app:200"))
        XCTAssertNil(defaults.data(forKey: EnergyMonitor.pausedKey))
    }

    func testHelpersAreNotTouchedUntilTheAppIsSeenStopped() throws {
        let target = consumer("app:200", watts: 5, app: 200, canControl: true)
        let refused = SignalLog()
        refused.refuse(200)
        var defaults = try freshDefaults()
        var monitor = EnergyMonitor(source: refused.source(), defaults: defaults)
        monitor.pause(target)
        XCTAssertEqual(refused.signals, [.init(200, SIGSTOP)], "the stop failed, so no helper was touched")
        XCTAssertTrue(monitor.paused.isEmpty)
        XCTAssertTrue(monitor.rows.allSatisfy { $0.pausedUntil == nil })
        XCTAssertNil(defaults.data(forKey: EnergyMonitor.pausedKey))

        let ignored = SignalLog()
        ignored.shrug(200)
        defaults = try freshDefaults()
        monitor = EnergyMonitor(source: ignored.source(), defaults: defaults)
        monitor.pause(target)
        XCTAssertEqual(
            ignored.signals, [.init(200, SIGSTOP), .init(200, SIGCONT)],
            "accepted but never seen stopped, so it is taken back and no helper was touched"
        )
        XCTAssertTrue(monitor.paused.isEmpty)
        XCTAssertNil(defaults.data(forKey: EnergyMonitor.pausedKey))

        let unseen = SignalLog()
        unseen.blind(200)
        monitor = EnergyMonitor(source: unseen.source(), defaults: try freshDefaults())
        monitor.pause(target)
        XCTAssertTrue(unseen.signals.isEmpty, "an app that cannot be looked up is not stopped")

        let partial = SignalLog()
        partial.refuse(210)
        defaults = try freshDefaults()
        monitor = EnergyMonitor(source: partial.source(), defaults: defaults)
        monitor.pause(target)
        XCTAssertEqual(partial.signals, [.init(200, SIGSTOP), .init(210, SIGSTOP), .init(220, SIGSTOP)])
        XCTAssertEqual(saved(in: defaults), [200, 220], "a helper that would not stop is not on record")
        XCTAssertTrue(monitor.isPaused("app:200"), "the app itself is stopped, so the pause stands")
    }

    func testPauseRefusesProtectedTargets() throws {
        let log = SignalLog()
        let monitor = EnergyMonitor(source: log.source(), defaults: try freshDefaults())
        monitor.pause(consumer("agent:Claude Code", watts: 5))
        monitor.pause(consumer("app:200", watts: 5, app: 200))
        monitor.pause(consumer("app:230", watts: 5, app: 230, canControl: true))
        XCTAssertTrue(log.signals.isEmpty)
        XCTAssertTrue(monitor.paused.isEmpty)
    }

    func testPauseAndQuitIgnoreAReusedPID() throws {
        let log = SignalLog()
        let defaults = try freshDefaults()
        let monitor = EnergyMonitor(source: log.source(), defaults: defaults)
        let stale = EnergyConsumer(
            id: "app:200", kind: .app, name: "Browser", watts: 5,
            app: ProcessIdentity(pid: 200, started: 3), canControl: true
        )
        monitor.pause(stale)
        monitor.quit(stale)
        XCTAssertTrue(log.signals.isEmpty, "the row is about a process that no longer has this pid")
        XCTAssertTrue(log.quits.isEmpty)
        XCTAssertNil(defaults.data(forKey: EnergyMonitor.pausedKey))

        log.restart(210)
        monitor.pause(consumer("app:200", watts: 5, app: 200, canControl: true))
        XCTAssertEqual(
            log.signals, [.init(200, SIGSTOP), .init(220, SIGSTOP)], "a helper replaced after the scan is skipped"
        )
        XCTAssertEqual(saved(in: defaults), [200, 220])
    }

    func testAPIDReusedWhileThePauseIsSavedIsNotStopped() throws {
        let log = SignalLog()
        let defaults = try freshDefaults()
        let monitor = EnergyMonitor(source: log.source(), defaults: defaults)
        log.restart(200, afterLooks: 1)
        monitor.pause(consumer("app:200", watts: 5, app: 200, canControl: true))
        XCTAssertTrue(log.signals.isEmpty, "it was the app when checked, and something else once the record was saved")
        XCTAssertTrue(monitor.paused.isEmpty)
        XCTAssertNil(defaults.data(forKey: EnergyMonitor.pausedKey))
    }

    func testAStopThatLandsOnAReplacementIsUndone() async throws {
        let log = SignalLog()
        let defaults = try freshDefaults()
        let monitor = EnergyMonitor(source: log.source(), defaults: defaults)
        monitor.retryInterval = .milliseconds(20)
        log.restartWhenStopped(200)
        monitor.pause(consumer("app:200", watts: 5, app: 200, canControl: true))
        XCTAssertEqual(
            log.signals, [.init(200, SIGSTOP), .init(200, SIGCONT)],
            "the pid changed hands between the check and the signal, so the newcomer is let go at once"
        )
        XCTAssertFalse(log.isSuspended(200))
        XCTAssertTrue(monitor.paused.isEmpty, "and no helper was touched")
        XCTAssertNil(defaults.data(forKey: EnergyMonitor.pausedKey))

        let stuck = SignalLog()
        let record = try freshDefaults()
        let other = EnergyMonitor(source: stuck.source(), defaults: record)
        other.retryInterval = .milliseconds(20)
        stuck.restartWhenStopped(200)
        stuck.jam(200)
        other.pause(consumer("app:200", watts: 5, app: 200, canControl: true))
        XCTAssertEqual(saved(in: record), [200], "a newcomer that does not wake is on record until it does")
        stuck.allow()
        try await waitUntil { record.data(forKey: EnergyMonitor.pausedKey) == nil }
        XCTAssertFalse(stuck.isSuspended(200))
    }

    func testActionsAskTheAppListAgain() throws {
        let target = consumer("app:200", watts: 5, app: 200, canControl: true)
        func entry(started: UInt64?, regular: Bool = true, bundleID: String = "org.example.browser") -> RunningAppInfo {
            RunningAppInfo(
                pid: 200, name: "Browser", bundleID: bundleID, regular: regular, background: false,
                bundlePath: SignalLog.bundles[200], started: started
            )
        }
        let cases: [(String, [RunningAppInfo])] = [
            ("the entry is about a later process", [entry(started: 99)]),
            ("the entry could not be checked", [entry(started: nil)]),
            ("the app left the list", []),
            ("the app is no longer a regular app", [entry(started: 7, regular: false)]),
            ("the app is protected", [entry(started: 7, bundleID: "com.apple.finder")]),
        ]
        for (reason, apps) in cases {
            let log = SignalLog()
            log.list(apps)
            let defaults = try freshDefaults()
            let monitor = EnergyMonitor(source: log.source(), defaults: defaults)
            monitor.pause(target)
            monitor.quit(target)
            XCTAssertTrue(log.signals.isEmpty, reason)
            XCTAssertTrue(log.quits.isEmpty, reason)
            XCTAssertNil(defaults.data(forKey: EnergyMonitor.pausedKey), reason)
        }
        let log = SignalLog()
        log.list([entry(started: 7)])
        let monitor = EnergyMonitor(source: log.source(), defaults: try freshDefaults())
        monitor.quit(target)
        XCTAssertEqual(log.quits, [200], "the same entry, still about this process, may be quit")
    }

    func testQuitWaitsUntilThePausedAppIsRunningAgain() async throws {
        let target = consumer("app:200", watts: 5, app: 200, canControl: true)
        let log = SignalLog()
        let monitor = EnergyMonitor(source: log.source(), defaults: try freshDefaults())
        monitor.retryInterval = .milliseconds(20)
        monitor.pause(target)
        log.refuse(200)
        monitor.quit(target)
        XCTAssertTrue(log.quits.isEmpty, "the wake-up was refused, and a frozen app cannot answer a quit")
        XCTAssertTrue(monitor.isPaused("app:200"))
        XCTAssertTrue(log.isSuspended(200))
        log.allow()
        try await waitUntil { monitor.paused.isEmpty }
        monitor.quit(target)
        XCTAssertEqual(log.quits, [200])

        let partial = SignalLog()
        let other = EnergyMonitor(source: partial.source(), defaults: try freshDefaults())
        other.retryInterval = .milliseconds(20)
        other.pause(target)
        partial.jam(210)
        other.quit(target)
        XCTAssertFalse(partial.isSuspended(200))
        XCTAssertTrue(partial.quits.isEmpty, "a helper is still frozen, so the recovery is not over")
        partial.allow()
        try await waitUntil { other.paused.isEmpty }
        other.quit(target)
        XCTAssertEqual(partial.quits, [200])

        let frozen = SignalLog()
        frozen.suspend(300)
        EnergyMonitor(source: frozen.source(), defaults: try freshDefaults())
            .quit(consumer("app:300", watts: 5, app: 300, canControl: true))
        XCTAssertTrue(frozen.quits.isEmpty, "an app someone else suspended is not asked either")
    }

    func testResumeSkipsAProcessThatWasReplaced() throws {
        let log = SignalLog()
        let monitor = EnergyMonitor(source: log.source(), defaults: try freshDefaults())
        monitor.pause(consumer("app:200", watts: 5, app: 200, canControl: true))
        log.restart(210)
        log.reset()
        monitor.resume("app:200")
        XCTAssertEqual(log.signals, [.init(220, SIGCONT), .init(200, SIGCONT)])
        XCTAssertTrue(monitor.paused.isEmpty)
    }

    func testAFailedWakeStaysOnRecordUntilItSucceeds() async throws {
        let log = SignalLog()
        let defaults = try freshDefaults()
        let monitor = EnergyMonitor(source: log.source(), defaults: defaults)
        monitor.retryInterval = .milliseconds(20)
        monitor.pause(consumer("app:200", watts: 5, app: 200, canControl: true))
        log.refuse(210)
        log.jam(220)
        monitor.resume("app:200")
        XCTAssertEqual(monitor.paused["app:200"]?.processes.map(\.pid), [210, 220], "refused, or still stopped")
        XCTAssertNotNil(monitor.rows.first?.pausedUntil, "the row does not claim the app is running")
        XCTAssertEqual(saved(in: defaults), [210, 220], "a relaunch could still undo it")

        monitor.resumeAll()
        XCTAssertEqual(saved(in: defaults), [210, 220], "quitting Toggle does not forget it either")

        log.allow()
        try await waitUntil { monitor.paused.isEmpty }
        XCTAssertFalse(log.isSuspended(210))
        XCTAssertFalse(log.isSuspended(220))
        XCTAssertNil(defaults.data(forKey: EnergyMonitor.pausedKey))
    }

    func testAFailedLookupIsNotTakenForAnExit() async throws {
        let log = SignalLog()
        let defaults = try freshDefaults()
        let monitor = EnergyMonitor(source: log.source(), defaults: defaults)
        monitor.retryInterval = .milliseconds(20)
        monitor.pause(consumer("app:200", watts: 5, app: 200, canControl: true))
        log.reset()
        for pid in [200, 210, 220] as [pid_t] { log.blind(pid) }
        await monitor.sample()
        XCTAssertTrue(monitor.isPaused("app:200"), "nothing is known to have exited, so the pause stands")
        XCTAssertTrue(log.signals.isEmpty)
        log.see(200)
        log.see(220)

        monitor.resume("app:200")
        XCTAssertEqual(log.signals, [.init(220, SIGCONT), .init(200, SIGCONT)], "nothing is sent to an unverified pid")
        XCTAssertEqual(monitor.paused["app:200"]?.processes.map(\.pid), [210], "and it is not forgotten either")
        XCTAssertNotNil(monitor.rows.first?.pausedUntil)
        XCTAssertEqual(saved(in: defaults), [210])
        XCTAssertTrue(log.isSuspended(210))

        monitor.resumeAll()
        XCTAssertEqual(saved(in: defaults), [210])

        log.see(210)
        try await waitUntil { monitor.paused.isEmpty }
        XCTAssertFalse(log.isSuspended(210))
        XCTAssertNil(defaults.data(forKey: EnergyMonitor.pausedKey))
    }

    func testRecoveryWaitsOutAFailedLookup() async throws {
        let defaults = try freshDefaults()
        let first = SignalLog()
        EnergyMonitor(source: first.source(), defaults: defaults)
            .pause(consumer("app:200", watts: 5, app: 200, canControl: true))
        XCTAssertEqual(saved(in: defaults), [200, 210, 220])

        let second = SignalLog()
        for pid in [200, 210, 220] as [pid_t] { second.suspend(pid) }
        second.blind(200)
        second.vanish(220)
        let relaunched = EnergyMonitor(source: second.source(), defaults: defaults)
        relaunched.retryInterval = .milliseconds(20)
        relaunched.recover()
        XCTAssertEqual(second.signals, [.init(210, SIGCONT)], "one exited, one could not be looked up")
        XCTAssertEqual(saved(in: defaults), [200], "only the confirmed exit is forgotten")
        XCTAssertTrue(second.isSuspended(200))

        second.see(200)
        try await waitUntil { defaults.data(forKey: EnergyMonitor.pausedKey) == nil }
        XCTAssertFalse(second.isSuspended(200))
        XCTAssertEqual(second.signals.last, .init(200, SIGCONT))
    }

    func testStandingTellsAnExitFromAFailedLookup() {
        let process = ProcessIdentity(pid: 200, started: 7)
        XCTAssertEqual(
            ProcessStanding(.found(ProcessState(started: 7, stopped: true)), for: process), .current(stopped: true)
        )
        XCTAssertEqual(ProcessStanding(.found(ProcessState(started: 9, stopped: false)), for: process), .gone)
        XCTAssertEqual(ProcessStanding(.gone, for: process), .gone)
        XCTAssertEqual(ProcessStanding(.unknown, for: process), .unknown)
        XCTAssertEqual(ProcessEnergy.state(of: 99_999_999), .gone)
        XCTAssertNotEqual(ProcessEnergy.state(of: 1), .gone, "a process that may not be readable is never called exited")
    }

    func testQuitWakesTheAppBeforeAskingItToQuit() throws {
        let log = SignalLog()
        let monitor = EnergyMonitor(source: log.source(), defaults: try freshDefaults())
        let target = consumer("app:300", watts: 5, app: 300, canControl: true)
        monitor.pause(target)
        monitor.quit(target)
        XCTAssertEqual(log.signals, [.init(300, SIGSTOP), .init(300, SIGCONT)])
        XCTAssertEqual(log.quits, [300])
        monitor.quit(consumer("agent:Claude Code", watts: 5))
        XCTAssertEqual(log.quits, [300])
    }

    func testAnInterruptedPauseIsUndoneOnTheNextLaunch() async throws {
        let defaults = try freshDefaults()
        let first = SignalLog()
        let crashed = EnergyMonitor(source: first.source(), defaults: defaults)
        crashed.pause(consumer("app:200", watts: 5, app: 200, canControl: true))

        let second = SignalLog()
        for pid in [200, 210, 220] as [pid_t] { second.suspend(pid) }
        second.restart(210)
        second.refuse(200)
        let relaunched = EnergyMonitor(source: second.source(), defaults: defaults)
        relaunched.retryInterval = .milliseconds(20)
        relaunched.recover()
        XCTAssertEqual(second.signals, [.init(220, SIGCONT), .init(200, SIGCONT)])
        XCTAssertEqual(saved(in: defaults), [200], "what did not wake is still on record")

        second.allow()
        try await waitUntil { defaults.data(forKey: EnergyMonitor.pausedKey) == nil }
        XCTAssertFalse(second.isSuspended(200))
        let sent = second.signals.count
        relaunched.recover()
        XCTAssertEqual(second.signals.count, sent)
    }

    func testQuittingToggleWakesEverything() throws {
        let log = SignalLog()
        let monitor = EnergyMonitor(source: log.source(), defaults: try freshDefaults())
        monitor.pause(consumer("app:200", watts: 5, app: 200, canControl: true))
        monitor.pause(consumer("app:300", watts: 5, app: 300, canControl: true))
        log.reset()
        monitor.resumeAll()
        XCTAssertEqual(
            Set(log.signals),
            [.init(200, SIGCONT), .init(210, SIGCONT), .init(220, SIGCONT), .init(300, SIGCONT)]
        )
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
        source.processes = { _ in feed.next() }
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
        source.processes = { _ in feed.next() }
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

    func testClosingRightAwayReadsAndPublishesNothing() async throws {
        let feed = SnapshotFeed([snapshot(at: 0, energy: 0)])
        var source = SignalLog().source()
        source.processes = { _ in feed.next() }
        let monitor = EnergyMonitor(source: source, defaults: try freshDefaults())
        monitor.setVisible(true)
        monitor.setVisible(false)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(feed.served, 0)
        XCTAssertNil(monitor.report)
    }

    func testAReadInFlightWhenThePanelClosesIsDropped() async throws {
        let feed = SnapshotFeed([snapshot(at: 0, energy: 0)])
        let gate = Gate()
        var source = SignalLog().source()
        source.processes = { _ in
            let snapshot = feed.next()
            gate.wait()
            return snapshot
        }
        let monitor = EnergyMonitor(source: source, defaults: try freshDefaults())
        monitor.setVisible(true)
        try await waitUntil { feed.served == 1 }
        monitor.setVisible(false)
        gate.open()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(monitor.report, "a reading that lands after the close is thrown away")
        XCTAssertTrue(monitor.rows.isEmpty)
        XCTAssertEqual(feed.served, 1)

        await monitor.sample()
        XCTAssertNotNil(monitor.report, "and the next visit starts clean")
    }

    func testClosingDuringThePowerReadStartsNoScan() async throws {
        let feed = SnapshotFeed([snapshot(at: 0, energy: 0)])
        let gate = Gate()
        let entered = Gate()
        var source = SignalLog().source()
        source.power = {
            entered.open()
            gate.wait()
            return PowerReading()
        }
        source.processes = { _ in feed.next() }
        let monitor = EnergyMonitor(source: source, defaults: try freshDefaults())
        monitor.setVisible(true)
        try await waitUntil { entered.isOpen }
        monitor.setVisible(false)
        gate.open()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(feed.served, 0, "the processes are not scanned for a panel that already closed")
        XCTAssertNil(monitor.report)
    }

    func testPageLaysOutEveryState() throws {
        _ = NSApplication.shared
        var power = PowerReading()
        power.watts = 30
        var report = EnergyReport(power: power, agentWatts: 4, appWatts: 6, systemWatts: 20, measured: true)
        report.consumers = [
            consumer("agent:Claude Code", watts: 4),
            consumer("app:200", watts: 6, app: 200, canControl: true),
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
        XCTAssertEqual(ProcessEnergy.state(of: getpid()), .found(ProcessState(started: own.started, stopped: false)))
        XCTAssertFalse(own.name.isEmpty)
        XCTAssertFalse(own.stopped)
        XCTAssertLessThanOrEqual(own.started, snapshot.stamp, "a start time and a scan time share one clock")
        XCTAssertEqual(ProcessEnergy.path(of: getpid()).map { $0.hasPrefix("/") }, true)
        let light = ProcessEnergy.snapshot(energy: false)
        XCTAssertNil(light.samples[getpid()]?.energy)
        XCTAssertEqual(light.samples[getpid()]?.started, own.started)
        _ = ProcessEnergy.power()
    }

    func testLivePauseStopsAndResumesARealProcess() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        let pid = child.processIdentifier
        defer {
            kill(pid, SIGCONT)
            child.terminate()
        }
        guard case .found(let state) = ProcessEnergy.state(of: pid) else {
            return XCTFail("the child could not be looked up")
        }
        var source = EnergySource.live
        source.apps = {
            [RunningAppInfo(
                pid: pid, name: "sleep", bundleID: nil, regular: true, background: false, started: state.started
            )]
        }
        let monitor = EnergyMonitor(source: source, defaults: try freshDefaults())
        let identity = ProcessIdentity(pid: pid, started: state.started)
        let target = EnergyConsumer(
            id: "app:\(pid)", kind: .app, name: "sleep", watts: 1, app: identity, canControl: true
        )
        let attached = ProcessEnergy.snapshot(energy: false).samples[pid]?.terminal ?? false
        try XCTSkipIf(attached, "run from a terminal, where a pause rightly does nothing")

        var stale = target
        stale.app?.started += 1
        monitor.pause(stale)
        XCTAssertFalse(monitor.isPaused(target.id), "a different start time is a different process")

        monitor.pause(target)
        XCTAssertEqual(monitor.paused[target.id]?.processes, [identity])
        try await waitForStatus(of: pid, Self.stopped)
        monitor.resume(target.id)
        try await waitForStatus(of: pid, Self.running)
        try await waitUntil { monitor.paused.isEmpty }

        kill(pid, SIGSTOP)
        try await waitForStatus(of: pid, Self.stopped)
        monitor.pause(target)
        XCTAssertFalse(monitor.isPaused(target.id), "already suspended by someone else")
        monitor.resumeAll()
        try await waitForStatus(of: pid, Self.stopped)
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

    private func saved(in defaults: UserDefaults) -> [pid_t] {
        let data = defaults.data(forKey: EnergyMonitor.pausedKey) ?? Data()
        return ((try? JSONDecoder().decode([ProcessIdentity].self, from: data)) ?? []).map(\.pid).sorted()
    }

    nonisolated private func desktop(watts: Double) -> PowerReading {
        var reading = PowerReading()
        reading.watts = watts
        return reading
    }

    private func appID(_ pid: pid_t, started: UInt64 = 7) -> String {
        EnergyConsumer.appID(ProcessIdentity(pid: pid, started: started))
    }

    private func consumer(
        _ id: String, watts: Double, app: pid_t? = nil, canControl: Bool = false
    ) -> EnergyConsumer {
        EnergyConsumer(
            id: id, kind: id.hasPrefix("agent") ? .agent : .app, name: id, watts: watts,
            app: app.map { ProcessIdentity(pid: $0, started: 7) }, canControl: canControl
        )
    }

    private var apps: [RunningAppInfo] { apps() }

    /// Each entry was checked against a process that started at 7, unless told otherwise.
    private func apps(started: [pid_t: UInt64] = [:], unchecked: Set<pid_t> = []) -> [RunningAppInfo] {
        let rows: [(pid_t, String, String, Bool, Bool)] = [
            (100, "Terminal", "com.apple.Terminal", true, false),
            (200, "Browser", "org.example.browser", true, false),
            (400, "Helper", "org.example.helper", false, true),
            (500, "Finder", "com.apple.finder", true, false),
            (600, "Menu Extra", "org.example.menu", false, false),
            (700, "Claude", "com.anthropic.claudefordesktop", true, false),
            (800, "Codex", "com.openai.codex", true, false),
            (900, "Toggle", "org.example.toggle", false, false),
        ]
        return rows.map { pid, name, bundleID, regular, background in
            RunningAppInfo(
                pid: pid, name: name, bundleID: bundleID, regular: regular, background: background,
                started: unchecked.contains(pid) ? nil : started[pid] ?? 7
            )
        }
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
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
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

/// Holds a read until the test lets it finish. Once open it stays open.
private final class Gate: @unchecked Sendable {
    private let condition = NSCondition()
    private var opened = false

    var isOpen: Bool { condition.lock(); defer { condition.unlock() }; return opened }

    func wait() {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(5)
        while !opened, condition.wait(until: deadline) {}
    }

    func open() {
        condition.lock()
        opened = true
        condition.broadcast()
        condition.unlock()
    }
}

/// A small machine that records what a monitor did to it. A browser runs two
/// helpers from its own bundle, and around them sits everything a pause must
/// leave alone.
private final class SignalLog: @unchecked Sendable {
    static let bundles: [pid_t: String] = [200: "/Applications/Browser.app"]

    static let paths: [pid_t: String] = [
        200: "/Applications/Browser.app/Contents/MacOS/Browser",
        210: "/Applications/Browser.app/Contents/Helpers/Browser Helper",
        220: "/Applications/Browser.app/Contents/Helpers/Browser Helper",
        230: "/Applications/Browser.app/Contents/Helpers/shell",
        231: "/Applications/Browser.app/Contents/Helpers/tool",
        240: "/bin/bash",
        241: "/usr/bin/git",
        250: "/Applications/Browser.app/Contents/Helpers/claude",
        251: "/Applications/Browser.app/Contents/Helpers/tool",
        260: "/Applications/Browser.app/Contents/Helpers/Viewer.app/Contents/MacOS/Viewer",
        270: "/Applications/Browser.app/Contents/XPCServices/Service.xpc/Contents/MacOS/Service",
        280: "/Applications/Browser.app.backup/tool",
        300: "/Applications/Editor.app/Contents/MacOS/Editor",
    ]

    static let table: ProcessSnapshot = {
        let rows: [(pid_t, pid_t, String, Bool)] = [
            (200, 1, "Browser", false),
            (210, 200, "Browser Helper", false),
            (220, 210, "Browser Helper", false),
            (230, 200, "zsh", true),
            (231, 230, "tool", true),
            (240, 200, "bash", false),
            (241, 240, "git", false),
            (250, 200, "claude", false),
            (251, 250, "tool", false),
            (260, 200, "Viewer", false),
            (270, 1, "Service", false),
            (280, 200, "tool", false),
            (300, 1, "Editor", false),
        ]
        var samples: [pid_t: ProcessSample] = [:]
        for (pid, parent, name, terminal) in rows {
            samples[pid] = ProcessSample(
                pid: pid, parent: parent, responsible: 200, started: 7, name: name, energy: nil,
                terminal: terminal
            )
        }
        return ProcessSnapshot(time: 0, samples: samples)
    }()

    private let lock = NSLock()
    private var sent: [SentSignal] = []
    private var quit: [pid_t] = []
    private var restarted = Set<pid_t>()
    private var suspended = Set<pid_t>()
    private var refused = Set<pid_t>()
    private var jammed = Set<pid_t>()
    private var shrugged = Set<pid_t>()
    private var blinded = Set<pid_t>()
    private var vanished = Set<pid_t>()
    private var looks: [pid_t: Int] = [:]
    private var restartAfter: [pid_t: Int] = [:]
    private var restartOnStop = Set<pid_t>()
    private var listed: [RunningAppInfo]?

    var signals: [SentSignal] { lock.lock(); defer { lock.unlock() }; return sent }
    var quits: [pid_t] { lock.lock(); defer { lock.unlock() }; return quit }

    func reset() { lock.lock(); sent = []; lock.unlock() }
    func restart(_ pid: pid_t) { lock.lock(); restarted.insert(pid); lock.unlock() }
    /// The pid is handed to another process once it has been looked up this many times.
    func restart(_ pid: pid_t, afterLooks count: Int) { lock.lock(); restartAfter[pid] = count; lock.unlock() }
    /// The pid is handed to another process just before a stop reaches it.
    func restartWhenStopped(_ pid: pid_t) { lock.lock(); restartOnStop.insert(pid); lock.unlock() }
    /// Replaces the list of running apps.
    func list(_ apps: [RunningAppInfo]) { lock.lock(); listed = apps; lock.unlock() }
    func suspend(_ pid: pid_t) { lock.lock(); suspended.insert(pid); lock.unlock() }
    func isSuspended(_ pid: pid_t) -> Bool { lock.lock(); defer { lock.unlock() }; return suspended.contains(pid) }
    /// Signals to this process fail from now on.
    func refuse(_ pid: pid_t) { lock.lock(); refused.insert(pid); lock.unlock() }
    /// Signals to this process are accepted but it stays stopped.
    func jam(_ pid: pid_t) { lock.lock(); jammed.insert(pid); lock.unlock() }
    func allow() { lock.lock(); refused = []; jammed = []; lock.unlock() }
    /// A stop sent to this process is accepted and then has no effect.
    func shrug(_ pid: pid_t) { lock.lock(); shrugged.insert(pid); lock.unlock() }
    /// Looking this process up fails, which says nothing about whether it is still there.
    func blind(_ pid: pid_t) { lock.lock(); blinded.insert(pid); lock.unlock() }
    func see(_ pid: pid_t) { lock.lock(); blinded.remove(pid); lock.unlock() }
    /// This process has exited.
    func vanish(_ pid: pid_t) { lock.lock(); vanished.insert(pid); lock.unlock() }

    func source() -> EnergySource {
        EnergySource(
            supported: true,
            hasBattery: false,
            power: { PowerReading() },
            processes: { _ in Self.table },
            apps: { [self] in
                lock.lock()
                defer { lock.unlock() }
                return listed ?? [
                    RunningAppInfo(
                        pid: 200, name: "Browser", bundleID: "org.example.browser", regular: true,
                        background: false, bundlePath: Self.bundles[200], started: 7
                    ),
                    RunningAppInfo(
                        pid: 260, name: "Viewer", bundleID: "org.example.viewer", regular: true,
                        background: false, started: 7
                    ),
                    RunningAppInfo(
                        pid: 300, name: "Editor", bundleID: "org.example.editor", regular: true,
                        background: false, started: 7
                    ),
                ]
            },
            state: { [self] pid in
                lock.lock()
                defer { lock.unlock() }
                if vanished.contains(pid) { return .gone }
                if blinded.contains(pid) { return .unknown }
                looks[pid, default: 0] += 1
                if let limit = restartAfter[pid], looks[pid, default: 0] > limit { restarted.insert(pid) }
                return .found(ProcessState(started: restarted.contains(pid) ? 99 : 7, stopped: suspended.contains(pid)))
            },
            path: { Self.paths[$0] },
            signal: { [self] pid, signal in
                lock.lock()
                defer { lock.unlock() }
                sent.append(SentSignal(pid, signal))
                guard !refused.contains(pid) else { return false }
                if signal == SIGSTOP, restartOnStop.contains(pid) { restarted.insert(pid) }
                if signal == SIGSTOP {
                    if !shrugged.contains(pid) { suspended.insert(pid) }
                } else if signal == SIGCONT, !jammed.contains(pid) {
                    suspended.remove(pid)
                }
                return true
            },
            quit: { [self] app in
                lock.lock()
                quit.append(app.pid)
                lock.unlock()
                return true
            },
            icon: { _ in nil }
        )
    }
}
