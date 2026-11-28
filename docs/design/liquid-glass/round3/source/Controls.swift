import SwiftUI

// Static, drawn controls. ImageRenderer cannot draw AppKit controls (switches, checkboxes,
// segmented pickers), so these mimic the native look for the mockups only.

enum Tint {
    static let accent = Color(red: 0.0, green: 0.48, blue: 1.0)
}

struct Backdrop: View {
    var dark: Bool
    var body: some View {
        LinearGradient(
            colors: dark
                ? [Color(red: 0.30, green: 0.15, blue: 0.42), Color(red: 0.15, green: 0.20, blue: 0.48),
                   Color(red: 0.10, green: 0.32, blue: 0.42), Color(red: 0.42, green: 0.26, blue: 0.20)]
                : [Color(red: 0.96, green: 0.62, blue: 0.78), Color(red: 0.66, green: 0.72, blue: 0.96),
                   Color(red: 0.56, green: 0.86, blue: 0.86), Color(red: 0.98, green: 0.86, blue: 0.55)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct Card<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    var padding: CGFloat = 0
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) { content() }
            .padding(padding)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(scheme == .dark ? Color.white.opacity(0.07) : Color.white.opacity(0.55))
            }
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1) }
}

struct MockSwitch: View {
    var on: Bool
    var body: some View {
        Capsule()
            .fill(on ? Color(red: 0.20, green: 0.78, blue: 0.35) : Color.primary.opacity(0.16))
            .frame(width: 38, height: 22)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle().fill(.white).frame(width: 18, height: 18).padding(2)
                    .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
            }
    }
}

struct MockCheck: View {
    var on: Bool
    var body: some View {
        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
            .fill(on ? Tint.accent : Color.clear)
            .overlay {
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .strokeBorder(on ? Color.clear : Color.primary.opacity(0.3), lineWidth: 1)
            }
            .overlay { if on { Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white) } }
            .frame(width: 16, height: 16)
    }
}

struct EyeButton: View {
    var on: Bool
    var body: some View {
        Image(systemName: on ? "eye" : "eye.slash")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(on ? Tint.accent : Color.secondary.opacity(0.7))
            .frame(width: 22, height: 22)
    }
}

/// Icon-only segmented capsule, like the view switch in the panel header.
struct IconSegment: View {
    var symbols: [String]
    var selected: Int
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(symbols.enumerated()), id: \.offset) { i, s in
                Image(systemName: s)
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 34, height: 26)
                    .background {
                        if i == selected { Capsule().fill(Tint.accent.opacity(0.22)) }
                    }
                    .foregroundStyle(i == selected ? Tint.accent : Color.secondary)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.08))).overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
    }
}

struct TextSegment: View {
    var titles: [String]
    var selected: Int
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(titles.enumerated()), id: \.offset) { i, t in
                Text(t)
                    .font(.system(size: 12, weight: i == selected ? .semibold : .regular))
                    .padding(.horizontal, 12).frame(height: 26)
                    .background { if i == selected { Capsule().fill(Tint.accent.opacity(0.22)) } }
                    .foregroundStyle(i == selected ? Tint.accent : Color.secondary)
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.primary.opacity(0.08))).overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
    }
}

struct Pill: View {
    var title: String
    var tint: Color = .green
    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(0.18)))
            .foregroundStyle(tint)
    }
}

struct DurationChip: View {
    var title: String
    var on: Bool
    var isDefault: Bool
    var body: some View {
        HStack(spacing: 4) {
            if isDefault { Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.orange) }
            Text(title).font(.system(size: 12, weight: on ? .semibold : .regular))
        }
        .padding(.horizontal, 12).frame(height: 28)
        .background(Capsule().fill(on ? Tint.accent.opacity(0.18) : Color.clear))
        .overlay(Capsule().strokeBorder(on ? Tint.accent.opacity(0.6) : Color.primary.opacity(0.18), lineWidth: 1))
        .foregroundStyle(on ? Tint.accent : Color.secondary)
    }
}

struct TrafficLights: View {
    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(Color(red: 1, green: 0.37, blue: 0.34)).frame(width: 12, height: 12)
            Circle().fill(Color(red: 1, green: 0.74, blue: 0.18)).frame(width: 12, height: 12)
            Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.25)).frame(width: 12, height: 12)
        }
    }
}

/// A frameless-glass window with traffic lights, over the backdrop.
struct MockWindow<Content: View>: View {
    var size: CGSize
    var dark: Bool
    @ViewBuilder var content: () -> Content
    var body: some View {
        ZStack {
            Backdrop(dark: dark)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(dark ? Color.black.opacity(0.34) : Color.white.opacity(0.55))
                    .overlay {
                        RoundedRectangle(cornerRadius: 28, style: .continuous)
                            .strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.35 : 0.9), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
                    }
                content()
                TrafficLights().padding(.leading, 20).padding(.top, 20)
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
        }
        .frame(width: size.width + 112, height: size.height + 112)
        .environment(\.colorScheme, dark ? .dark : .light)
    }
}

// MARK: - Shared rows

struct OrderList: View {
    var order: [ToggleID]
    var hidden: Set<ToggleID>
    var selected: ToggleID?
    var eye: Bool
    var rowHeight: CGFloat = 27

    var body: some View {
        Card {
            ForEach(Array(order.enumerated()), id: \.element) { i, id in
                let visible = !hidden.contains(id)
                HStack(spacing: 10) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                    ToggleGlyph(symbol: id.symbol(isOn: false), size: 10)
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(visible ? AnyShapeStyle(id.activeTint.gradient) : AnyShapeStyle(Color.gray.opacity(0.35))))
                    Text(id.title).font(.system(size: 13)).lineLimit(1)
                    if id.hasDropdown {
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 4)
                    if eye { EyeButton(on: visible) } else { MockCheck(on: visible) }
                }
                .padding(.horizontal, 12)
                .frame(height: rowHeight)
                .opacity(visible ? 1 : 0.5)
                .background(selected == id ? Tint.accent.opacity(0.12) : Color.clear)
                if i < order.count - 1 { Hairline().padding(.leading, 12) }
            }
        }
    }
}

struct PanelPreviewImage: View {
    var image: NSImage
    var width: CGFloat
    var body: some View {
        Image(nsImage: image)
            .resizable().interpolation(.high)
            .aspectRatio(image.size, contentMode: .fit)
            .frame(width: width)
            .clipShape(RoundedRectangle(cornerRadius: 26 * width / image.size.width, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
    }
}

enum Short {
    static func title(_ d: KeepAwakeDuration) -> String {
        switch d {
        case .fifteen: "15 min"
        case .thirty: "30 min"
        case .oneHour: "1 hr"
        case .twoHours: "2 hr"
        case .fiveHours: "5 hr"
        case .indefinite: "∞"
        }
    }
}

struct DurationChips: View {
    var enabled: Set<Int>
    var defaultMinutes: Int
    var body: some View {
        HStack(spacing: 8) {
            ForEach(KeepAwakeDuration.allCases) { d in
                DurationChip(title: Short.title(d), on: enabled.contains(d.rawValue), isDefault: d.rawValue == defaultMinutes)
            }
        }
    }
}

struct Row<Trailing: View>: View {
    var symbol: String?
    var title: String
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 20)
            }
            Text(title).font(.system(size: 13))
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 40)
    }
}

struct SettingsRows {
    static func launch(on: Bool = true) -> some View {
        Row(symbol: "power", title: "Launch at Login") { MockSwitch(on: on) }
    }
    static func prevent() -> some View {
        Row(symbol: "moon.zzz", title: "Prevent") { TextSegment(titles: ["System", "Display", "Both"], selected: 2) }
    }
    static func accessibility() -> some View {
        Row(symbol: "accessibility", title: "Accessibility") { Pill(title: "Granted") }
    }
    static func automation() -> some View {
        Row(symbol: "gearshape.2", title: "Automation") { Pill(title: "Allowed") }
    }
    static func version() -> some View {
        Row(symbol: "info.circle", title: "Version") { Text("1.5.1").font(.system(size: 13)).foregroundStyle(.secondary) }
    }
    static func updates() -> some View {
        Row(symbol: "arrow.triangle.2.circlepath", title: "Updates") { Text("Up to date").font(.system(size: 13)).foregroundStyle(.secondary) }
    }
}
