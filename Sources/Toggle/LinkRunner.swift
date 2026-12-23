import AppKit
import SwiftUI

/// Runs a bounded batch in arrival order, waiting for launch recovery and
/// any edits to the same resource before reading each control.
@MainActor
final class LinkRunner {
    static let enabledKey = "linksEnabled"

    static let defaultEnabled = false
    static let capacity = 16

    private let confirm: @MainActor (String) -> Bool
    private var pending = 0
    private var overflowReported = false
    private let controller: SystemController
    private let defaults: UserDefaults
    private let probes: [RefreshProbe]?
    private let patienceNanoseconds: UInt64
    private var tail: Task<Void, Never>?

    init(
        controller: SystemController,
        defaults: UserDefaults = .standard,
        probes: [RefreshProbe]? = nil,
        patienceNanoseconds: UInt64 = 20_000_000_000,
        confirm: @escaping @MainActor (String) -> Bool = { LinkRunner.showConfirmation($0) }
    ) {
        self.confirm = confirm
        self.controller = controller
        self.defaults = defaults
        self.probes = probes
        self.patienceNanoseconds = patienceNanoseconds
    }

    static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? defaultEnabled
    }

    @discardableResult
    func open(_ url: URL, after ready: Task<Void, Never>? = nil) -> Task<Void, Never>? {
        guard Self.isEnabled(in: defaults) else { return nil }
        guard pending < Self.capacity else {
            if !overflowReported {
                overflowReported = true
                controller.showFeedback("Too many links.", symbol: "link", isError: true)
            }
            return nil
        }
        pending += 1
        let previous = tail
        let task = Task { [weak self] in
            await previous?.value
            await ready?.value
            guard let self else { return }
            await self.run(url)
            self.pending -= 1
            if self.pending == 0 {
                self.tail = nil
                self.overflowReported = false
            }
        }
        tail = task
        return task
    }

    /// Pressing a control that has a timer ends the timer. That restore is
    /// awaited, so the next link in the queue reads the restored value.
    func run(_ url: URL) async {
        guard Self.isEnabled(in: defaults) else { return }
        guard let link = ToggleLink(url: url) else {
            controller.showFeedback("Unknown link.", symbol: "link", isError: true)
            return
        }
        guard let step = await prepare(link), step != .none else { return }
        let id = link.id
        if let action = step.confirmation(for: id, isOn: ToggleActions.isOn(id, controller: controller)) {
            guard confirm(action), Self.isEnabled(in: defaults) else { return }
            /// A modal alert can outlive the state it described. Never turn
            /// approval for one direction into permission for the opposite.
            guard let current = await prepare(link), current == step,
                  current.confirmation(for: id, isOn: ToggleActions.isOn(id, controller: controller)) == action
            else { return }
        }
        await apply(step, to: id)
    }

    private func prepare(_ link: ToggleLink) async -> LinkStep? {
        let id = link.id
        let result = await read(id)
        guard Self.isEnabled(in: defaults) else { return nil }
        switch result {
        case .current:
            break
        case .unreadable:
            fail("Couldn’t read \(id.title).", id)
            return nil
        case .superseded:
            fail("\(id.title) is busy.", id)
            return nil
        }
        guard controller.toggleAvailability.isEnabled(id) else {
            fail("\(id.title) unavailable.", id)
            return nil
        }
        if link.minutes != nil, controller.temporary[id]?.needsRetry == true {
            fail("Restore \(id.title) before starting another timer.", id)
            return nil
        }
        return LinkStep.plan(
            link,
            isOn: ToggleActions.isOn(id, controller: controller),
            airDropMode: controller.airDropMode,
            timed: controller.temporary[id] != nil
        )
    }

    private func apply(_ step: LinkStep, to id: ToggleID) async {
        switch step {
        case .none:
            break
        case .press:
            if controller.temporary[id] != nil {
                await controller.restoreSession(id)
            } else if id == .bluetooth {
                controller.toggleBluetooth(fromLink: true)
            } else {
                ToggleActions.trigger(id, controller: controller)
            }
        case .keepAwake(let minutes):
            controller.setKeepAwake(true, minutes: minutes)
        case .session(let setting, let minutes):
            await controller.startSession(setting, until: Date().addingTimeInterval(TimeInterval(minutes) * 60))
        case .airDrop(let mode):
            controller.setAirDrop(mode)
        }
        let start = DispatchTime.now().uptimeNanoseconds
        while controller.isBusy(id), DispatchTime.now().uptimeNanoseconds - start < patienceNanoseconds {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    /// Waits out an edit that shares the control's resource, then reads the
    /// control. A read that a new edit overtook is taken again.
    private func read(_ id: ToggleID) async -> FreshRead {
        let start = DispatchTime.now().uptimeNanoseconds
        var waited: UInt64 { DispatchTime.now().uptimeNanoseconds - start }
        while waited < patienceNanoseconds {
            guard ActionGate.accepts(id.actionKey, while: controller.busyActions) else {
                try? await Task.sleep(nanoseconds: 25_000_000)
                continue
            }
            let read = await controller.fresh(id, probes: probes)
            if read != .superseded, ActionGate.accepts(id.actionKey, while: controller.busyActions) {
                return read
            }
        }
        return .superseded
    }

    private static func showConfirmation(_ action: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(action)?"
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: action).hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func fail(_ message: String, _ id: ToggleID) {
        controller.showFeedback(message, symbol: "exclamationmark.triangle.fill", isError: true, control: id)
    }
}

struct LinkCommands: View {
    let id: ToggleID
    @AppStorage(LinkRunner.enabledKey) private var enabled = LinkRunner.defaultEnabled

    @ViewBuilder var body: some View {
        if enabled {
            let choices = LinkChoice.choices(for: id)
            if choices.count == 1, let only = choices.first {
                Button("Copy Link", systemImage: "link") { Self.copy(only) }
            } else {
                Menu("Copy Link", systemImage: "link") {
                    ForEach(choices) { choice in
                        Button(choice.title) { Self.copy(choice) }
                    }
                }
            }
        }
    }

    static func copy(_ choice: LinkChoice, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(choice.link.url, forType: .string)
    }
}
