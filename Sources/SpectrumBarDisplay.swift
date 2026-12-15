import SwiftUI

struct SpectrumBarDisplay: View {
    let levels: [CGFloat]
    let gradients: [ArtworkPalette.WaveformGradient]
    var darkRim: Double = 0

    private static let barWidth: CGFloat = 2.25
    private static let barSpacing: CGFloat = 1.25
    private static let maximumHeight: CGFloat = 16
    private static let rim = Gradient(stops: [
        .init(color: .white.opacity(0.16), location: 0),
        .init(color: .clear, location: 0.12),
        .init(color: .clear, location: 0.72),
        .init(color: .white.opacity(0.06), location: 1)
    ])

    var body: some View {
        let stripWidth = Self.barWidth * CGFloat(levels.count) + Self.barSpacing * CGFloat(max(0, levels.count - 1))
        // Paint the colored cores and narrow reflections in one pass instead of reshaping six native glass surfaces.
        Canvas { context, size in
            let left = (size.width - stripWidth) / 2
            for (index, pair) in zip(levels, gradients).enumerated() {
                let (level, colors) = pair
                let height = Self.barWidth + (Self.maximumHeight - Self.barWidth) * level
                let rect = CGRect(x: left + CGFloat(index) * (Self.barWidth + Self.barSpacing),
                                  y: (size.height - height) / 2,
                                  width: Self.barWidth, height: height)
                var bar = context
                bar.addFilter(.colorMultiply(Color(white: Double(colors.dimming))))
                bar.opacity = ArtworkPalette.WaveformGradient.opacity
                bar.fill(Capsule().path(in: rect), with: .linearGradient(fillGradient(colors),
                         startPoint: CGPoint(x: rect.midX, y: rect.minY),
                         endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
                bar.opacity = 1
                if darkRim > 0 {
                    context.stroke(Capsule().path(in: rect), with: .color(.black.opacity(0.5 * darkRim)), lineWidth: 0.45)
                }
                bar.stroke(Capsule().inset(by: 0.1).path(in: rect), with: .linearGradient(Self.rim,
                           startPoint: CGPoint(x: rect.minX, y: rect.midY),
                           endPoint: CGPoint(x: rect.maxX, y: rect.midY)), lineWidth: 0.2)
            }
        }
        .frame(width: stripWidth, height: Self.maximumHeight)
        .id(gradients)
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.35), value: gradients)
    }

    private func fillGradient(_ colors: ArtworkPalette.WaveformGradient) -> Gradient {
        let upper = Color(nsColor: colors.top)
        let lower = Color(nsColor: colors.bottom)
        return Gradient(stops: [
            .init(color: upper, location: 0),
            .init(color: upper, location: 0.12),
            .init(color: lower, location: 0.88),
            .init(color: lower, location: 1)
        ])
    }
}
