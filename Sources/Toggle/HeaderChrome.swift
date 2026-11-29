import Foundation

enum HeaderCommand: Equatable, CaseIterable {
    case openSettings
    case terminate
}

enum HeaderAction: Equatable, CaseIterable, Hashable {
    case settings
    case quit

    var symbol: String {
        switch self {
        case .settings: "gearshape"
        case .quit: "power"
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .settings: "Settings"
        case .quit: "Quit Toggle"
        }
    }

    var shortcut: Character {
        switch self {
        case .settings: ","
        case .quit: "q"
        }
    }

    var command: HeaderCommand {
        switch self {
        case .settings: .openSettings
        case .quit: .terminate
        }
    }
}

enum HeaderChrome {
    static let actions = HeaderAction.allCases
}

@MainActor
enum HeaderDispatch {
    static func perform(
        _ action: HeaderAction,
        openSettings: () -> Void,
        terminate: () -> Void
    ) {
        switch action.command {
        case .openSettings:
            openSettings()
        case .terminate:
            terminate()
        }
    }
}
