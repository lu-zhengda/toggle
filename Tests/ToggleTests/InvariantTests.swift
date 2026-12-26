import AppKit
import SwiftUI
import XCTest
@testable import Toggle

final class InvariantTests: XCTestCase {
    func testAllHardwareCombinationsKeepPinsAndLayoutInSync() {
        let state = TogglePanelState.standard
        for mask in 0..<128 {
            func has(_ bit: Int) -> Bool { mask & (1 << bit) != 0 }
            let available = ToggleAvailability(
                wifiAvailable: has(0), bluetoothAvailable: has(1), airPodsAvailable: has(2),
                nightShiftAvailable: has(3), trueToneAvailable: has(4), lowPowerModeAvailable: has(5),
                micMuteAvailable: has(6)
            )
            let runs = state.panelRuns(using: available)
            let ids = runs.flatMap(\.ids)
            let displayed = state.favorites + ids + state.moreActions
            XCTAssertEqual(displayed.count, Set(displayed).count)
            XCTAssertEqual(Set(displayed), Set(state.displayed(using: available) + state.favorites))
            XCTAssertEqual(available.isEnabled(.trueTone), has(4))
            XCTAssertTrue(available.isDisplayed(.trueTone))
            let grid = PanelFocusMap.grid(runs: runs, collapsed: []).includingFavorites(state.favorites)
            let list = PanelFocusMap.list(ids: ids).includingFavorites(state.favorites)
            let tiles = grid.rows.flatMap { $0 }.filter { if case .tile = $0 { true } else { false } }
            XCTAssertEqual(tiles, list.rows.flatMap { $0 })
        }
    }

    @MainActor
    func testEveryActionAndProbeObeysTheSameResourcePartition() throws {
        let keys = Set(ToggleID.allCases.map(\.actionKey) + SystemController.liveProbes(preferredAirPodsID: nil).map(\.key))
        let groups: [Set<String>] = [
            ["audio", "mute", "audioInput", "micMute", "airPods", "bluetooth"],
            ["desktopIcons", "hiddenFiles", "fileExtensions", "presentation", "eject", "emptyTrash"],
            ["wifi", "airDrop"],
        ]
        for key in keys {
            let conflicts = groups.first { $0.contains(key) } ?? [key]
            var epoch = ProbeEpoch()
            let snapshot = epoch
            epoch.invalidate(ProbeEpoch.keysRetired(byAction: key))
            for other in keys {
                let independent = !conflicts.contains(other)
                XCTAssertEqual(ActionGate.accepts(other, while: [key]), independent, "\(key) / \(other)")
                XCTAssertEqual(epoch.acceptsResource(other, since: snapshot), independent, "\(key) / \(other)")
            }
        }
        for setting in SceneSettingKey.allCases where setting != .keepAwake {
            let id = try XCTUnwrap(ToggleID(rawValue: setting.rawValue))
            XCTAssertEqual(ToggleID.control(for: id.actionKey), id)
            for timer in setting.conflictingTemporaryIDs {
                XCTAssertFalse(ActionGate.accepts(id.actionKey, while: [timer.actionKey]))
            }
        }
    }

    func testEveryRecordedModifierCombinationRoundTrips() throws {
        let flags: [NSEvent.ModifierFlags] = [.shift, .command, .option, .control]
        for mask in 0..<16 {
            let selected = flags.indices.reduce(into: NSEvent.ModifierFlags()) { value, index in
                if mask & (1 << index) != 0 { value.insert(flags[index]) }
            }
            let reserved: [NSEvent.ModifierFlags] = [[], .command, .shift]
            for (code, key) in [(UInt16(17), "t"), (18, "1"), (49, " ")] {
                let choice = PanelShortcut(code: code, flags: selected, characters: key)
                XCTAssertEqual(choice != nil, !reserved.contains(selected))
                if let choice {
                    let data = try JSONEncoder().encode(choice)
                    XCTAssertEqual(try JSONDecoder().decode(PanelShortcut.self, from: data), choice)
                }
            }
        }
    }

    @MainActor
    func testControlGlyphsAreDistinctAndAvailableInBothStates() {
        for enabled in [false, true] {
            var seen: [ToggleSymbol] = []
            for id in ToggleID.allCases {
                let symbol = id.symbol(isOn: enabled)
                XCTAssertFalse(seen.contains(symbol), id.title)
                seen.append(symbol)
                if case .system(let name) = symbol {
                    XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
                }
            }
        }
        for size in [14, 20, 32] {
            let rect = CGRect(x: 1, y: 2, width: size, height: size)
            for path in [BluetoothShape().path(in: rect), AirDropArcs().path(in: rect), AirDropTriangle().path(in: rect)] {
                XCTAssertFalse(path.isEmpty)
                XCTAssertTrue(rect.contains(path.boundingRect))
            }
        }
    }

    func testAutomationRequiresBothTargetsToGrantAccess() {
        let states: [Int32] = [0, AutomationAccess.notPermittedStatus, AutomationAccess.consentRequiredStatus, -1]
        for systemEvents in states {
            for finder in states {
                let status = AutomationPermission.resolve([systemEvents, finder])
                XCTAssertEqual(AutomationAccess.from(status: status) == .allowed, systemEvents == 0 && finder == 0)
            }
        }
    }

    func testLowPowerProbeChecksCustomProfilesOnlyWhenLiveKeyIsAbsent() {
        for live in ["lowpowermode 0", "lowpowermode 1", "sleep 10"] {
            var calls: [[String]] = []
            let supported = LowPowerMode.isSupported { args in
                calls.append(args)
                return args == ["-g"] ? live : "Battery Power:\n lowpowermode 0"
            }
            XCTAssertTrue(supported)
            XCTAssertEqual(calls, live == "sleep 10" ? [["-g"], ["-g", "custom"]] : [["-g"]])
        }
        XCTAssertFalse(LowPowerMode.isSupported { _ in "sleep 10" })
    }
}
