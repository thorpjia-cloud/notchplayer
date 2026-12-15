import Foundation

/// The settled panel geometry shared by SwiftUI drawing and AppKit hit testing.
struct NotchLayout: Equatable {
    static let expandedContentHeight: CGFloat = 176
    static let expandedArtworkSize: CGFloat = 156
    static let compactOuterInset: CGFloat = 14
    static let compactHeaderSpacing: CGFloat = 8
    static let compactWaveformSize = CGSize(width: 20, height: 16)
    static let lyricHintDepth: CGFloat = 5
    private static let compactLyricInset: CGFloat = 10
    private static let compactArtworkMaximum: CGFloat = 22
    private static let hardwareClearance: CGFloat = 8
    private static let statusMenuReserve: CGFloat = 420

    let topHeight: CGFloat
    let hardwareWidth: CGFloat
    let lyricWidth: CGFloat

    init(reservedTop: CGFloat = 32, menuBarInset: CGFloat = 0, notchGap: CGFloat? = nil, screenWidth: CGFloat = 0) {
        topHeight = menuBarInset > 0 ? min(reservedTop, menuBarInset) : reservedTop
        hardwareWidth = notchGap.map { max(130, $0) } ?? 164
        // Leave room for the widest compact hover state and the screen's status items.
        let rightWing = hardwareWidth / 2 + Self.compactOuterInset + Self.compactArtworkMaximum + Self.hardwareClearance + 6
        let room = screenWidth / 2 - Self.statusMenuReserve - rightWing - Self.compactLyricInset
        lyricWidth = room >= 96 ? min(180, floor(room)) : 0
    }

    var compactArtworkSize: CGFloat { min(Self.compactArtworkMaximum, topHeight - 8) }

    func compactSize(hovering: Bool, lyrics: Bool = false) -> CGSize {
        // Reserve space for the full-size artwork even on a shorter menu bar.
        let wing = Self.compactOuterInset + Self.compactArtworkMaximum + Self.hardwareClearance
        return CGSize(width: hardwareWidth + 2 * wing + (hovering ? 12 : 0) + lyricExtension(visible: lyrics), height: topHeight)
    }

    func lyricExtension(visible: Bool) -> CGFloat {
        visible && lyricWidth > 0 ? lyricWidth + Self.compactLyricInset : 0
    }

    func compactLyricHintRect(in panel: CGRect, hovering: Bool) -> CGRect {
        let rightWing = (compactSize(hovering: hovering).width - hardwareWidth) / 2
        return CGRect(x: panel.midX + hardwareWidth / 2, y: panel.maxY - topHeight,
                      width: rightWing, height: topHeight)
    }

    func compactGlassSpan(width: CGFloat, shift: CGFloat, lyricExtension: CGFloat) -> CGFloat {
        let rightWing = max(0, (width - hardwareWidth) / 2 - shift)
        let exposure = min(1, max(0, lyricExtension / 48))
        return min(width, 2 * shift + rightWing * exposure)
    }

    func lyricTrailingPadding(hovering: Bool) -> CGFloat {
        // Divide the hover wing's additional six points equally around the centered lyric column.
        Self.compactLyricInset - Self.compactHeaderSpacing + (hovering ? 3 : 0)
    }

    var expandedSize: CGSize {
        CGSize(width: 420, height: topHeight + Self.expandedContentHeight)
    }

    func expandedArtworkRect(in panel: CGRect, horizontalInset: CGFloat, verticalInset: CGFloat) -> CGRect {
        CGRect(x: panel.midX - expandedSize.width / 2 + horizontalInset,
               y: panel.maxY - topHeight - verticalInset - Self.expandedArtworkSize,
               width: Self.expandedArtworkSize, height: Self.expandedArtworkSize)
    }

    static func panelFrame(on screen: CGRect, layout: NotchLayout = NotchLayout()) -> CGRect {
        // Keep the host centered on the camera. Only the drawn lyrics wing shifts right.
        let lyrics = layout.lyricExtension(visible: true)
        let hover = layout.compactSize(hovering: true, lyrics: true)
        let rightReach = (hover.width + lyrics) / 2
        let halfWidth = max(330, ceil(rightReach + 16))
        return CGRect(x: screen.midX - halfWidth, y: screen.maxY - 320, width: 2 * halfWidth, height: 320)
    }

    func interactionRect(in panel: CGRect, expanded: Bool, hovering: Bool, lyrics: Bool = false) -> CGRect {
        // Hit testing follows the settled state, independent of in-flight drawing animations.
        let size = expanded ? expandedSize : compactSize(hovering: hovering, lyrics: lyrics)
        let inset: CGFloat = expanded ? 14 : 6 * topHeight / 32
        let shift = expanded ? 0 : lyricExtension(visible: lyrics) / 2
        return CGRect(x: panel.midX + shift - size.width / 2 + inset,
                      y: panel.maxY - size.height,
                      width: size.width - 2 * inset, height: size.height)
    }
}
