import AppKit
import SwiftUI

/// Runs a bounded batch in arrival order, waiting for launch recovery and
/// any edits to the same resource before reading each control.
@MainActor
final class LinkRunner {
    static let enabledKey = "linksEnabled"

    static let defaultEnabled = false
    static let capacity = 16
    nonisolated static let cancelPauseNanoseconds: UInt64 = 5_000_000_000

    private let confirm: @MainActor (LinkConfirmation) -> Bool
    private let cancelPauseNanoseconds: UInt64
    private let now: @MainActor () -> UInt64
    private var pending = 0
    private var overflowReported = false
    private var batchGeneration = 0
    private var pausedUntil: UInt64?
    private var defaultMoved = false
    private let controller: SystemController
    private let scenes: SceneController?
    private let defaults: UserDefaults
    private let probes: [RefreshProbe]?
    private let patienceNanoseconds: UInt64
    private var tail: Task<Void, Never>?

    init(
        controller: SystemController,
        scenes: SceneController? = nil,
        defaults: UserDefaults = .standard,
        probes: [RefreshProbe]? = nil,
        patienceNanoseconds: UInt64 = 20_000_000_000,
        cancelPauseNanoseconds: UInt64 = LinkRunner.cancelPauseNanoseconds,
        now: @escaping @MainActor () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
        confirm: @escaping @MainActor (LinkConfirmation) -> Bool = { LinkRunner.showConfirmation($0) }
    ) {
        self.confirm = confirm
        self.cancelPauseNanoseconds = cancelPauseNanoseconds
        self.now = now
        self.controller = controller
        self.scenes = scenes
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
        guard !isPausedAndExtendIfActive() else { return nil }
        guard pending < Self.capacity else {
            if !overflowReported {
                overflowReported = true
                controller.showFeedback("Too many links.", symbol: "link", isError: true)
            }
            return nil
        }
        pending += 1
        let generation = batchGeneration
        let previous = tail
        let task = Task { [weak self] in
            await previous?.value
            await ready?.value
            guard let self else { return }
            if self.batchGeneration == generation {
                await self.run(url, generation: generation)
            }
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
        guard !isPausedAndExtendIfActive() else { return }
        await run(url, generation: batchGeneration)
    }

    private func run(_ url: URL, generation: Int) async {
        guard Self.isEnabled(in: defaults), batchGeneration == generation else { return }
        guard let link = ToggleLink(url: url) else {
            controller.showFeedback("Unknown link.", symbol: "link", isError: true)
            return
        }
        guard let step = await prepare(link), step != .none, batchGeneration == generation else { return }
        let id = link.id
        if let confirmation = step.confirmation(for: id, isOn: ToggleActions.isOn(id, controller: controller)) {
            guard confirm(confirmation) else {
                recordCancellation()
                return
            }
            guard Self.isEnabled(in: defaults), batchGeneration == generation else { return }
            /// A modal alert can outlive the state it described. Never turn
            /// approval for one direction into permission for the opposite.
            guard let current = await prepare(link), current == step,
                  current.confirmation(for: id, isOn: ToggleActions.isOn(id, controller: controller)) == confirmation,
                  batchGeneration == generation
            else { return }
        }
        await apply(step, for: link, generation: generation)
    }

    /// A mute link means the current default device. If the default moves before
    /// the write, read the new device and plan again. The last try reports failure.
    private func applyMute(_ target: Bool, for link: ToggleLink, generation: Int) async {
        for _ in 0..<2 {
            defaultMoved = false
            ToggleActions.setMuted(target, for: link.id, controller: controller) { [weak self] in
                self?.defaultMoved = true
            }
            await waitUntilIdle(link.id)
            guard defaultMoved, batchGeneration == generation,
                  await prepare(link) == .mute(target), batchGeneration == generation else { return }
        }
        ToggleActions.setMuted(target, for: link.id, controller: controller)
        await waitUntilIdle(link.id)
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
        let muteState = ToggleActions.muteState(id, controller: controller)
        if muteState == .unavailable {
            fail("Couldn’t read \(id.title).", id)
            return nil
        }
        let step = LinkStep.plan(
            link,
            isOn: ToggleActions.isOn(id, controller: controller),
            muteState: muteState,
            airDropMode: controller.airDropMode,
            timed: controller.temporary[id] != nil
        )
        if case .session = step, let conflict = scenes?.temporaryTimerConflict(for: id) {
            fail(conflict, id)
            return nil
        }
        return step
    }

    private func apply(_ step: LinkStep, for link: ToggleLink, generation: Int) async {
        let id = link.id
        switch step {
        case .none:
            break
        case .press:
            if controller.temporary[id] != nil {
                await controller.restoreSession(id)
            } else if id == .bluetooth {
                controller.toggleBluetooth(fromLink: true) { [weak self] in
                    self?.recordCancellation()
                }
            } else if id == .emptyTrash {
                controller.emptyTrash(fromLink: true) { [weak self] in
                    self?.recordCancellation()
                }
            } else {
                ToggleActions.trigger(id, controller: controller)
            }
        case .keepAwake(let minutes):
            controller.setKeepAwake(true, minutes: minutes)
        case .session(let setting, let minutes):
            await controller.startSession(setting, until: Date().addingTimeInterval(TimeInterval(minutes) * 60))
        case .airDrop(let mode):
            controller.setAirDrop(mode)
        case .mute(let target):
            await applyMute(target, for: link, generation: generation)
        }
        await waitUntilIdle(id)
    }

    private func waitUntilIdle(_ id: ToggleID) async {
        let start = DispatchTime.now().uptimeNanoseconds
        while controller.isBusy(id), DispatchTime.now().uptimeNanoseconds - start < patienceNanoseconds {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    /// Waits out an edit that shares the control's resource, or a scene that is
    /// being applied or restored, then reads the control. A read that a new edit
    /// or scene overtook is taken again.
    private func read(_ id: ToggleID) async -> FreshRead {
        let start = DispatchTime.now().uptimeNanoseconds
        var waited: UInt64 { DispatchTime.now().uptimeNanoseconds - start }
        while waited < patienceNanoseconds {
            guard isFree(id) else {
                try? await Task.sleep(nanoseconds: 25_000_000)
                continue
            }
            let read = await controller.fresh(id, probes: probes)
            if read != .superseded, isFree(id) { return read }
        }
        return .superseded
    }

    private func isFree(_ id: ToggleID) -> Bool {
        scenes?.isBusy != true && ActionGate.accepts(id.actionKey, while: controller.busyActions)
    }

    /// Cancelling a link prompt drops everything already queued and pauses new
    /// links until the stream stays quiet for `cancelPauseNanoseconds`.
    private func recordCancellation() {
        batchGeneration += 1
        pausedUntil = pauseDeadline(from: now())
    }

    private func isPausedAndExtendIfActive() -> Bool {
        guard let pausedUntil else { return false }
        let current = now()
        if current < pausedUntil {
            self.pausedUntil = pauseDeadline(from: current)
            return true
        }
        self.pausedUntil = nil
        return false
    }

    private func pauseDeadline(from start: UInt64) -> UInt64 {
        let (sum, overflow) = start.addingReportingOverflow(cancelPauseNanoseconds)
        return overflow ? .max : sum
    }

    static func makeAlert(for confirmation: LinkConfirmation) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = confirmation.title
        let cancel = alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: confirmation.action).hasDestructiveAction = true
        configureCancelDefault(on: alert, cancelButton: cancel)
        return alert
    }

    static func configureCancelDefault(on alert: NSAlert, cancelButton: NSButton) {
        cancelButton.keyEquivalent = "\r"
        alert.layout()
        alert.window.contentView?.addSubview(EscapeToCancelView(cancelButton: cancelButton))
    }

    private static func showConfirmation(_ confirmation: LinkConfirmation) -> Bool {
        let alert = makeAlert(for: confirmation)
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func fail(_ message: String, _ id: ToggleID) {
        controller.showFeedback(message, symbol: "exclamationmark.triangle.fill", isError: true, control: id)
    }
}

/// Keeps Escape and Command-Period cancelling alerts where Cancel is the
/// default button (`"\r"`), because AppKit drops the Escape equivalent once
/// Cancel owns Return.
@MainActor
private final class EscapeToCancelView: NSView {
    private weak var cancelButton: NSButton?

    init(cancelButton: NSButton) {
        self.cancelButton = cancelButton
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        let isEscape = event.charactersIgnoringModifiers == "\u{1b}" && modifiers.isEmpty
        let isCommandPeriod = event.charactersIgnoringModifiers == "." && modifiers == .command
        if isEscape || isCommandPeriod, let cancelButton {
            cancelButton.performClick(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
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
