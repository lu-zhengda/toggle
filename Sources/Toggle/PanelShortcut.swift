import AppKit
import Carbon.HIToolbox
import SwiftUI

struct PanelShortcut: Codable, Equatable {
    let code: UInt32
    let modifiers: UInt32
    let key: String

    init?(code: UInt16, flags: NSEvent.ModifierFlags, characters: String) {
        var mask: UInt32 = 0
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        self.init(code: code, modifiers: mask, key: characters == " " ? "Space" : characters.uppercased())
    }

    private init?(code: UInt16, modifiers: UInt32, key: String) {
        let allowed = UInt32(controlKey | optionKey | shiftKey | cmdKey)
        let commandShift = UInt32(cmdKey | shiftKey)
        guard modifiers & ~allowed == 0,
              modifiers & UInt32(controlKey | optionKey) != 0 || modifiers & commandShift == commandShift,
              key == "Space" || (key.count == 1 && key.allSatisfy({ $0.isLetter || $0.isNumber }))
        else { return nil }
        self.code = UInt32(code)
        self.modifiers = modifiers
        self.key = key
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        guard let choice = try PanelShortcut(
            code: data.decode(UInt16.self, forKey: .code),
            modifiers: data.decode(UInt32.self, forKey: .modifiers),
            key: data.decode(String.self, forKey: .key)
        ) else {
            throw DecodingError.dataCorruptedError(forKey: .key, in: data, debugDescription: "Invalid shortcut")
        }
        self = choice
    }

    var title: String {
        let parts = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        return parts.map { modifiers & UInt32($0.0) != 0 ? $0.1 : "" }.joined() + key
    }
}

/// Register only the chosen key combination. Keyboard events are observed
/// locally, and only while the Settings recorder is listening.
@MainActor
final class ShortcutRegistration: ObservableObject {
    static let shared = ShortcutRegistration()
    static let defaultsKey = "openPanelShortcut"
    @Published private(set) var shortcut: PanelShortcut?
    @Published private(set) var recording = false
    @Published private(set) var issue: String?

    private let defaults: UserDefaults
    private var monitor: Any?
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var action: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey) {
            shortcut = try? JSONDecoder().decode(PanelShortcut.self, from: data)
        }
    }

    func start(action: @escaping () -> Void) {
        self.action = action
        if let shortcut { register(shortcut) }
    }

    private func installHandler() -> Bool {
        guard handler == nil else { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, pointer in
            guard let event, let pointer else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier
            )
            guard status == noErr, identifier.signature == 0x54474C45, identifier.id == 1 else {
                return OSStatus(eventNotHandledErr)
            }
            let registration = Unmanaged<ShortcutRegistration>.fromOpaque(pointer).takeUnretainedValue()
            MainActor.assumeIsolated {
                if registration.recording { registration.cancelRecording() } else { registration.action?() }
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        return status == noErr
    }

    func register(_ next: PanelShortcut) {
        guard installHandler() else { issue = "Shortcut unavailable"; return }
        if shortcut == next, key != nil { issue = nil; return }
        var replacement: EventHotKeyRef?
        let status = RegisterEventHotKey(
            next.code, next.modifiers, EventHotKeyID(signature: 0x54474C45, id: 1),
            GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &replacement
        )
        guard status == noErr, let replacement else { issue = "Shortcut in use"; return }
        if let key { UnregisterEventHotKey(key) }
        key = replacement
        shortcut = next
        defaults.set(try? JSONEncoder().encode(next), forKey: Self.defaultsKey)
        issue = nil
    }

    func startRecording() {
        guard !recording else { cancelRecording(); return }
        recording = true
        issue = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let code = event.keyCode
            let choice = PanelShortcut(
                code: code, flags: event.modifierFlags,
                characters: event.charactersIgnoringModifiers ?? ""
            )
            let captured = MainActor.assumeIsolated {
                guard let self, self.recording else { return false }
                if code == kVK_Escape {
                    self.cancelRecording()
                } else if code == kVK_Delete || code == kVK_ForwardDelete {
                    self.clear()
                } else if let choice {
                    self.cancelRecording()
                    self.register(choice)
                } else {
                    self.issue = "Use ⌃, ⌥ or ⇧⌘ with a letter, digit or Space"
                }
                return true
            }
            return captured ? nil : event
        }
    }

    func cancelRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        issue = nil
    }

    func clear() {
        cancelRecording()
        if let key { UnregisterEventHotKey(key) }
        key = nil
        shortcut = nil
        defaults.removeObject(forKey: Self.defaultsKey)
    }

    func stop() {
        cancelRecording()
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
        key = nil
        handler = nil
        action = nil
    }
}

struct ShortcutRecorder: View {
    @ObservedObject var registration: ShortcutRegistration

    var body: some View {
        HStack(spacing: 8) {
            if let issue = registration.issue {
                Text(issue).font(.caption).foregroundStyle(.orange)
            }
            Button(registration.recording ? "Press keys…" : registration.shortcut?.title ?? "Record Shortcut") {
                registration.startRecording()
            }
            .accessibilityLabel(registration.recording ? "Press shortcut keys" : "Record shortcut to open Toggle")
            .accessibilityValue(registration.shortcut?.title ?? "None")
            if registration.shortcut != nil || registration.recording {
                Button {
                    if registration.recording { registration.cancelRecording() } else { registration.clear() }
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .modifier(OptionHelp(title: registration.recording ? "Cancel Recording" : "Remove Shortcut"))
            }
        }
        .onDisappear { if registration.recording { registration.cancelRecording() } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if registration.recording { registration.cancelRecording() }
        }
    }
}
