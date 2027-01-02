import AppKit
import Combine
import SwiftUI

struct SpectrumBarDisplay: NSViewRepresentable {
    let spectrum: AudioSpectrum
    let gradients: [ArtworkPalette.WaveformGradient]
    var darkRim: Double = 0

    private static let barWidth: CGFloat = 2.25
    private static let spacing: CGFloat = 1.25
    private static let barCount = SpectrumAnalyzer.ranges.count
    static let height: CGFloat = 16
    static let width = barWidth * CGFloat(barCount) + spacing * CGFloat(barCount - 1)

    func makeNSView(context: Context) -> BarsView { BarsView(frame: .zero) }
    func updateNSView(_ view: BarsView, context: Context) {
        view.setColors(gradients, darkRim: darkRim)
        view.observe(spectrum)
    }
    static func dismantleNSView(_ view: BarsView, coordinator: ()) { view.stopObserving() }

    final class BarsView: NSView {
        private struct Bar {
            let fill: CAGradientLayer
            let reflection: CALayer
        }

        private static let reflections = (0..<barCount).map { index in
            reflection(dimming: 1 - 0.32 * CGFloat(index) / CGFloat(barCount - 1))
        }
        private var bars: [Bar] = []
        private var levels = [CGFloat](repeating: 0, count: barCount)
        private var gradients: [ArtworkPalette.WaveformGradient] = []
        private var darkRim: Double = 0
        private weak var spectrum: AudioSpectrum?
        private var subscription: AnyCancellable?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            let backing = CALayer()
            layer = backing
            for reflection in Self.reflections {
                let bar = CAGradientLayer()
                bar.startPoint = CGPoint(x: 0.5, y: 0)
                bar.endPoint = CGPoint(x: 0.5, y: 1)
                bar.locations = [0, 0.12, 0.88, 1]
                bar.cornerRadius = barWidth / 2
                bar.masksToBounds = true

                // Stretch the center of the reflection, preserving the round ends.
                let rim = CALayer()
                rim.contents = reflection
                rim.contentsScale = 8
                rim.contentsCenter = CGRect(x: 0, y: barWidth / (2 * height), width: 1, height: 1 - barWidth / height)
                bar.addSublayer(rim)
                backing.addSublayer(bar)
                bars.append(Bar(fill: bar, reflection: rim))
            }
            layoutBars()
        }

        required init?(coder: NSCoder) { nil }

        override var isOpaque: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func observe(_ spectrum: AudioSpectrum) {
            guard self.spectrum !== spectrum else { return }
            stopObserving()
            self.spectrum = spectrum
            subscription = spectrum.levelUpdates.sink { [weak self] levels in
                guard let self, levels != self.levels else { return }
                self.levels = levels
                self.layoutBars()
            }
        }

        func stopObserving() {
            subscription?.cancel()
            subscription = nil
            spectrum = nil
        }

        override func layout() {
            super.layout()
            layoutBars()
        }

        private func layoutBars() {
            let startX = bounds.midX - width / 2
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (index, pair) in zip(bars, levels).enumerated() {
                let (bar, value) = pair
                let barHeight = barWidth + (height - barWidth) * value
                let frame = CGRect(x: startX + CGFloat(index) * (barWidth + spacing),
                                   y: bounds.midY - barHeight / 2, width: barWidth, height: barHeight)
                if bar.fill.frame != frame {
                    bar.fill.frame = frame
                    bar.reflection.frame = bar.fill.bounds
                }
            }
            CATransaction.commit()
        }

        func setColors(_ gradients: [ArtworkPalette.WaveformGradient], darkRim: Double) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if self.gradients != gradients {
                for (layers, gradient) in zip(bars, gradients) {
                    let bar = layers.fill
                    // The backing layer is unflipped, so its gradient starts at the bottom.
                    let bottom = Self.coreColor(gradient.bottom, dimming: gradient.dimming)
                    let top = Self.coreColor(gradient.top, dimming: gradient.dimming)
                    let colors = [bottom, bottom, top, top]
                    let previous = bar.presentation()?.colors ?? bar.colors
                    bar.colors = colors
                    if let previous {
                        let animation = CABasicAnimation(keyPath: "colors")
                        animation.fromValue = previous
                        animation.toValue = colors
                        animation.duration = 0.35
                        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                        bar.add(animation, forKey: "palette")
                    }
                }
                self.gradients = gradients
            }
            if self.darkRim != darkRim {
                for bar in bars {
                    bar.fill.borderWidth = darkRim > 0 ? 0.45 : 0
                    bar.fill.borderColor = NSColor.black.withAlphaComponent(0.5 * darkRim).cgColor
                }
                self.darkRim = darkRim
            }
            CATransaction.commit()
        }

        private static func coreColor(_ color: NSColor, dimming: CGFloat) -> CGColor {
            let rgb = color.usingColorSpace(.sRGB) ?? .white
            return NSColor(srgbRed: rgb.redComponent * dimming, green: rgb.greenComponent * dimming,
                           blue: rgb.blueComponent * dimming,
                           alpha: rgb.alphaComponent * ArtworkPalette.WaveformGradient.opacity).cgColor
        }

        private static func reflection(dimming: CGFloat) -> CGImage? {
            let scale: CGFloat = 8
            let rect = CGRect(x: 0, y: 0, width: barWidth, height: height)
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            guard let context = CGContext(data: nil, width: Int(rect.width * scale), height: Int(rect.height * scale),
                                          bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            let colors = [0.16, 0, 0, 0.06].map { alpha in
                NSColor(srgbRed: dimming, green: dimming, blue: dimming, alpha: alpha).cgColor
            }
            guard let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray,
                                            locations: [0, 0.12, 0.72, 1]) else { return nil }
            context.scaleBy(x: scale, y: scale)
            context.setLineWidth(0.2)
            context.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.1, dy: 0.1),
                                   cornerWidth: barWidth / 2 - 0.1, cornerHeight: barWidth / 2 - 0.1, transform: nil))
            context.replacePathWithStrokedPath()
            context.clip()
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: barWidth, y: 0), options: [])
            return context.makeImage()
        }
    }
}
