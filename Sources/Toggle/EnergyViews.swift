import AppKit
import SwiftUI

enum EnergyPalette {
    static func color(_ kind: EnergyConsumer.Kind, scheme: ColorScheme) -> Color {
        switch (kind, scheme) {
        case (.agent, .dark): Color(red: 0.906, green: 0.400, blue: 0.141)
        case (.agent, _): Color(red: 0.957, green: 0.447, blue: 0.188)
        case (.app, .dark): Color(red: 0.200, green: 0.549, blue: 0.929)
        case (.app, _): Color(red: 0.145, green: 0.490, blue: 0.878)
        }
    }

    static let system = Color.secondary.opacity(0.45)
}

/// Page state for the Energy view. Kept out of the panel so the keyboard rules can be tested.
struct EnergyNavigation: Equatable {
    var isOpen = false
    var target: EnergyTarget?

    @MainActor
    static func targets(controller: SystemController) -> [EnergyTarget] {
        (controller.lowPowerModeAvailable ? [.lowPower] : []) + controller.energy.rows.map { .consumer($0.id) }
    }

    /// Returns false when the key is not one the page uses.
    @MainActor
    mutating func handle(_ key: KeyEquivalent, controller: SystemController) -> Bool {
        let monitor = controller.energy
        switch key {
        case .escape, .leftArrow:
            self = EnergyNavigation()
        case .upArrow, .downArrow:
            target = EnergyKeyboard.moved(
                target, in: Self.targets(controller: controller), by: key == .upArrow ? -1 : 1
            )
        case .space, .return:
            switch target {
            case .lowPower: ToggleActions.trigger(.lowPowerMode, controller: controller)
            case .consumer(let id): monitor.rows.first { $0.id == id }.map(monitor.togglePause)
            case nil: target = Self.targets(controller: controller).first
            }
        case .delete:
            guard case .consumer(let id) = target, let row = monitor.rows.first(where: { $0.id == id }) else {
                return false
            }
            monitor.quit(row.consumer)
        default:
            return false
        }
        return true
    }
}

/// The live reading in the panel header. It opens the Energy page.
struct EnergyChip: View {
    @ObservedObject var monitor: EnergyMonitor
    var interactive: Bool
    var action: () -> Void
    @State private var hovered = false

    var body: some View {
        if monitor.isShown, let report = monitor.report, let headline = report.headline {
            Button {
                guard interactive else { return }
                action()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: report.symbol)
                        .font(.system(size: 12, weight: .medium))
                    Text(headline)
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .contentTransition(.numericText())
                }
                .padding(.horizontal, 8)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(TileHighlightStyle(hovered: hovered))
            .onHover { hovered = $0 }
            .help(report.title)
            .accessibilityLabel(report.title)
            .accessibilityValue(report.unit.spoken(report.totalWatts))
            .accessibilityIdentifier("energy-chip")
            .modifier(EnergyShortcut(enabled: interactive))
        }
    }
}

/// Sits in a live panel so the monitor can tell when that panel leaves the screen.
struct EnergyPresence: NSViewRepresentable {
    let monitor: EnergyMonitor

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        monitor.attach(view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

/// Sits behind the rows so the monitor can tell whether the pointer is on them.
private struct EnergyListAnchor: NSViewRepresentable {
    let monitor: EnergyMonitor

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        monitor.attachList(view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

struct EnergySwitch: View {
    @ObservedObject var monitor: EnergyMonitor

    var body: some View {
        Toggle(monitor.title, isOn: $monitor.isEnabled)
            .toggleStyle(.switch)
            .labelsHidden()
    }
}

private struct EnergyShortcut: ViewModifier {
    var enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.keyboardShortcut("b", modifiers: .command)
        } else {
            content
        }
    }
}

struct EnergyPage: View {
    @ObservedObject var controller: SystemController
    @ObservedObject var monitor: EnergyMonitor
    var isInteractive = true
    var focused: EnergyTarget?
    var onBack: () -> Void

    var body: some View {
        let report = monitor.report ?? EnergyReport()
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(OptionHelp(title: "Back"))
                Text(report.title).font(.headline)
                Spacer(minLength: 0)
                if let status = report.status {
                    Text(status).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(height: 32)
            EnergySummary(report: report)
            if controller.lowPowerModeAvailable {
                lowPowerRow
            }
            list(report)
        }
        .disabled(!isInteractive)
    }

    private var lowPowerRow: some View {
        let id = ToggleID.lowPowerMode
        let on = controller.lowPowerMode
        return HStack(spacing: 8) {
            Group {
                if controller.isBusy(id) {
                    ProgressView().controlSize(.small)
                } else {
                    ToggleGlyph(symbol: id.symbol(isOn: on), size: 13)
                        .foregroundStyle(on ? Color.white : Color.primary.opacity(0.8))
                }
            }
            .frame(width: 28, height: 28)
            .background(
                on ? id.activeTint : Color.primary.opacity(IconPlate.offOpacity),
                in: RoundedRectangle(cornerRadius: 14, style: .circular)
            )
            .accessibilityHidden(true)
            Text(id.title)
                .font(.callout.weight(on ? .semibold : .regular))
            Spacer(minLength: 0)
            Toggle(id.title, isOn: Binding(
                get: { on },
                set: { value in
                    guard value != on else { return }
                    ToggleActions.trigger(id, controller: controller)
                }
            ))
            .toggleStyle(PanelSwitchStyle())
            .controlSize(.small)
            .labelsHidden()
            .disabled(!controller.canPerform(id))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .panelFocus(focused == .lowPower)
    }

    @ViewBuilder
    private func list(_ report: EnergyReport) -> some View {
        if report.measured {
            let top = monitor.rows.map(\.consumer.watts).max() ?? 0
            VStack(spacing: 2) {
                ForEach(monitor.rows) { row in
                    EnergyRowView(
                        row: row, unit: report.unit, share: top > 0 ? row.consumer.watts / top : 0,
                        monitor: monitor, focused: focused == .consumer(row.id)
                    )
                }
            }
            .background(EnergyListAnchor(monitor: monitor))
            .onHover { monitor.holdOrder = $0 }
            .onDisappear { monitor.holdOrder = false }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Top Energy Use")
        } else {
            VStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { _ in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(IconPlate.offOpacity))
                            .frame(width: 24, height: 24)
                        Capsule().fill(Color.primary.opacity(IconPlate.offOpacity)).frame(width: 120, height: 8)
                        Spacer(minLength: 0)
                        Capsule().fill(Color.primary.opacity(IconPlate.offOpacity)).frame(width: 44, height: 8)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 36)
                }
            }
            .accessibilityHidden(true)
        }
    }
}

/// The total with its split between agents, apps, and everything else.
private struct EnergySummary: View {
    let report: EnergyReport
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(report.headline ?? "–")
                .font(.system(size: 28, weight: .semibold, design: .rounded).monospacedDigit())
                .contentTransition(.numericText())
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    if shares.isEmpty {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.primary.opacity(IconPlate.offOpacity))
                    }
                    ForEach(Array(shares.enumerated()), id: \.offset) { _, part in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(part.color)
                            .frame(width: width(part.watts, in: proxy.size.width))
                    }
                }
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            HStack(spacing: 14) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    HStack(spacing: 5) {
                        Circle().fill(part.color).frame(width: 8, height: 8)
                        Text(part.title).foregroundStyle(.secondary)
                        if report.measured {
                            Text(report.unit.number(part.watts)).monospacedDigit()
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(part.title)
                    .accessibilityValue(report.measured ? report.unit.spoken(part.watts) : "")
                }
            }
            .font(.caption)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(report.title)
        .accessibilityValue(report.unit.spoken(report.totalWatts))
    }

    private var parts: [(title: String, watts: Double, color: Color)] {
        [
            ("Agents", report.agentWatts, EnergyPalette.color(.agent, scheme: scheme)),
            ("Apps", report.appWatts, EnergyPalette.color(.app, scheme: scheme)),
            ("System", report.systemWatts, EnergyPalette.system),
        ]
    }

    /// The split is unknown until processes have been measured, so the bar stays neutral.
    private var shares: [(title: String, watts: Double, color: Color)] {
        report.measured ? parts.filter { $0.watts > 0 } : []
    }

    private func width(_ watts: Double, in total: CGFloat) -> CGFloat {
        let usable = total - CGFloat(max(shares.count - 1, 0)) * 2
        return max(usable * watts / max(report.totalWatts, watts), 3)
    }
}

private struct EnergyRowView: View {
    let row: EnergyRow
    let unit: EnergyUnit
    let share: Double
    @ObservedObject var monitor: EnergyMonitor
    var focused: Bool
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    private var consumer: EnergyConsumer { row.consumer }
    private var paused: Bool { row.pausedUntil != nil }

    var body: some View {
        HStack(spacing: 8) {
            icon
            VStack(alignment: .leading, spacing: 4) {
                Text(consumer.name)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let until = row.pausedUntil {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("Paused · \(Self.countdown(until: until, now: context.date))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                } else {
                    GeometryReader { proxy in
                        Capsule()
                            .fill(EnergyPalette.color(consumer.kind, scheme: scheme))
                            .frame(width: max(proxy.size.width * share, 3))
                    }
                    .frame(height: 3)
                    .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(paused ? 0.6 : 1)
            actions
            Text(unit.text(consumer.watts))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .opacity(paused ? 0.4 : 1)
                .frame(width: 62, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background {
            if hovered { HoverPlate(pressed: false) }
        }
        .onHover { hovered = $0 }
        .panelFocus(focused)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(consumer.name)
        .accessibilityValue(accessibilityValue)
    }

    @ViewBuilder
    private var icon: some View {
        if let image = monitor.icon(for: consumer) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
        } else {
            Image(systemName: consumer.kind == .agent ? "sparkles" : "app.dashed")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(
                    EnergyPalette.color(consumer.kind, scheme: scheme),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
        }
    }

    private var actions: some View {
        HStack(spacing: 0) {
            if consumer.canControl {
                rowButton(
                    paused ? "play.fill" : "pause.fill",
                    title: paused ? "Resume \(consumer.name)" : "Pause \(consumer.name) for 1 Minute",
                    emphasized: paused
                ) { monitor.togglePause(row) }
                rowButton("xmark", title: "Quit \(consumer.name)", emphasized: false) {
                    monitor.quit(consumer)
                }
            }
        }
        .frame(width: 52, alignment: .trailing)
    }

    private func rowButton(
        _ symbol: String, title: String, emphasized: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(emphasized ? Color.accentColor : hovered || focused ? .primary : .secondary)
                .frame(width: 22, height: 22)
                .background(Color.primary.opacity(hovered || focused || emphasized ? 0.10 : 0.05), in: Circle())
                .frame(width: 26, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(OptionHelp(title: title))
    }

    private var accessibilityValue: String {
        var parts = [paused ? "Paused" : unit.spoken(consumer.watts)]
        if consumer.kind == .agent { parts.append("Agent") }
        return parts.joined(separator: ", ")
    }

    static func countdown(until: Date, now: Date) -> String {
        let seconds = max(Int(until.timeIntervalSince(now).rounded(.up)), 0)
        return "\(seconds / 60):" + String(format: "%02d", seconds % 60)
    }
}
