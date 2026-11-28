import SwiftUI

enum Sample {
    static let order = ToggleID.defaultOrder
    static let hidden: Set<ToggleID> = [.stageManager, .hideDesktopIcons, .dockAutohide, .ejectAllDisks, .emptyTrash]
    static let enabledMinutes: Set<Int> = [15, 30, 60, 120, 0]
    static let defaultMinutes = 60
}

private func chipsGrid() -> some View {
    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
        ForEach(KeepAwakeDuration.allCases) { d in
            DurationChip(title: Short.title(d), on: Sample.enabledMinutes.contains(d.rawValue), isDefault: d.rawValue == Sample.defaultMinutes)
        }
    }
}

// MARK: A. Toolbar tabs with icons

enum ATab: Int, CaseIterable {
    case general, toggles, keepAwake
    var title: String { ["General", "Toggles", "Keep Awake"][rawValue] }
    var symbol: String { ["gearshape", "switch.2", "cup.and.saucer"][rawValue] }
}

struct VariantA: View {
    var tab: ATab
    var dark: Bool
    var preview: NSImage
    var size: CGSize { tab == .toggles ? CGSize(width: 860, height: 808) : CGSize(width: 640, height: tab == .general ? 440 : 330) }

    var body: some View {
        MockWindow(size: size, dark: dark) {
            VStack(spacing: 0) {
                Text(tab.title).font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity).padding(.top, 18)
                HStack(spacing: 6) {
                    ForEach(ATab.allCases, id: \.self) { t in
                        VStack(spacing: 3) {
                            Image(systemName: t.symbol).font(.system(size: 20, weight: .regular))
                            Text(t.title).font(.system(size: 11))
                        }
                        .frame(width: 82, height: 54)
                        .background {
                            if t == tab { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.10)) }
                        }
                        .foregroundStyle(t == tab ? Tint.accent : Color.secondary)
                    }
                }
                .padding(.top, 14).padding(.bottom, 12)
                Hairline()
                content.padding(24)
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder var content: some View {
        switch tab {
        case .toggles:
            HStack(alignment: .top, spacing: 24) {
                OrderList(order: Sample.order, hidden: Sample.hidden, selected: .wifi, eye: false)
                    .frame(width: 440)
                VStack(spacing: 16) {
                    IconSegment(symbols: ["square.grid.2x2", "list.bullet"], selected: 0)
                    PanelPreviewImage(image: preview, width: 270)
                }
                .frame(maxWidth: .infinity)
            }
        case .general:
            VStack(spacing: 16) {
                Card {
                    SettingsRows.launch(); Hairline().padding(.leading, 14)
                    SettingsRows.accessibility(); Hairline().padding(.leading, 14)
                    SettingsRows.automation()
                }
                Card {
                    SettingsRows.version(); Hairline().padding(.leading, 14)
                    SettingsRows.updates()
                }
            }
        case .keepAwake:
            Card {
                VStack(spacing: 14) {
                    DurationChips(enabled: Sample.enabledMinutes, defaultMinutes: Sample.defaultMinutes)
                        .padding(.top, 14)
                    Hairline()
                    SettingsRows.prevent().padding(.horizontal, -14)
                }
                .padding(.horizontal, 14)
            }
        }
    }
}

// MARK: B. Sidebar with icons (colored tiles)

enum BItem: Int, CaseIterable {
    case toggles, keepAwake, general
    var title: String { ["Toggles", "Keep Awake", "General"][rawValue] }
    var symbol: String { ["switch.2", "cup.and.saucer.fill", "gearshape.fill"][rawValue] }
    var color: Color { [Color.blue, Color.brown, Color.gray][rawValue] }
}

struct VariantB: View {
    var item: BItem
    var dark: Bool
    var preview: NSImage
    var size: CGSize { item == .toggles ? CGSize(width: 1040, height: 772) : CGSize(width: 820, height: item == .general ? 470 : 340) }

    var body: some View {
        MockWindow(size: size, dark: dark) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(BItem.allCases, id: \.self) { i in
                        HStack(spacing: 10) {
                            Image(systemName: i.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                                .frame(width: 24, height: 24)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(i.color.gradient))
                            Text(i.title).font(.system(size: 13, weight: i == item ? .semibold : .regular))
                            Spacer()
                        }
                        .padding(.horizontal, 10).frame(height: 36)
                        .background { if i == item { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.10)) } }
                    }
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.top, 64)
                .frame(width: 200)
                .background(Color.primary.opacity(0.04))
                content.padding(24).padding(.top, 20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    @ViewBuilder var content: some View {
        switch item {
        case .toggles:
            HStack(alignment: .top, spacing: 24) {
                VStack(spacing: 14) {
                    HStack { IconSegment(symbols: ["square.grid.2x2", "list.bullet"], selected: 1); Spacer() }
                    OrderList(order: Sample.order, hidden: Sample.hidden, selected: .wifi, eye: true)
                }
                .frame(width: 400)
                PanelPreviewImage(image: preview, width: 250).frame(maxWidth: .infinity)
            }
        case .keepAwake:
            Card {
                VStack(spacing: 14) {
                    DurationChips(enabled: Sample.enabledMinutes, defaultMinutes: Sample.defaultMinutes).padding(.top, 14)
                    Hairline()
                    SettingsRows.prevent().padding(.horizontal, -14)
                }
                .padding(.horizontal, 14)
            }
        case .general:
            VStack(spacing: 16) {
                Card {
                    SettingsRows.launch(); Hairline().padding(.leading, 14)
                    SettingsRows.accessibility(); Hairline().padding(.leading, 14)
                    SettingsRows.automation()
                }
                Card {
                    SettingsRows.version(); Hairline().padding(.leading, 14)
                    SettingsRows.updates()
                }
            }
        }
    }
}

// MARK: C. One-window dashboard (hybrid)

struct VariantC: View {
    var dark: Bool
    var preview: NSImage
    var body: some View {
        MockWindow(size: CGSize(width: 1120, height: 730), dark: dark) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "switch.2").font(.system(size: 13, weight: .semibold)).foregroundStyle(Tint.accent)
                    Text("Toggle").font(.system(size: 13, weight: .semibold))
                }
                .frame(maxWidth: .infinity).padding(.top, 18)
                HStack(alignment: .top, spacing: 20) {
                    OrderList(order: Sample.order, hidden: Sample.hidden, selected: .wifi, eye: true, rowHeight: 27)
                        .frame(width: 380)
                    PanelPreviewImage(image: preview, width: 262)
                    VStack(spacing: 14) {
                        Card {
                            Row(symbol: "rectangle.grid.2x2", title: "Default view") { IconSegment(symbols: ["square.grid.2x2", "list.bullet"], selected: 0) }
                            Hairline().padding(.leading, 14)
                            SettingsRows.launch()
                        }
                        Card {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 8) {
                                    Image(systemName: "cup.and.saucer.fill").font(.system(size: 13)).foregroundStyle(.brown)
                                    Text("Keep Awake").font(.system(size: 13, weight: .semibold))
                                }
                                chipsGrid()
                            }
                            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            Hairline().padding(.leading, 14)
                            SettingsRows.prevent()
                        }
                        Card {
                            SettingsRows.accessibility(); Hairline().padding(.leading, 14)
                            SettingsRows.automation(); Hairline().padding(.leading, 14)
                            SettingsRows.version(); Hairline().padding(.leading, 14)
                            SettingsRows.updates()
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(width: 330)
                }
                .padding(24).padding(.top, 8)
                Spacer(minLength: 0)
            }
        }
    }
}
