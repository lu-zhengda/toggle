import SwiftUI

private struct PanelHeaderPressedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var panelHeaderPressed: Bool {
        get { self[PanelHeaderPressedKey.self] }
        set { self[PanelHeaderPressedKey.self] = newValue }
    }
}

struct QuietChevron: View {
    var isOpen: Bool
    var pointsUpWhenOpen = true
    var includesHitArea = true
    var emphasized = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.panelHeaderPressed) private var pressed

    var body: some View {
        Image(systemName: ChevronMark.symbol)
            .font(.system(size: ChevronMark.pointSize, weight: emphasized || pressed ? .semibold : .regular))
            .foregroundStyle(emphasized || pressed ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .drawingGroup()
            .rotationEffect(.degrees(rotation))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: isOpen)
            .frame(width: ChevronMark.pointSize, height: ChevronMark.pointSize)
            .padding(.trailing, includesHitArea ? ChevronMark.trailingGap : 0)
            .frame(
                width: includesHitArea ? ChevronMark.hitSide : nil,
                height: includesHitArea ? ChevronMark.hitSide : nil,
                alignment: .trailing
            )
            .contentShape(Rectangle())
    }

    private var rotation: Double {
        pointsUpWhenOpen
            ? ChevronMark.menuRotation(isOpen: isOpen)
            : ChevronMark.disclosureRotation(isOpen: isOpen)
    }
}
