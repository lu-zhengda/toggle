import Foundation

/// One command addressed to a control from outside the panel, written as
/// `toggle://<control>[/<state>][?minutes=<n>]`.
struct ToggleLink: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        /// The same as clicking the control.
        case press
        case set(Bool)
        case airDrop(String)
    }

    static let scheme = "toggle"
    static let minuteRange = 1...1440

    let id: ToggleID
    let target: Target
    let minutes: Int?

    init?(id: ToggleID, target: Target = .press, minutes: Int? = nil) {
        guard Self.accepts(id: id, target: target, minutes: minutes) else { return nil }
        self.id = id
        self.target = target
        self.minutes = minutes
    }

    /// Anything the grammar does not name is rejected. A misspelled option
    /// must not quietly turn into a different command.
    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == Self.scheme,
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil else { return nil }
        let words = ([parts.host ?? ""] + parts.path.split(separator: "/").map(String.init)).filter { !$0.isEmpty }
        guard let name = words.first, words.count <= 2, let id = ToggleID.linked(name) else { return nil }

        var target = Target.press
        if words.count == 2 {
            guard let named = Self.target(named: words[1], for: id) else { return nil }
            target = named
        }

        var minutes: Int?
        for item in parts.queryItems ?? [] {
            guard item.name == "minutes", minutes == nil, let text = item.value,
                  text.allSatisfy(\.isASCII), text.allSatisfy(\.isNumber), let value = Int(text) else { return nil }
            minutes = value
        }
        self.init(id: id, target: target, minutes: minutes)
    }

    var url: String {
        var text = "\(Self.scheme)://\(id.slug)"
        switch target {
        case .press: break
        case .set(let on): text += on ? "/on" : "/off"
        case .airDrop(let mode): text += "/" + mode.lowercased().replacingOccurrences(of: " ", with: "-")
        }
        if let minutes { text += "?minutes=\(minutes)" }
        return text
    }

    private static func target(named word: String, for id: ToggleID) -> Target? {
        switch ToggleID.linkKey(word) {
        case "toggle": id.isMomentary || id == .doNotDisturb ? nil : .press
        case "on": .set(true)
        case "off": .set(false)
        case "contacts", "contactsonly": id == .airDrop ? .airDrop("Contacts Only") : nil
        case "everyone": id == .airDrop ? .airDrop("Everyone") : nil
        default: nil
        }
    }

    private static func accepts(id: ToggleID, target: Target, minutes: Int?) -> Bool {
        if let minutes, !minuteRange.contains(minutes) { return false }
        switch target {
        case .press:
            return id != .presentation && minutes == nil
        case .airDrop(let mode):
            return id == .airDrop && minutes == nil && mode != "Off" && AirDropMenu.choices.contains(mode)
        case .set(let on):
            if id.isMomentary || id == .doNotDisturb { return false }
            if id == .presentation { return on == (minutes != nil) }
            if id == .keepAwake { return on || minutes == nil }
            return minutes == nil || TemporarySetting(rawValue: id.rawValue) != nil
        }
    }
}

extension ToggleID {
    var slug: String {
        self == .wifi ? "wifi" : title.lowercased().replacingOccurrences(of: " ", with: "-")
    }

    /// Hyphens, underscores and case are ignored, so `wi-fi`, `WiFi` and
    /// `dock_auto_hide` all find their control.
    static func linkKey(_ text: String) -> String {
        text.lowercased().filter { $0 != "-" && $0 != "_" }
    }

    static func linked(_ name: String) -> ToggleID? {
        let key = linkKey(name)
        return allCases.first { linkKey($0.slug) == key }
    }
}

struct LinkConfirmation: Equatable, Sendable {
    let title: String
    let action: String
}

/// What the app has to do for a link, given what the system reports now.
enum LinkStep: Equatable, Sendable {
    case none
    case press
    case keepAwake(minutes: Int)
    case session(TemporarySetting, minutes: Int)
    case airDrop(String)
    /// Carries the requested state, so a stale or partial read cannot reverse it.
    case mute(Bool)

    /// Bluetooth off and Empty Trash use their own controller alerts.
    func confirmation(for id: ToggleID, isOn: Bool?) -> LinkConfirmation? {
        switch self {
        case .airDrop(let mode):
            return LinkConfirmation(
                title: "A link wants to set AirDrop to \(mode)",
                action: "Set AirDrop to \(mode)"
            )
        case .press:
            switch id {
            case .wifi, .lowPowerMode:
                let verb = isOn == true ? "off" : "on"
                let label = isOn == true ? "Off" : "On"
                return LinkConfirmation(
                    title: "A link wants to turn \(verb) \(id.title)",
                    action: "Turn \(label) \(id.title)"
                )
            case .airDrop:
                return isOn == true
                    ? LinkConfirmation(title: "A link wants to turn off AirDrop", action: "Turn Off AirDrop")
                    : LinkConfirmation(
                        title: "A link wants to set AirDrop to Contacts Only",
                        action: "Set AirDrop to Contacts Only"
                    )
            case .screenSaver:
                return LinkConfirmation(title: "A link wants to start Screen Saver", action: "Start Screen Saver")
            case .lockScreen:
                return LinkConfirmation(title: "A link wants to lock the screen", action: "Lock Screen")
            case .sleepDisplay:
                return LinkConfirmation(title: "A link wants to sleep the display", action: "Sleep Display")
            case .sleepNow:
                return LinkConfirmation(title: "A link wants to put this Mac to sleep", action: "Sleep Now")
            case .clearClipboard:
                return LinkConfirmation(title: "A link wants to clear the clipboard", action: "Clear Clipboard")
            case .ejectAllDisks:
                return LinkConfirmation(title: "A link wants to eject all disks", action: "Eject All Disks")
            default:
                return nil
            }
        default:
            return nil
        }
    }

    /// `on` and `off` name a result. A link that already holds does nothing,
    /// so the same link can run again without flipping the setting back.
    /// Mute is skipped only when every channel already matches.
    static func plan(
        _ link: ToggleLink,
        isOn: Bool?,
        muteState: AudioMuteState? = nil,
        airDropMode: String,
        timed: Bool
    ) -> LinkStep {
        switch link.target {
        case .press:
            return .press
        case .airDrop(let mode):
            return mode == airDropMode ? .none : .airDrop(mode)
        case .set(let on):
            if link.id == .mute || link.id == .micMute {
                return muteState?.confirms(on) == true ? .none : .mute(on)
            }
            if link.id == .presentation {
                if let minutes = link.minutes { return .session(.presentation, minutes: minutes) }
                return timed ? .press : .none
            }
            if link.id == .keepAwake, let minutes = link.minutes { return .keepAwake(minutes: minutes) }
            if let minutes = link.minutes, let setting = TemporarySetting(rawValue: link.id.rawValue) {
                if timed { return isOn == on ? .session(setting, minutes: minutes) : .press }
                return isOn == on ? .none : .session(setting, minutes: minutes)
            }
            return isOn == on ? .none : .press
        }
    }
}

struct LinkChoice: Equatable, Identifiable, Sendable {
    var title: String
    var link: ToggleLink

    var id: String { link.url }

    /// The links worth offering for one control, the plain press first.
    static func choices(for id: ToggleID) -> [LinkChoice] {
        var items: [(String, ToggleLink?)] = []
        let names: (on: String, off: String) = switch id {
        case .hideDesktopIcons, .hiddenFiles, .fileExtensions: ("Show", "Hide")
        case .airPods: ("Connect", "Disconnect")
        default: ("On", "Off")
        }
        items.append(("Toggle", ToggleLink(id: id)))
        if id == .airDrop {
            items.append(("Contacts Only", ToggleLink(id: id, target: .airDrop("Contacts Only"))))
            items.append(("Everyone", ToggleLink(id: id, target: .airDrop("Everyone"))))
        } else {
            items.append((names.on, ToggleLink(id: id, target: .set(true))))
        }
        if id == .keepAwake || id == .presentation {
            items.append(("On for 1 Hour", ToggleLink(id: id, target: .set(true), minutes: 60)))
        }
        items.append((names.off, ToggleLink(id: id, target: .set(false))))
        return items.compactMap { title, link in link.map { LinkChoice(title: title, link: $0) } }
    }
}
