import Foundation
import SwiftUI

enum SceneTint: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case indigo
    case purple
    case blue
    case orange
    case teal
    case green

    var id: String { rawValue }

    var title: String {
        switch self {
        case .indigo: "Indigo"
        case .purple: "Purple"
        case .blue: "Blue"
        case .orange: "Orange"
        case .teal: "Teal"
        case .green: "Green"
        }
    }

    var color: Color {
        switch self {
        case .indigo: .indigo
        case .purple: .purple
        case .blue: .blue
        case .orange: .orange
        case .teal: .teal
        case .green: .green
        }
    }
}

enum SceneValue: Codable, Equatable, Hashable, Sendable {
    case bool(Bool)
    case string(String)

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }
}

/// Reversible macOS settings that a scene can snapshot and cleanly restore.
enum SceneSettingKey: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case hideDesktopIcons
    case dockAutohide
    case darkMode
    case mute
    case airDrop
    case nightShift
    case trueTone
    case stageManager
    case hiddenFiles
    case fileExtensions
    case keepAwake

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hideDesktopIcons: "Desktop Icons"
        case .dockAutohide: "Dock Auto-hide"
        case .darkMode: "Dark Mode"
        case .mute: "Mute"
        case .airDrop: "AirDrop"
        case .nightShift: "Night Shift"
        case .trueTone: "True Tone"
        case .stageManager: "Stage Manager"
        case .hiddenFiles: "Hidden Files"
        case .fileExtensions: "File Extensions"
        case .keepAwake: "Keep Awake"
        }
    }

    var isFinderPreference: Bool {
        switch self {
        case .hideDesktopIcons, .hiddenFiles, .fileExtensions: true
        default: false
        }
    }

    /// Temporary single-control sessions that share the same underlying preference.
    var conflictingTemporaryIDs: [ToggleID] {
        switch self {
        case .darkMode: [.darkMode]
        case .hideDesktopIcons: [.hideDesktopIcons, .presentation]
        case .hiddenFiles: [.hiddenFiles]
        default: []
        }
    }

    var choices: [SceneValue] {
        switch self {
        case .keepAwake:
            [.bool(true)]
        case .airDrop:
            SystemController.airDropModes.map { .string($0) }
        case .darkMode, .hideDesktopIcons, .dockAutohide, .mute, .nightShift,
             .trueTone, .stageManager, .hiddenFiles, .fileExtensions:
            [.bool(true), .bool(false)]
        }
    }

    func isValid(_ value: SceneValue) -> Bool {
        choices.contains(value)
    }

    func valueLabel(_ value: SceneValue) -> String {
        switch (self, value) {
        case (.darkMode, .bool(true)): "Dark"
        case (.darkMode, .bool(false)): "Light"
        case (.hideDesktopIcons, .bool(true)): "Hide"
        case (.hideDesktopIcons, .bool(false)): "Show"
        case (.hiddenFiles, .bool(true)): "Show"
        case (.hiddenFiles, .bool(false)): "Hide"
        case (.fileExtensions, .bool(true)): "Show"
        case (.fileExtensions, .bool(false)): "Hide"
        case (.dockAutohide, .bool(true)): "Hide"
        case (.dockAutohide, .bool(false)): "Show"
        case (.mute, .bool(true)): "Muted"
        case (.mute, .bool(false)): "Unmuted"
        case (.airDrop, .string(let mode)): mode == "Contacts Only" ? "Contacts" : mode
        case (.keepAwake, .bool(true)): "On"
        case (_, .bool(true)): "On"
        case (_, .bool(false)): "Off"
        case (_, .string(let text)): text
        }
    }

    func symbol(for value: SceneValue? = nil) -> ToggleSymbol {
        switch self {
        case .hideDesktopIcons: .system(value == .bool(true) ? "eye.slash" : "square.grid.2x2.fill")
        case .dockAutohide: .system("dock.arrow.down.rectangle")
        case .darkMode: .system(value == .bool(false) ? "sun.max.fill" : "moon.fill")
        case .mute: .system(value == .bool(false) ? "speaker.wave.2.fill" : "speaker.slash.fill")
        case .airDrop: .airDrop
        case .nightShift: .system("sun.haze.fill")
        case .trueTone: .system("sun.max")
        case .stageManager: .system("rectangle.stack.fill")
        case .hiddenFiles: .system(value == .bool(true) ? "eye.fill" : "eye.slash.fill")
        case .fileExtensions: .system("doc.badge.ellipsis")
        case .keepAwake: .system("cup.and.saucer.fill")
        }
    }
}

struct SceneRule: Codable, Equatable, Hashable, Sendable, Identifiable {
    var key: SceneSettingKey
    var target: SceneValue

    var id: SceneSettingKey { key }
}

struct ToggleScene: Codable, Equatable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var symbol: String
    var tint: SceneTint
    var defaultMinutes: Int
    var rules: [SceneRule]

    static let availableSymbols: [String] = [
        "rectangle.on.rectangle",
        "moon.stars.fill",
        "sun.haze.fill",
        "video.fill",
        "desktopcomputer",
        "sparkles",
        "headphones",
        "book.fill",
        "cup.and.saucer.fill",
        "bolt.fill",
        "eye.slash.fill",
        "paintbrush.fill",
    ]

    static let allowedDurations = [15, 30, 60, 120, 0]

    static let starters: [ToggleScene] = [
        ToggleScene(
            id: "builtin.share",
            name: "Share",
            symbol: "rectangle.on.rectangle",
            tint: .indigo,
            defaultMinutes: 60,
            rules: [
                SceneRule(key: .hideDesktopIcons, target: .bool(true)),
                SceneRule(key: .dockAutohide, target: .bool(true)),
                SceneRule(key: .airDrop, target: .string("Off")),
                SceneRule(key: .keepAwake, target: .bool(true)),
            ]
        ),
        ToggleScene(
            id: "builtin.focus",
            name: "Focus",
            symbol: "moon.stars.fill",
            tint: .purple,
            defaultMinutes: 60,
            rules: [
                SceneRule(key: .darkMode, target: .bool(true)),
                SceneRule(key: .mute, target: .bool(true)),
                SceneRule(key: .airDrop, target: .string("Off")),
                SceneRule(key: .keepAwake, target: .bool(true)),
            ]
        ),
        ToggleScene(
            id: "builtin.night",
            name: "Night",
            symbol: "sun.haze.fill",
            tint: .orange,
            defaultMinutes: 120,
            rules: [
                SceneRule(key: .darkMode, target: .bool(true)),
                SceneRule(key: .nightShift, target: .bool(true)),
                SceneRule(key: .trueTone, target: .bool(true)),
            ]
        ),
    ]

    var holdsKeepAwake: Bool {
        rules.contains { $0.key == .keepAwake && $0.target == .bool(true) }
    }

    var systemRules: [SceneRule] {
        rules.filter { $0.key != .keepAwake }
    }

    func sanitized() -> ToggleScene? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var seen = Set<SceneSettingKey>()
        let cleanRules = rules.filter { rule in
            rule.key.isValid(rule.target) && seen.insert(rule.key).inserted
        }
        guard !cleanRules.isEmpty else { return nil }
        let cleanSymbol = Self.availableSymbols.contains(symbol) ? symbol : "sparkles"
        let cleanMinutes = Self.allowedDurations.contains(defaultMinutes) ? defaultMinutes : 60
        return ToggleScene(
            id: id.isEmpty ? UUID().uuidString : id,
            name: String(trimmed.prefix(24)),
            symbol: cleanSymbol,
            tint: tint,
            defaultMinutes: cleanMinutes,
            rules: cleanRules
        )
    }

    static func durationChipTitle(_ minutes: Int) -> String {
        switch minutes {
        case 15: "15m"
        case 30: "30m"
        case 60: "1h"
        case 120: "2h"
        default: "∞"
        }
    }

    static func durationOptionTitle(_ minutes: Int) -> String {
        minutes == 0 ? "Indefinitely" : KeepAwakeDuration.name(for: minutes)
    }
}

struct SceneSnapshotEntry: Codable, Equatable, Sendable {
    let key: SceneSettingKey
    let original: SceneValue
    var applied: SceneValue
    var targetID: String?
    var needsRetry = false

    var shouldRestore: Bool { original != applied }

    init(
        key: SceneSettingKey,
        original: SceneValue,
        applied: SceneValue,
        targetID: String? = nil,
        needsRetry: Bool = false
    ) {
        self.key = key
        self.original = original
        self.applied = applied
        self.targetID = targetID
        self.needsRetry = needsRetry
    }
}

struct ActiveSceneSession: Codable, Equatable, Sendable {
    let sceneID: String
    let sceneName: String
    let symbol: String
    let tint: SceneTint
    var entries: [SceneSnapshotEntry]
    var holdKeepAwake: Bool
    var end: Date?

    var needsRetry: Bool {
        entries.contains(where: \.needsRetry)
    }

    var changedCount: Int {
        entries.filter(\.shouldRestore).count + (holdKeepAwake ? 1 : 0)
    }

    func statusText(now: Date) -> String {
        if needsRetry { return "Restore failed" }
        guard let end else { return "Indefinite" }
        return ToggleActions.shortTime(until: end, now: now)
    }

    static let storageKey = "activeScene.v1"
    static let scenesStorageKey = "savedScenes.v1"
}

struct SceneFeedback: Equatable, Sendable {
    let message: String
    let symbol: String
    let isError: Bool
    let canRetry: Bool
}

struct SceneEditorDraft: Equatable, Sendable {
    var existingID: String?
    var name: String
    var symbol: String
    var tint: SceneTint
    var defaultMinutes: Int
    var targets: [SceneSettingKey: SceneValue]

    static func blank() -> SceneEditorDraft {
        SceneEditorDraft(
            existingID: nil,
            name: "",
            symbol: "sparkles",
            tint: .blue,
            defaultMinutes: 60,
            targets: [.keepAwake: .bool(true)]
        )
    }

    init(
        existingID: String?,
        name: String,
        symbol: String,
        tint: SceneTint,
        defaultMinutes: Int,
        targets: [SceneSettingKey: SceneValue]
    ) {
        self.existingID = existingID
        self.name = name
        self.symbol = symbol
        self.tint = tint
        self.defaultMinutes = defaultMinutes
        self.targets = targets
    }

    init(scene: ToggleScene) {
        existingID = scene.id
        name = scene.name
        symbol = scene.symbol
        tint = scene.tint
        defaultMinutes = scene.defaultMinutes
        targets = Dictionary(uniqueKeysWithValues: scene.rules.map { ($0.key, $0.target) })
    }

    var canSave: Bool {
        buildScene() != nil
    }

    func buildScene() -> ToggleScene? {
        let orderedRules = SceneSettingKey.allCases.compactMap { key -> SceneRule? in
            guard let target = targets[key] else { return nil }
            return SceneRule(key: key, target: target)
        }
        return ToggleScene(
            id: existingID ?? UUID().uuidString,
            name: name,
            symbol: symbol,
            tint: tint,
            defaultMinutes: defaultMinutes,
            rules: orderedRules
        ).sanitized()
    }
}
