import AppKit
import SwiftUI

/// Applies links one at a time, in the order they arrive, each finishing
/// before the next starts. A shortcut that sends several at once gets every
/// one applied with a single outcome, where a click on a busy control would
/// be ignored.
@MainActor
final class LinkRunner {
    static let enabledKey = "linksEnabled"

    private let controller: SystemController
    private let defaults: UserDefaults
    private let probes: [RefreshProbe]?
    private let patienceNanoseconds: UInt64
    private var tail: Task<Void, Never>?

    init(
        controller: SystemController,
        defaults: UserDefaults = .standard,
        probes: [RefreshProbe]? = nil,
        patienceNanoseconds: UInt64 = 20_000_000_000
    ) {
        self.controller = controller
        self.defaults = defaults
        self.probes = probes
        self.patienceNanoseconds = patienceNanoseconds
    }

    static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }

    @discardableResult
    func open(_ url: URL, after ready: Task<Void, Never>? = nil) -> Task<Void, Never> {
        let previous = tail
        let task = Task { [weak self] in
            await previous?.value
            await ready?.value
            await self?.run(url)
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
        let id = link.id
        switch await read(id) {
        case .current:
            break
        case .unreadable:
            fail("Couldn’t read \(id.title).", id)
            return
        case .superseded:
            fail("\(id.title) is busy.", id)
            return
        }
        guard controller.toggleAvailability.isEnabled(id) else {
            fail("\(id.title) unavailable.", id)
            return
        }
        let step = LinkStep.plan(
            link,
            isOn: ToggleActions.isOn(id, controller: controller),
            airDropMode: controller.airDropMode,
            timed: controller.temporary[id] != nil
        )
        switch step {
        case .none:
            break
        case .press:
            if controller.temporary[id] != nil {
                await controller.restoreSession(id)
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
            if read != .superseded { return read }
        }
        return .superseded
    }

    private func fail(_ message: String, _ id: ToggleID) {
        controller.showFeedback(message, symbol: "exclamationmark.triangle.fill", isError: true, control: id)
    }
}

struct LinkCommands: View {
    let id: ToggleID
    @AppStorage(LinkRunner.enabledKey) private var enabled = true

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
