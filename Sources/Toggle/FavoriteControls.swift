import SwiftUI

struct FavoriteCommands: View {
    @ObservedObject var panel: TogglePanelModel
    let id: ToggleID

    @ViewBuilder var body: some View {
        if let index = panel.state.favorites.firstIndex(of: id) {
            Button("Remove from Favorites", systemImage: "pin.slash") { panel.unpin(id) }
            if index > 0 {
                Button("Move Left", systemImage: "arrow.left") { panel.pin(id, at: index - 1) }
            }
            if index + 1 < panel.state.favorites.count {
                Button("Move Right", systemImage: "arrow.right") { panel.pin(id, at: index + 1) }
            }
        } else if panel.state.favorites.count < TogglePanelState.favoriteLimit {
            Button("Pin to Favorites", systemImage: "pin") { panel.pin(id) }
        } else {
            Menu("Replace Favorite", systemImage: "pin") {
                ForEach(Array(panel.state.favorites.enumerated()), id: \.element) { index, item in
                    Button(item.title) { panel.pin(id, at: index) }
                }
            }
        }
    }
}

struct PinButton: View {
    @ObservedObject var panel: TogglePanelModel
    let id: ToggleID

    var body: some View {
        let pinned = panel.state.favorites.contains(id)
        let full = panel.state.favorites.count == TogglePanelState.favoriteLimit
        let label = pinned ? "Unpin \(id.title)" : "Pin \(id.title)"
        Group {
            if !pinned && full {
                Menu {
                    ForEach(Array(panel.state.favorites.enumerated()), id: \.element) { index, item in
                        Button("Replace \(item.title)") { panel.pin(id, at: index) }
                    }
                } label: {
                    symbol(pinned: false)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            } else {
                Button {
                    if pinned { panel.unpin(id) } else { panel.pin(id) }
                } label: {
                    symbol(pinned: pinned)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 28, height: 28)
        .help(label)
        .accessibilityLabel(label)
    }

    private func symbol(pinned: Bool) -> some View {
        Image(systemName: pinned ? "pin.fill" : "pin")
            .foregroundStyle(pinned ? Color.accentColor : Color.secondary)
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
    }
}

struct FavoritesEditor: View {
    @ObservedObject var panel: TogglePanelModel
    let availability: ToggleAvailability
    @State private var selected = 0
    @State private var targeted: Int?

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                ForEach(0..<TogglePanelState.favoriteLimit, id: \.self) { index in
                    slot(at: index)
                }
            }
            Divider()
            PanelScroll {
                VStack(spacing: 2) {
                    ForEach(panel.state.pinnable) { id in
                        candidate(id)
                    }
                }
            }
            .frame(height: 338)
        }
        .onAppear { selectEmptySlot() }
    }

    private func selectEmptySlot() {
        let count = panel.state.favorites.count
        if count < TogglePanelState.favoriteLimit { selected = count }
    }

    private func slot(at index: Int) -> some View {
        let ids = panel.state.favorites
        let item = ids.indices.contains(index) ? ids[index] : nil
        let emphasized = selected == index || targeted == index
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return ZStack(alignment: .topTrailing) {
            Button {
                selected = min(index, ids.count)
            } label: {
                VStack(spacing: 5) {
                    if let item {
                        ToggleGlyph(symbol: item.symbol(isOn: true), size: 16)
                            .frame(height: 24)
                        Text(item.gridTitle)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .frame(height: 28)
                    } else {
                        Image(systemName: "plus").frame(height: 24)
                        Text("\(index + 1)").frame(height: 28)
                    }
                }
                .font(.caption2)
                .foregroundStyle(emphasized ? Color.accentColor : Color.primary)
                .frame(maxWidth: .infinity)
                .padding(.top, 15)
                .padding(.bottom, 4)
                .background(shape.fill(Color.primary.opacity(emphasized ? 0.09 : 0.04)))
                .overlay(shape.strokeBorder(emphasized ? Color.accentColor : .clear, lineWidth: 2))
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Favorite \(index + 1), \(item?.title ?? "Empty")")
            .help(item.map { "Replace \($0.title)" } ?? "Add Favorite")
            .accessibilityAddTraits(emphasized ? .isSelected : [])
            if let item {
                Button {
                    panel.unpin(item)
                    selectEmptySlot()
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 14))
                        .symbolRenderingMode(.hierarchical)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove \(item.title)")
                .accessibilityLabel("Remove \(item.title) from Favorites")
            }
        }
        .modifier(FavoriteDrag(item: item, panel: panel))
        .dropDestination(for: String.self) { items, _ in
            guard let first = items.first, let id = ToggleID(rawValue: first), !id.inMoreMenu else { return false }
            panel.pin(id, at: min(index, ids.count))
            selectEmptySlot()
            return true
        } isTargeted: { over in
            targeted = over ? index : nil
        }
    }

    private func candidate(_ id: ToggleID) -> some View {
        let current = panel.state.favorites
        let target = current.indices.contains(selected) ? current[selected] : nil
        return Button {
            panel.pin(id, at: min(selected, current.count))
            selectEmptySlot()
        } label: {
            HStack(spacing: 10) {
                ToggleGlyph(symbol: id.symbol(isOn: true), size: 14)
                    .frame(width: 24)
                Text(id.title).font(.callout)
                Spacer()
                if !availability.isEnabled(id) {
                    Text("Unavailable").font(.caption).foregroundStyle(.secondary)
                }
                Image(systemName: target == nil ? "plus.circle" : "arrow.triangle.2.circlepath")
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .draggable(id.rawValue)
        .accessibilityLabel(target.map { "Replace \($0.title) with \(id.title)" } ?? "Pin \(id.title)")
    }
}

struct FavoriteDrag: ViewModifier {
    var item: ToggleID?
    @ObservedObject var panel: TogglePanelModel

    func body(content: Content) -> some View {
        if let item {
            content.draggable(item.rawValue)
                .contextMenu {
                    FavoriteCommands(panel: panel, id: item)
                    LinkCommands(id: item)
                }
        } else {
            content
        }
    }
}
