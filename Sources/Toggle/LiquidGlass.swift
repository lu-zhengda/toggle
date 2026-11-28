import SwiftUI

extension View {
    func adaptiveGlass<S: InsettableShape>(
        tint: Color? = nil,
        interactive: Bool = false,
        in shape: S
    ) -> some View {
        modifier(AdaptiveGlassModifier(tint: tint, interactive: interactive, shape: shape))
    }
}

struct AdaptiveGlassModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var tint: Color?
    var interactive: Bool
    var shape: S

    func body(content: Content) -> some View {
        applied(content)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Color.primary.opacity(0.55), lineWidth: 1)
                }
            }
    }

    @ViewBuilder
    private func applied(_ content: Content) -> some View {
        if reduceTransparency {
            opaque(content)
        } else {
            translucent(content)
        }
    }

    @ViewBuilder
    private func opaque(_ content: Content) -> some View {
        let filled = content.background(Color(nsColor: .windowBackgroundColor), in: shape)
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            filled.glassEffect(.identity, in: shape)
        } else {
            filled
        }
        #else
        filled
        #endif
    }

    @ViewBuilder
    private func translucent(_ content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            content.glassEffect(modernGlass, in: shape)
        } else {
            content.background(.regularMaterial, in: shape)
        }
        #else
        content.background(.regularMaterial, in: shape)
        #endif
    }

    #if compiler(>=6.2)
    @available(macOS 26, *)
    private var modernGlass: Glass {
        var glass: Glass = .regular
        if let tint {
            glass = glass.tint(tint)
        }
        if interactive {
            glass = glass.interactive()
        }
        return glass
    }
    #endif
}

struct PanelCardBackground: View {
    var cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Self.fill(colorScheme))
    }

    static func fill(_ colorScheme: ColorScheme) -> Color {
        switch colorScheme {
        case .dark:
            Color.white.opacity(0.04)
        case .light:
            Color.black.opacity(0.04)
        @unknown default:
            Color.primary.opacity(0.04)
        }
    }
}
