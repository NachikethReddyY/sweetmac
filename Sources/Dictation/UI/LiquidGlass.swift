import SwiftUI

/// The smoked-glass surface the dictation recorder and the screenshot pill sit on: Liquid Glass where
/// the system has it, and solid when Reduce Transparency is on.
struct LiquidGlass<S: InsettableShape>: ViewModifier {
    let shape: S

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        Group {
            if reduceTransparency {
                content.background { shape.fill(Color(white: 0.1)) }
                    .overlay(shape.strokeBorder(.white.opacity(0.3), lineWidth: 1))
            } else if #available(macOS 26.0, *) {
                // The shade is part of the glass, so what is behind still
                // bends through it while white text stays readable.
                content
                    .glassEffect(.regular.tint(.black.opacity(0.30)).interactive(), in: shape)
                    .overlay { highlight }
                    .overlay { rim }
            } else {
                content
                    .background {
                        shape.fill(.regularMaterial)
                        shape.fill(Color(white: 0.09).opacity(0.5))
                    }
                    .overlay { rim }
            }
        }
        .overlay {
            if contrast == .increased { shape.strokeBorder(.white.opacity(0.8), lineWidth: 1) }
        }
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
    }

    /// A soft shine inside the top half.
    private var highlight: some View {
        shape.fill(LinearGradient(colors: [.white.opacity(0.18), .clear], startPoint: .top, endPoint: .center))
            .blendMode(.plusLighter)
            .allowsHitTesting(false)
    }

    /// Light catching the edge: brightest on top, fainter underneath.
    private var rim: some View {
        shape.strokeBorder(
            LinearGradient(
                colors: [.white.opacity(0.65), .white.opacity(0.10), .white.opacity(0.30)],
                startPoint: .top, endPoint: .bottom
            ),
            lineWidth: 1.5
        )
        .allowsHitTesting(false)
    }
}
