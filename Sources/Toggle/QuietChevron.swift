import SwiftUI

struct QuietChevron: View {
    var isOpen: Bool
    var pointsUpWhenOpen = true
    var includesHitArea = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: ChevronMark.symbol)
            .font(.system(size: ChevronMark.pointSize, weight: .regular))
            .foregroundStyle(.secondary)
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
