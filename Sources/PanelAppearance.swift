import AppKit
import SwiftUI

enum ExpandedPanelStyle: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

final class ExpandedPanelSettings: ObservableObject {
    private static let key = "ExpandedPanelStyle"
    private let defaults: UserDefaults
    @Published var style: ExpandedPanelStyle {
        didSet { defaults.set(style.rawValue, forKey: Self.key) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        style = defaults.string(forKey: Self.key).flatMap(ExpandedPanelStyle.init(rawValue:)) ?? .system
    }
}

/// The expanded panel palette follows the window's effective appearance.
struct PanelAppearance {
    static let compactBackground = NSColor(srgbRed: 0.025, green: 0.027, blue: 0.03, alpha: 1)

    let colorScheme: ColorScheme
    let artworkColor: NSColor

    private var isDark: Bool { colorScheme == .dark }
    private var surfaceColor: NSColor {
        isDark ? NSColor(srgbRed: 23 / 255, green: 36 / 255, blue: 42 / 255, alpha: 0.73)
               : NSColor(srgbRed: 171 / 255, green: 171 / 255, blue: 171 / 255, alpha: 0.34)
    }
    var backdropMaterial: NSVisualEffectView.Material { isDark ? .popover : .underWindowBackground }
    var backdropOpacity: CGFloat {
        if isDark { return 0.56 }
        // The clear lens contributes diffusion on macOS 26. Keep the
        // secondary window material from washing out its background.
        if #available(macOS 26.0, *) { return 0.46 }
        return 1
    }

    var surface: Color { Color(nsColor: surfaceColor) }

    var progressTint: Color {
        let ink = NSColor(srgbRed: isDark ? 1 : 0, green: isDark ? 1 : 0, blue: isDark ? 1 : 0, alpha: 1)
        guard let artwork = artworkColor.usingColorSpace(.sRGB) else { return Color(nsColor: ink) }
        // Estimate contrast against the least favorable desktop luminance,
        // using the same tint and opacity as the rendered surface.
        let desktop: CGFloat = isDark ? 1 : 0
        let tint = surfaceColor
        func composite(_ channel: CGFloat) -> CGFloat {
            Self.linearize(channel * tint.alphaComponent + desktop * (1 - tint.alphaComponent))
        }
        let reference = 0.2126 * composite(tint.redComponent)
            + 0.7152 * composite(tint.greenComponent)
            + 0.0722 * composite(tint.blueComponent)
        for step in 0...10 {
            let fraction = CGFloat(step) / 10
            guard let candidate = artwork.blended(withFraction: fraction, of: ink)?.usingColorSpace(.sRGB) else { break }
            let luminance = 0.2126 * Self.linearize(candidate.redComponent)
                + 0.7152 * Self.linearize(candidate.greenComponent)
                + 0.0722 * Self.linearize(candidate.blueComponent)
            let contrast = isDark ? (luminance + 0.05) / (reference + 0.05)
                                  : (reference + 0.05) / (luminance + 0.05)
            if contrast >= 3 {
                return Color(nsColor: candidate)
            }
        }
        return Color(nsColor: ink)
    }

    private static func linearize(_ channel: CGFloat) -> CGFloat {
        channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }
}
