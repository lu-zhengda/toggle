import AppKit
import XCTest
@testable import Toggle

final class SettingsWindowTests: XCTestCase {
    func testOpenCreatesOnceAndFrontsEveryTime() {
        var session = SettingsSession()
        let first = session.open()
        XCTAssertTrue(first.created)
        XCTAssertEqual(first.activationPolicy, .regular)
        XCTAssertEqual(first.activationPolicy.policy, .regular)
        XCTAssertTrue(first.activatesIgnoringOtherApps)
        XCTAssertTrue(first.makeKeyAndOrderFront)
        XCTAssertTrue(first.orderFrontRegardless)
        XCTAssertFalse(first.runsPermissionProbesSynchronously)
        XCTAssertEqual(session.policy, .regular)
        XCTAssertEqual(session.windowToken, 1)

        let second = session.open()
        XCTAssertFalse(second.created)
        XCTAssertEqual(session.windowToken, 1)
        XCTAssertTrue(second.makeKeyAndOrderFront)
        XCTAssertTrue(second.orderFrontRegardless)
        XCTAssertEqual(second.activationPolicy, .regular)

        session.close()
        XCTAssertEqual(session.policy, .accessory)
        XCTAssertEqual(session.policy.policy, .accessory)
        XCTAssertEqual(SettingsFronting.activationAfterClose, .accessory)

        let third = session.open()
        XCTAssertFalse(third.created)
        XCTAssertEqual(session.policy, .regular)
        XCTAssertEqual(session.windowToken, 1)
    }

    @MainActor
    func testPresenterReusesTheWindowAndRestoresAccessory() throws {
        _ = NSApplication.shared
        let previous = NSApp.activationPolicy()
        defer { NSApp.setActivationPolicy(previous) }
        let presenter = SettingsWindowPresenter()
        let controller = SystemController()
        let panel = TogglePanelModel(defaults: try freshDefaults())
        presenter.show(controller: controller, panel: panel)
        let window = try XCTUnwrap(presenter.window)
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        XCTAssertTrue(window.collectionBehavior.contains(.moveToActiveSpace))
        presenter.show(controller: controller, panel: panel)
        XCTAssertTrue(presenter.window === window)
        window.close()
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
        XCTAssertFalse(window.isReleasedWhenClosed)
    }

    private func freshDefaults() throws -> UserDefaults {
        let suite = "ToggleSettingsWindowTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }
}
