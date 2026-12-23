import AppKit
import SwiftUI
import Combine

final class NookModel: ObservableObject {
    @Published var musicVisible = false
    @Published var acceptsInteraction = false
    @Published var layout = NotchLayout()
    @Published var expanded = false {
        didSet { if oldValue != expanded { expansionChanged?() } }
    }
    var expansionChanged: (() -> Void)?
    @Published var nativeGlassIsActive = false
    @Published var usesBlackHeader = false
    @Published var pinned = false
    @Published var hovering = false
    @Published var lyricsEnabled = true
    @Published private(set) var wantsLyrics = true
    @Published private(set) var lyricsReady = false
    @Published private(set) var compactLyricsTransitioning = false
    private var lyricTransitionGeneration = 0
    @Published var lyricHintAvailable = false
    @Published var menuBarUsesLightText = true
    var showsLyrics: Bool { wantsLyrics && lyricsReady && layout.lyricWidth > 0 }
    private enum LyricHintHover { case outside, regularWidth, hoverWidth }
    @Published private var lyricHintHover: LyricHintHover = .outside
    var compactHovering: Bool { hovering || lyricHintHover == .hoverWidth }
    var lyricHintEligible: Bool {
        lyricsEnabled && !showsLyrics && lyricHintAvailable && layout.lyricWidth > 0
    }
    var showsLyricHint: Bool { !expanded && !compactLyricsTransitioning && lyricHintHover != .outside && lyricHintEligible }
    var compactSize: CGSize { layout.compactSize(hovering: compactHovering, lyrics: showsLyrics) }
    var lyricExtension: CGFloat { layout.lyricExtension(visible: showsLyrics) }
    @Published var scrubbing = false
    @Published private(set) var outputPickerPresented = false
    weak var outputPickerButton: NSButton?
    weak var audioOutputStrip: AudioOutputStripView?
    @Published var artworkSwipeOffset: CGFloat = 0
    @Published var incomingArtworkOpacity: Double = 0
    @Published var artworkSlide: ArtworkSlide?
    var canSwipeArtwork: Bool { artworkSlide == nil || artworkSlide?.phase == .waiting }
    var artworkSwipeActive = false
    private(set) var expandedArtworkReady = false
    private var expansionGeneration = 0
    var requestClose: (() -> Void)?
    var showSettings: (() -> Void)?
    var checkForUpdates: (() -> Void)?
    private var closeWork: DispatchWorkItem?
    var spring: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .easeOut(duration: 0.18)
            : .spring(response: 0.56, dampingFraction: 0.9, blendDuration: 0)
    }
    var closingAnimation: Animation {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .easeOut(duration: 0.15)
            : .spring(response: 0.42, dampingFraction: 0.94, blendDuration: 0)
    }
    let resetSpring = Animation.spring(response: 0.5, dampingFraction: 1, blendDuration: 0)
    var hoverFeedback: () -> Void = {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
    private var lastFeedback = Date.distantPast
    // Hover previews the compact panel; opening requires a separate action.
    func open() {
        guard musicVisible && acceptsInteraction else { return }
        closeWork?.cancel()
        guard !expanded else { return }
        expansionGeneration += 1
        let generation = expansionGeneration
        withAnimation(spring, completionCriteria: .removed) {
            expanded = true
        } completion: { [weak self] in
            guard let self, self.expanded, self.expansionGeneration == generation else { return }
            self.expandedArtworkReady = true
        }
    }
    func prepareForHide() {
        closeWork?.cancel()
        pinned = false; scrubbing = false; hovering = false
        lyricHintHover = .outside
        expandedArtworkReady = false
        expanded = false
    }
    func close(force: Bool = false) {
        guard force || (!pinned && !scrubbing && !outputPickerPresented && !artworkSwipeActive) else { return }
        closeWork?.cancel()
        expandedArtworkReady = false
        withAnimation(closingAnimation) { expanded = false }
    }
    func hover(_ value: Bool) {
        guard acceptsInteraction else { return }
        guard value != hovering else { return }
        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) { hovering = value }
        if value {
            closeWork?.cancel()
            if !expanded && Date().timeIntervalSince(lastFeedback) > 0.2 {
                lastFeedback = Date()
                hoverFeedback()
            }
        } else { scheduleClose() }
    }
    func setLyrics(wanted: Bool, ready: Bool) {
        guard wanted != wantsLyrics || ready != lyricsReady else { return }
        let newVisibility = wanted && ready && layout.lyricWidth > 0
        let movesCompactWing = musicVisible && !expanded && showsLyrics != newVisibility
        guard movesCompactWing else {
            wantsLyrics = wanted
            lyricsReady = ready
            return
        }
        lyricTransitionGeneration += 1
        let generation = lyricTransitionGeneration
        let animation: Animation = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            ? .easeInOut(duration: 0.15) : resetSpring
        withAnimation(animation, completionCriteria: .removed) {
            compactLyricsTransitioning = true
            lyricHintHover = .outside
            wantsLyrics = wanted
            lyricsReady = ready
        } completion: { [weak self] in
            guard let self, self.lyricTransitionGeneration == generation else { return }
            self.compactLyricsTransitioning = false
        }
    }

    func hoverLyricSide(_ inside: Bool) {
        let next: LyricHintHover = inside ? (compactHovering ? .hoverWidth : .regularWidth) : .outside
        guard next != lyricHintHover else { return }
        let animation: Animation? = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeInOut(duration: 0.15)
        withAnimation(animation) {
            lyricHintHover = next
        }
    }

    func scheduleClose() {
        closeWork?.cancel()
        guard acceptsInteraction && !pinned && !scrubbing && !outputPickerPresented && !artworkSwipeActive else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.hovering, !self.pinned, !self.scrubbing, !self.outputPickerPresented, !self.artworkSwipeActive else { return }
            self.close()
        }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }
    func setOutputPickerPresented(_ presented: Bool) {
        if outputPickerPresented != presented { outputPickerPresented = presented }
        if presented { closeWork?.cancel() } else { scheduleClose() }
    }
}
struct StableBackdrop: NSViewRepresentable {
    var expanded: Bool
    var material: NSVisualEffectView.Material = .hudWindow
    var opacity: CGFloat = 0.38
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        // Keep the blur independent of which app owns keyboard focus.
        view.state = .active
        view.appearance = nil
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.state = .active
        view.appearance = nil
        view.material = material
        view.alphaValue = expanded ? opacity : 0
    }
}

// Derive light timing from the same reversible progress as the expanding geometry.
private func glassReveal(_ progress: CGFloat, from start: CGFloat, to end: CGFloat) -> Double {
    let t = min(1, max(0, (progress - start) / (end - start)))
    return Double(t * t * (3 - 2 * t))
}

struct SiriGlassSurface: View {
    var nativeGlassIsActive: Bool
    var usesBlackHeader: Bool
    var topHeight: CGFloat
    var reveal: Double
    var panelAppearance: PanelAppearance
    var outline: NotchOutline
    private var nativeLensOutline: NotchOutline {
        var lens = outline
        lens.opticalTopExtension = 32
        return lens
    }
    var body: some View {
        ZStack {
            if #available(macOS 26.0, *) {
                if panelAppearance.usesLightBackdrop {
                    // A restrained native blur softens high-frequency details underneath
                    // the existing clear lens without changing the 50% neutral surface.
                    StableBackdrop(expanded: true, material: .popover, opacity: 0.14)
                        .clipShape(outline).opacity(reveal)
                }
                // Full native optics need the active window path; masking them suppresses the actual lensing.
                Color.clear
                    .glassEffect(.clear.interactive(false), in: nativeLensOutline)
                    .glassEffectTransition(.identity)
                    .opacity(nativeGlassIsActive ? reveal : 0)
                    .environment(\.appearsActive, true)
                    .materialActiveAppearance(.active)
            } else {
                StableBackdrop(expanded: true).clipShape(outline).opacity(reveal)
            }
            outline.fill(panelAppearance.surface).opacity(reveal)
            // GeometryReader prevents the transition layer's fixed height from enlarging the collapsed background.
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    Color.clear.frame(height: min(topHeight, geometry.size.height))
                    LinearGradient(stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black.opacity(0.84), location: 0.20),
                        .init(color: .black.opacity(0.42), location: 0.45),
                        .init(color: .black.opacity(0.12), location: 0.70),
                        .init(color: .black.opacity(0.02), location: 0.88),
                        .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                    .frame(height: min(8, max(0, geometry.size.height - topHeight)))
                    Spacer(minLength: 0)
                }
            }
            .clipShape(outline)
            .opacity(usesBlackHeader ? reveal : 0)

        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct GlassExteriorMask: Shape {
    var margin: CGFloat
    var outline: NotchOutline
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        let innerSize = CGSize(width: max(0, rect.width - margin * 2),
                               height: max(0, rect.height - margin * 2))
        path.addPath(outline.path(in: CGRect(origin: .zero, size: innerSize))
            .offsetBy(dx: margin, dy: margin))
        return path
    }
}

struct GlassLiftShadow: View {
    var progress: CGFloat
    var outline: NotchOutline
    var body: some View {
        GeometryReader { geometry in
            let margin: CGFloat = 36
            // Cut out the lens interior so lift and contact shadows cannot tint the clear center.
            outline.fill(.black)
                .frame(width: geometry.size.width, height: geometry.size.height)
                .shadow(color: .black.opacity(0.18), radius: 12, y: 7)
                .shadow(color: .black.opacity(0.16), radius: 2.5, y: 1.5)
                .padding(margin)
                .mask { GlassExteriorMask(margin: margin, outline: outline).fill(.white, style: FillStyle(eoFill: true)) }
                .offset(x: -margin, y: -margin)
        }
        .opacity(glassReveal(progress, from: 0.22, to: 0.92))
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct GlassReflectionStroke: View {
    var topHeight: CGFloat
    var progress: CGFloat
    var outline: NotchOutline
    private var rim: NotchOutline {
        var shape = outline
        shape.drawsTopEdge = false
        return shape
    }
    var body: some View {
        // A directional hairline stays legible between the sparse native specular peaks.
        rim
            .stroke(LinearGradient(stops: [
                .init(color: .white.opacity(0.08), location: 0),
                .init(color: .white.opacity(0.55), location: 0.24),
                .init(color: .white.opacity(0.08), location: 0.48),
                .init(color: .white.opacity(0.20), location: 0.78),
                .init(color: .white.opacity(0.12), location: 1)
            ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.0)
            .shadow(color: .black.opacity(0.16), radius: 0.35, y: 0.5)
            .mask {
                GeometryReader { geometry in
                    VStack(spacing: 0) {
                        Color.clear.frame(height: min(topHeight, geometry.size.height))
                        LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
                            .frame(height: min(8, max(0, geometry.size.height - topHeight)))
                        Color.white
                    }
                }
            }
            .opacity(glassReveal(progress, from: 0.22, to: 0.90))
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct CompactLyricGlass: View {
    let outline: NotchOutline
    let layout: NotchLayout
    let shift: CGFloat
    let lyricsExtension: CGFloat
    let hint: CGFloat
    let usesLightText: Bool

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let span = layout.compactGlassSpan(width: width, shift: shift, lyricExtension: lyricsExtension)
            let seam = width - span
            let tip = max(0, hint - lyricsExtension)
            let radius = NotchCorners.bottomRadius(height: geometry.size.height, compactHeight: outline.compactHeight)
            // The same lens carries the hover tip and the lyrics. Its inner highlight stays under the black wing.
            let start = max(0, seam - 36)
            CompactGlassLens(outline: outline, usesLightText: usesLightText)
                .frame(width: width - start + tip, height: geometry.size.height)
                .offset(x: start)
                .opacity(glassReveal(span + tip, from: 0, to: NotchLayout.lyricHintDepth))

            let black = PanelAppearance.compactBackground.blended(withFraction: min(1, span / 16), of: .black)
            outline.fill(Color(nsColor: black ?? PanelAppearance.compactBackground))
                .mask(alignment: .leading) {
                    UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0,
                                            bottomTrailingRadius: radius * min(1, span / 16),
                                            topTrailingRadius: 0, style: .continuous)
                        .frame(width: seam)
                }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct CompactGlassLens: View {
    let outline: NotchOutline
    let usesLightText: Bool

    @ViewBuilder var body: some View {
        if #available(macOS 26.0, *) {
            var nativeOutline: NotchOutline {
                var shape = outline
                shape.opticalTopExtension = 32
                return shape
            }
            Color.clear
                .glassEffect(.clear, in: nativeOutline)
                .glassEffectTransition(.identity)
                .environment(\.appearsActive, true)
                .environment(\.colorScheme, usesLightText ? .dark : .light)
                .materialActiveAppearance(.active)
        } else {
            StableBackdrop(expanded: true).clipShape(outline)
        }
    }
}

private struct NotchMorph<Header: View, Controls: View>: View, Animatable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var nativeGlassIsActive: Bool
    var usesBlackHeader: Bool
    var panelAppearance: PanelAppearance
    var progress: CGFloat
    var presence: CGFloat
    var layout: NotchLayout
    var closedSize: CGSize
    var compactShift: CGFloat
    var lyricHintProgress: CGFloat
    var menuBarUsesLightText: Bool
    let header: (CGFloat, CGFloat) -> Header
    let controls: Controls
    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>,
        AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>>> {
        get {
            .init(.init(progress, presence),
                  .init(.init(closedSize.width, closedSize.height), .init(compactShift, lyricHintProgress)))
        }
        set {
            progress = newValue.first.first; presence = newValue.first.second
            closedSize = CGSize(width: newValue.second.first.first, height: newValue.second.first.second)
            compactShift = newValue.second.second.first
            lyricHintProgress = newValue.second.second.second
        }
    }
    var body: some View {
        let topHeight = layout.topHeight
        let size = GlassMotion.size(progress: progress, closed: closedSize, open: layout.expandedSize)
        let tension = reduceMotion ? 0 : GlassMotion.presenceTension(progress: presence) * (1 - min(1, max(0, progress)))
        let outline = NotchOutline(compactHeight: topHeight, compactTension: tension)
        let lyricsExtension = compactShift * 2
        let shift = compactShift * (1 - min(1, max(0, progress))) * min(1, max(0, presence))
        let expandedGlassReveal = GlassMotion.expandedSurfaceReveal(progress: progress)
        return VStack(spacing: 0) {
            header(closedSize.width, lyricsExtension)
            controls
        }
            .frame(width: (reduceMotion ? size.width : GlassMotion.presenceWidth(progress: presence, notchWidth: layout.hardwareWidth, visibleWidth: size.width)),
                   height: size.height, alignment: .top)
            .modifier(NotchCornerContainer(topHeight: topHeight, height: size.height))
            .clipShape(outline)
            .background {
                ZStack {
                    CompactLyricGlass(outline: outline, layout: layout, shift: shift, lyricsExtension: lyricsExtension,
                                      hint: NotchLayout.lyricHintDepth * min(1, max(0, lyricHintProgress)),
                                      usesLightText: menuBarUsesLightText)
                        .opacity(1 - expandedGlassReveal)
                    SiriGlassSurface(nativeGlassIsActive: nativeGlassIsActive, usesBlackHeader: usesBlackHeader, topHeight: topHeight,
                                     reveal: expandedGlassReveal, panelAppearance: panelAppearance, outline: outline)
                }
            }
            .background { GlassLiftShadow(progress: progress, outline: outline) }
            .overlay { GlassReflectionStroke(topHeight: usesBlackHeader ? topHeight : 0, progress: progress, outline: outline) }
            .overlay {
                // Only dark menu bars need an opaque cap; the native lens remains continuous underneath.
                Color.black.frame(height: topHeight)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .clipShape(outline)
                    .opacity(usesBlackHeader ? glassReveal(progress, from: 0, to: 1) : 0)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .opacity(glassReveal(presence, from: 0, to: 0.28))
            .offset(x: shift)
    }
}

private struct PanelContentMotion: AnimatableModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var progress: CGFloat
    var cover = false
    var compact = false
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View {
        let reveal = compact ? GlassMotion.compactReveal(progress: progress) : GlassMotion.contentReveal(progress: progress)
        content
            .opacity(Double(reveal))
            .allowsHitTesting(reveal > 0.95)
            .scaleEffect(reduceMotion || !cover ? 1 : 0.86 + 0.14 * reveal, anchor: .topLeading)
            .offset(y: reduceMotion || compact ? 0 : -8 * (1 - reveal))
    }
}

private struct CompactWingReveal: AnimatableModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var progress: CGFloat
    var inwardOffset: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View {
        let reveal = glassReveal(progress, from: 0.24, to: 0.94)
        content.opacity(reveal)
            .offset(x: reduceMotion ? 0 : inwardOffset * (1 - reveal))
    }
}

struct MusicView: View {
    @ObservedObject var model: NookModel
    @ObservedObject var media: MediaService
    @Environment(\.colorScheme) private var colorScheme
    private var panelAppearance: PanelAppearance {
        PanelAppearance(colorScheme: colorScheme, artworkColor: media.artworkColors.primary)
    }
    var body: some View {
        VStack(spacing: 0) {
            NotchMorph(nativeGlassIsActive: model.nativeGlassIsActive, usesBlackHeader: model.usesBlackHeader, panelAppearance: panelAppearance,
                       progress: model.expanded ? 1 : 0, presence: model.musicVisible ? 1 : 0,
                       layout: model.layout, closedSize: model.compactSize, compactShift: model.lyricExtension / 2,
                       lyricHintProgress: model.showsLyricHint ? 1 : 0, menuBarUsesLightText: model.menuBarUsesLightText,
                       header: { width, extensionWidth in
                           header(width: width, lyricsExtension: extensionWidth)
                               .modifier(PanelContentMotion(progress: model.expanded ? 1 : 0, compact: true))
                               .allowsHitTesting(!model.expanded)
                               .accessibilityHidden(model.expanded)
                       },
                       controls: controls
                           .frame(width: model.layout.expandedSize.width)
                           .allowsHitTesting(model.expanded)
                           .accessibilityHidden(!model.expanded))
            .contentShape(NotchOutline(compactHeight: model.layout.topHeight))
            .contextMenu {
                Button("设置…") { model.showSettings?() }
                Button("检查更新…") { model.checkForUpdates?() }
                Divider()
                Button("使用说明") {
                    if let url = Bundle.main.url(forResource: "使用说明", withExtension: "txt") { NSWorkspace.shared.open(url) }
                }
                Button("重新连接播放器", action: media.reconnect)
                Divider()
                Button("退出 notchplayer") { NSApp.terminate(nil) }
            }
            .overlay {
                if !model.expanded {
                    Button { model.open() } label: {
                        Color.clear.contentShape(NotchOutline(compactHeight: model.layout.topHeight))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("展开音乐播放器")
                }
            }
            .allowsHitTesting(model.acceptsInteraction)
            .accessibilityHidden(!model.acceptsInteraction)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(.all)
        .environment(\.appearsActive, true)
    }
    private func header(width: CGFloat, lyricsExtension: CGFloat) -> some View {
        let wave = NotchLayout.compactWaveformSize
        let lyricTrailingInset = model.layout.lyricTrailingPadding(hovering: model.compactHovering)
        let textWidth = min(model.layout.lyricWidth, max(0, lyricsExtension - 10))
        return HStack(spacing: NotchLayout.compactHeaderSpacing) {
            cover(size: model.layout.compactArtworkSize, expanded: false).accessibilityLabel("展开音乐播放器")
                .modifier(CompactWingReveal(progress: model.musicVisible ? 1 : 0, inwardOffset: 12))
            Spacer(minLength: 0)
            bars(darkRim: model.menuBarUsesLightText ? 0 : glassReveal(lyricsExtension, from: 0, to: 18))
                .frame(width: wave.width, height: wave.height)
                .accessibilityLabel(media.playing ? "正在播放" : "播放已暂停")
                .modifier(CompactWingReveal(progress: model.musicVisible ? 1 : 0, inwardOffset: -12))
        }
        .padding(.horizontal, NotchLayout.compactOuterInset)
        .frame(width: width, height: model.layout.topHeight)
        .overlay(alignment: .trailing) {
            CompactLyricLine(lyrics: media.lyrics, usesLightText: model.menuBarUsesLightText)
                .frame(width: model.layout.lyricWidth)
                .frame(width: textWidth)
                .clipped()
                .padding(.trailing, NotchLayout.compactOuterInset + wave.width + NotchLayout.compactHeaderSpacing + lyricTrailingInset)
                .opacity(glassReveal(textWidth, from: min(32, model.layout.lyricWidth / 3),
                                     to: max(65, model.layout.lyricWidth * 0.65)))
                .allowsHitTesting(false)
                .accessibilityHidden(!model.showsLyrics)
        }
    }
    private var controls: some View {
        HStack(alignment: .center, spacing: 16) {
            expandedCover
                .modifier(PanelContentMotion(progress: model.expanded ? 1 : 0, cover: true))
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    MarqueeTitle(text: media.title, fontSize: 15, lineHeight: 18, active: model.expanded)
                    Text(media.artist).font(.system(size: 12))
                        .lineLimit(1).truncationMode(.tail).help(media.artist)
                        .foregroundStyle(.primary.opacity(0.85))
                        .frame(height: 15, alignment: .leading)
                    if !media.album.isEmpty {
                        Text(media.album).font(.system(size: 11))
                            .lineLimit(1).truncationMode(.tail).help(media.album)
                            .foregroundStyle(.secondary)
                            .frame(height: 14, alignment: .leading)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).frame(height: 47, alignment: .top)
                Spacer(minLength: 0)
                PlaybackProgressControl(progress: media.progress, duration: media.duration,
                                        available: media.available, accent: panelAppearance.progressTint, seek: media.seek,
                                        showsTimes: true) { editing in
                    model.scrubbing = editing
                    if !editing { model.scheduleClose() }
                }.frame(height: 22)
                Spacer(minLength: 0)
                HStack(spacing: 14) {
                    Button(action: media.previous) {
                        Image(systemName: "backward.fill").font(.system(size: 17)).frame(width: 40, height: 30)
                    }.accessibilityLabel("上一首").help("上一首")
                    Button(action: media.toggle) {
                        Image(systemName: media.playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 24))
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 44, height: 30)
                    }.accessibilityLabel(media.playing ? "暂停" : "播放")
                    Button(action: media.next) {
                        Image(systemName: "forward.fill").font(.system(size: 17)).frame(width: 40, height: 30)
                    }.accessibilityLabel("下一首").help("下一首")
                }
                .buttonStyle(TransportButtonStyle(cornerRadius: NotchCorners.radius * model.layout.topHeight / 32))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.primary)
                .disabled(!media.available)
                .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
                AudioOutputPicker(volume: media.volume, expanded: model.expanded,
                                  menuPresented: model.outputPickerPresented,
                                  presentationChanged: model.setOutputPickerPresented,
                                  editingChanged: { editing in
                                      model.scrubbing = editing
                                      if !editing { model.scheduleClose() }
                                  }, stripReady: { strip in
                                      model.audioOutputStrip = strip
                                      model.outputPickerButton = strip.deviceButton
                                  })
                    .frame(maxWidth: .infinity).frame(height: 40)
                    .background { DeviceCornerBackground(isPressed: model.outputPickerPresented) }
            }
            .frame(maxWidth: .infinity).frame(height: NotchLayout.expandedArtworkSize)
            .modifier(PanelContentMotion(progress: model.expanded ? 1 : 0))
        }
        .padding(.horizontal, NotchCorners.expandedContentInset(topHeight: model.layout.topHeight))
        .padding(.vertical, NotchCorners.contentInset)
        .frame(height: NotchLayout.expandedContentHeight)
    }
    private var expandedCover: some View {
        let size = NotchLayout.expandedArtworkSize
        let offset = model.artworkSwipeOffset
        let face = coverImage(media.artwork, size: size)
        return ZStack {
            if let slide = model.artworkSlide {
                face
                ArtworkSwipeLayers(face: coverImage(slide.outgoing, size: size), offset: offset) { position in
                    if let incoming = slide.incoming {
                        coverImage(incoming, size: size)
                            .offset(x: position - slide.direction * size)
                            .opacity(model.incomingArtworkOpacity)
                            .transition(.identity)
                    }
                }
                .transition(.opacity)
            } else {
                ArtworkSwipeLayers(face: face, offset: offset) { _ in EmptyView() }
            }
        }
        .frame(width: size, height: size)
        .clipped()
        .modifier(ArtworkSurface(expanded: true, size: size, topHeight: model.layout.topHeight))
    }

    private func cover(size: CGFloat, expanded: Bool) -> some View {
        coverImage(media.artwork, size: size)
            .modifier(ArtworkSurface(expanded: expanded, size: size, topHeight: model.layout.topHeight))
    }

    private func coverImage(_ artwork: NSImage?, size: CGFloat) -> some View {
        Group {
            if let artwork {
                Image(nsImage: artwork).resizable().scaledToFill()
                    .onAppear { ArtworkJournal.shared.mark("view_image", channel: "view") }
            } else {
                ZStack {
                    LinearGradient(colors: [.gray.opacity(0.2), .black], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: size * 0.32)).foregroundStyle(.white.opacity(0.55))
                }
                .onAppear { ArtworkJournal.shared.mark("view_default", channel: "view") }
            }
        }.frame(width: size, height: size).clipped()
    }
    private func bars(darkRim: Double) -> some View {
        SpectrumBars(spectrum: media.spectrum,
                     gradients: media.artworkColors.waveformGradients(barCount: SpectrumAnalyzer.ranges.count,
                                                                      background: PanelAppearance.compactBackground),
                     darkRim: darkRim)
    }
}

private struct ArtworkSwipeLayers<Face: View, Incoming: View>: View, Animatable {
    let face: Face
    var offset: CGFloat
    @ViewBuilder let incoming: (CGFloat) -> Incoming

    var animatableData: CGFloat {
        get { offset }
        set { offset = newValue }
    }

    var body: some View {
        ZStack {
            // Use the interpolated offset so the backing stays in place until the return actually ends.
            if offset != 0 { face.transition(.identity) }
            incoming(offset)
            face.offset(x: offset)
        }
    }
}

struct PlaybackProgressControl: View {
    @ObservedObject var progress: PlaybackProgress
    var duration: Double
    var available: Bool
    var accent: Color
    var seek: (Double) -> Void
    var showsTimes = false
    var editingChanged: (Bool) -> Void
    private var seekValue = State<Double>(initialValue: 0)
    private var scrubbing = State<Bool>(initialValue: false)

    var body: some View {
        let position = scrubbing.wrappedValue ? seekValue.wrappedValue : progress.position
        HStack(spacing: 5) {
            if showsTimes {
                timeLabel(MediaService.time(position), template: MediaService.time(duration), alignment: .leading)
            }
            Slider(value: seekValue.projectedValue, in: 0...max(1, duration), onEditingChanged: { editing in
                scrubbing.wrappedValue = editing
                editingChanged(editing)
                if !editing { seek(seekValue.wrappedValue) }
            }).tint(accent).controlSize(.mini)
                .frame(height: 22)
                .contentShape(Rectangle())
                .environment(\.appearsActive, true)
                .animation(.easeInOut(duration: 0.35), value: accent)
                .disabled(!available || duration <= 0).accessibilityLabel("播放进度")
                .accessibilityValue("\(MediaService.time(position))，剩余 \(MediaService.time(max(0, duration-position)))")
                .onAppear { seekValue.wrappedValue = progress.position }
                .onChange(of: progress.position) { _, value in
                    if !scrubbing.wrappedValue { seekValue.wrappedValue = value }
                }
            if showsTimes {
                timeLabel("−" + MediaService.time(max(0, duration - position)),
                          template: "−" + MediaService.time(duration), alignment: .trailing)
            }
        }
    }

    private func timeLabel(_ text: String, template: String, alignment: Alignment) -> some View {
        Text(template).hidden()
            .overlay(alignment: alignment) { Text(text).fixedSize() }
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.secondary)
            .fixedSize()
            .accessibilityHidden(true)
    }
}

struct SpectrumBars: View {
    @ObservedObject var spectrum: AudioSpectrum
    var gradients: [ArtworkPalette.WaveformGradient]
    var darkRim: Double
    var body: some View {
        SpectrumBarDisplay(levels: spectrum.levels, gradients: gradients, darkRim: darkRim)
            .help(spectrum.status)
    }
}

final class NookHostingView: NSHostingView<MusicView> {
    // The first click should act even while another app owns keyboard focus.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class NookPanel: NSPanel {
    // Glass effects must not re-enable a WindowServer shadow for the collapsed notch.
    override var hasShadow: Bool {
        get { false }
        set { super.hasShadow = false }
    }
    var topEdgeClick: ((NSPoint) -> Bool)?
    private var consumedTopEdgePress = false
    override func sendEvent(_ event: NSEvent) {
        // NSMenu can consume the matching mouse-up in its own tracking loop.
        if event.type == .leftMouseDown { consumedTopEdgePress = false }
        // Top-edge controls need the same window-level routing as the collapsed notch.
        if event.type == .leftMouseDown, topEdgeClick?(event.locationInWindow) == true {
            consumedTopEdgePress = true
            return
        }
        if event.type == .leftMouseUp && consumedTopEdgePress {
            consumedTopEdgePress = false
            return
        }
        super.sendEvent(event)
    }
    // Allow native active optics only while the click-opened panel is being used.
    var acceptsKeyboardFocus = false
    override var canBecomeKey: Bool { acceptsKeyboardFocus }
    override var canBecomeMain: Bool { false }
    // AppKit's default constraint moves borderless windows below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    var escape: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { escape?() }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = NookModel()
    let media = MediaService()
    let appUpdater = AppUpdater()
    let menuBarAppearance = MenuBarAppearance()
    let expandedPanel = ExpandedPanelSettings()
    let lyricsSettings = CompactLyricsSettings()
    lazy var settings = SettingsWindowController(updater: appUpdater, menuBarAppearance: menuBarAppearance,
                                                 expandedPanel: expandedPanel, lyricsSettings: lyricsSettings)
    private var appearanceSubscription: AnyCancellable?
    private var menuBarTextSubscription: AnyCancellable?
    private var panelStyleSubscription: AnyCancellable?
    private var launchedAtLogin = false
    var panel: NookPanel!
    var mouseTimer: Timer?
    var monitor: Any?
    var screenObserver: NSObjectProtocol?
    var globalClickMonitor: Any?
    private var artworkSwipe = PanelSwipe()
    private var artworkSwipeEnd: DispatchWorkItem?
    private var artworkWait: DispatchWorkItem?
    private var outgoingArtworkGeneration: UUID?
    private var artworkUpdates: AnyCancellable?
    var focusRelease: DispatchWorkItem?
    var dismissedUntilExit = false
    var presenceSubscription: AnyCancellable?
    var lyricsSubscription: AnyCancellable?
    var lyricsSettingsSubscription: AnyCancellable?
    private var lyricHintSubscription: AnyCancellable?
    private var lyricHiddenSubscription: AnyCancellable?
    var presenceGeneration = 0
    private var compactSwipe = PanelSwipe(threshold: 36, horizontalRatio: 1.3, allowsCollapse: false)
    private var compactSwipeEnd: DispatchWorkItem?
    func applicationWillFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = event?.paramDescriptor(forKeyword: keyAELaunchedAsLogInItem) != nil
            || event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        menuBarAppearance.start()
        model.usesBlackHeader = menuBarAppearance.usesBlackHeader
        appearanceSubscription = menuBarAppearance.$usesBlackHeader.removeDuplicates().sink { [weak self] black in
            withAnimation(.easeInOut(duration: 0.25)) { self?.model.usesBlackHeader = black }
        }
        menuBarTextSubscription = menuBarAppearance.$menuBarUsesLightText.removeDuplicates().sink { [weak self] light in
            self?.model.menuBarUsesLightText = light
        }
        installApplicationMenu()
        model.showSettings = { [weak self] in self?.showSettings() }
        model.checkForUpdates = { [weak self] in self?.checkForUpdates() }
        appUpdater.showSettings = { [weak self] in self?.showSettings() }
        appUpdater.start()
        panel = NookPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.isMovable = false; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true; panel.becomesKeyOnlyIfNeeded = true
        // Keep the material ready while collapsed so the first animation frame has the selected appearance.
        panel.appearance = expandedPanel.style.appearance
        panelStyleSubscription = expandedPanel.$style.removeDuplicates().sink { [weak self] style in
            guard let self else { return }
            self.panel.appearance = style.appearance
        }
        panel.title = "notchplayer · 音乐"
        panel.delegate = self
        let hostingView = NookHostingView(rootView: MusicView(model: model, media: media))
        // The panel has a fixed host frame; waveform changes must not remeasure window size constraints.
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        panel.topEdgeClick = { [weak self] point in
            guard let self, self.model.acceptsInteraction else { return false }
            let screenPoint = self.panel.convertPoint(toScreen: point)
            if self.openOutputPicker(at: screenPoint) { return true }
            guard !self.model.expanded else { return false }
            guard self.interactionRect.contains(screenPoint) else { return false }
            self.expand()
            return true
        }
        model.expansionChanged = { [weak self] in
            guard let self else { return }
            if self.model.expanded { self.resetCompactSwipe() }
            else { self.resetArtworkSwipe() }
            self.media.progress.setVisible(self.model.expanded)
            self.media.spectrum.setVisible(!self.model.expanded)
            self.panel.hasShadow = false
            self.panel.invalidateShadow()
            self.focusRelease?.cancel()
            self.focusRelease = nil
            if self.model.expanded {
                self.menuBarAppearance.refresh()
                self.panel.acceptsKeyboardFocus = true
                self.panel.makeKey()
                self.model.nativeGlassIsActive = self.panel.isKeyWindow
            } else if self.model.showsLyrics && !self.model.outputPickerPresented {
                // Give up key status before the lyric lens reappears. Let the outgoing optics
                // finish fading with the existing morph instead of refreshing them afterward.
                self.releasePanelKeyboardFocus()
            } else {
                // Retain active native optics until the closing morph has hidden the glass.
                let release = DispatchWorkItem { [weak self] in
                    guard let self, !self.model.expanded else { return }
                    self.finishPanelFocusRelease()
                }
                self.focusRelease = release
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: release)
            }
            self.updateLyricPresentation()
        }
        panel.escape = { [weak self] in self?.collapse() }
        model.requestClose = { [weak self] in self?.collapse() }
        placeWindow()
        panel.ignoresMouseEvents = true
        presenceSubscription = media.$sessionActive.removeDuplicates().sink { [weak self] in self?.setMusicPresence($0) }
        lyricsSubscription = media.lyrics.$ready.removeDuplicates().sink { [weak self] ready in
            guard let self else { return }
            self.prepareForCompactLyrics(wanted: self.model.wantsLyrics, ready: ready)
            self.model.setLyrics(wanted: self.model.wantsLyrics, ready: ready)
        }
        lyricsSettingsSubscription = lyricsSettings.$isEnabled.removeDuplicates().sink { [weak self] enabled in
            guard let self else { return }
            self.model.lyricsEnabled = enabled
            let wanted = enabled && !self.media.lyrics.hiddenForTrack
            self.prepareForCompactLyrics(wanted: wanted, ready: self.model.lyricsReady)
            self.model.setLyrics(wanted: wanted, ready: self.model.lyricsReady)
            if !enabled { self.media.lyrics.setTrackHidden(false) }
            self.updateLyricPresentation()
        }
        lyricHiddenSubscription = media.lyrics.$hiddenForTrack.removeDuplicates().sink { [weak self] hidden in
            guard let self else { return }
            let wanted = self.model.lyricsEnabled && !hidden
            self.prepareForCompactLyrics(wanted: wanted, ready: self.model.lyricsReady)
            self.model.setLyrics(wanted: wanted, ready: self.model.lyricsReady)
            self.updateLyricPresentation()
        }
        lyricHintSubscription = media.lyrics.$canHint.removeDuplicates().sink { [weak self] canHint in
            guard let self else { return }
            withAnimation(self.model.resetSpring) { self.model.lyricHintAvailable = canHint }
        }
        artworkUpdates = media.objectWillChange.sink { [weak self] in
            guard let self, self.outgoingArtworkGeneration != nil,
                  let id = self.model.artworkSlide?.id else { return }
            DispatchQueue.main.async { [weak self] in self?.handoffArtworkIfReady(id: id) }
        }
        media.start()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .keyDown]) { [weak self] event in
            guard let self, self.model.acceptsInteraction else { return event }
            if self.model.outputPickerPresented { return event }
            if event.type == .keyDown && event.keyCode == 53 && event.window === self.panel { self.collapse(); return nil }
            if event.type == .scrollWheel {
                let inPanel = event.window === self.panel && !self.model.scrubbing
                if self.model.expanded { self.handleArtworkScroll(event, inPanel: inPanel) }
                else {
                    let inside = inPanel && self.interactionRect.contains(self.panel.convertPoint(toScreen: event.locationInWindow))
                    self.handleCompactSwipe(event, startsInside: inside)
                }
                if inPanel { return nil }
            }
            return event
        }
        // The menu-bar/notch strip can route real clicks to another process.
        // Handle only our collapsed region and expanded output button; no global keyboard monitoring.
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .scrollWheel]) { [weak self] event in
            guard let self, self.model.acceptsInteraction else { return }
            let point = NSEvent.mouseLocation
            if event.type == .scrollWheel {
                if self.model.expanded { self.handleArtworkScroll(event, inPanel: false) }
                else { self.handleCompactSwipe(event, startsInside: self.interactionRect.contains(point)) }
                return
            }
            if self.openOutputPicker(at: point) { return }
            guard !self.model.expanded else { return }
            guard self.interactionRect.contains(point) else { return }
            self.expand()
        }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.placeWindow(); self?.menuBarAppearance.refresh() }
        }
        // The media stream stays connected while the window is absent.
        if !launchedAtLogin && !CommandLine.arguments.contains("--background") {
            DispatchQueue.main.async { [weak self] in self?.showSettings() }
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }
    @objc func showSettings() { collapse(); settings.show() }
    @objc func checkForUpdates() { showSettings(); appUpdater.checkForUpdates() }

    private func installApplicationMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "notchplayer")
        for (title, action, key) in [("设置…", #selector(showSettings), ","),
                                      ("检查更新…", #selector(checkForUpdates), "")] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            appMenu.addItem(item)
        }
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 notchplayer", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出 notchplayer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        menu.addItem(windowItem)
        NSApp.mainMenu = menu
        NSApp.windowsMenu = windowMenu
    }
    private func setMusicPresence(_ visible: Bool) {
        presenceGeneration += 1
        let generation = presenceGeneration
        model.acceptsInteraction = false
        panel.ignoresMouseEvents = true
        mouseTimer?.invalidate(); mouseTimer = nil
        resetArtworkSwipe()
        resetCompactSwipe()
        panel.contentView?.menu?.cancelTracking()
        model.outputPickerButton?.menu?.cancelTracking()
        if visible {
            dismissedUntilExit = true
            model.prepareForHide()
            panel.orderFrontRegardless()
            panel.displayIfNeeded()
            // Commit the hidden geometry before starting a reveal, without recreating the window.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.presenceGeneration == generation else { return }
                let animation: Animation = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    ? .easeOut(duration: 0.18) : .smooth(duration: 0.82)
                withAnimation(animation, completionCriteria: .removed) {
                    self.model.musicVisible = true
                    self.updateLyricPresentation()
                } completion: { [weak self] in
                    guard let self, self.presenceGeneration == generation else { return }
                    self.model.acceptsInteraction = true
                    let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                        MainActor.assumeIsolated { self?.trackMouse() }
                    }
                    self.mouseTimer = timer
                    RunLoop.main.add(timer, forMode: .common)
                }
            }
        } else {
            let animation: Animation = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                ? .easeOut(duration: 0.15) : .smooth(duration: 0.62)
            withAnimation(animation, completionCriteria: .removed) {
                model.prepareForHide()
                model.musicVisible = false
                updateLyricPresentation()
            } completion: { [weak self] in
                guard let self, self.presenceGeneration == generation else { return }
                self.panel.orderOut(nil)
                self.finishPanelFocusRelease()
            }
        }
    }
    func windowDidBecomeKey(_ notification: Notification) {
        if model.expanded { model.nativeGlassIsActive = true }
    }
    func windowDidResignKey(_ notification: Notification) {
        guard model.expanded, !model.outputPickerPresented else { return }
        // A different window took focus while the player was open.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { model.nativeGlassIsActive = false }
        collapse()
    }

    private func releasePanelKeyboardFocus() {
        panel.acceptsKeyboardFocus = false
        if panel.isKeyWindow { panel.resignKey() }
    }

    private func finishPanelFocusRelease() {
        focusRelease?.cancel()
        focusRelease = nil
        releasePanelKeyboardFocus()
        if model.nativeGlassIsActive { model.nativeGlassIsActive = false }
    }

    private func prepareForCompactLyrics(wanted: Bool, ready: Bool) {
        // A lyric lookup may finish while the no-lyrics close is running.
        guard !model.expanded, wanted, ready, model.layout.lyricWidth > 0,
              focusRelease != nil, !model.outputPickerPresented else { return }
        focusRelease?.cancel()
        focusRelease = nil
        releasePanelKeyboardFocus()
    }
    func placeWindow() {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let menuBarInset = screen.frame.maxY - screen.visibleFrame.maxY
        let reservedTop = screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : NSStatusBar.system.thickness
        let notchGap = screen.auxiliaryTopLeftArea.flatMap { left in
            screen.auxiliaryTopRightArea.map { $0.minX - left.maxX }
        }
        let layout = NotchLayout(reservedTop: reservedTop, menuBarInset: menuBarInset,
                                 notchGap: notchGap, screenWidth: screen.frame.width)
        if model.layout != layout { model.layout = layout }
        updateLyricPresentation()
        panel.setFrame(NotchLayout.panelFrame(on: screen.frame, layout: layout), display: true)
        // Record geometry only so the physical top-edge invariant can be checked.
        let line = "screen=\(screen.frame) visible=\(screen.visibleFrame) panel=\(panel.frame) safeTop=\(screen.safeAreaInsets.top) menuBarInset=\(menuBarInset) compactHeight=\(model.layout.topHeight)\n"
        try? line.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("nooklab-geometry.txt"), atomically: true, encoding: .utf8)
    }
    var interactionRect: NSRect {
        model.layout.interactionRect(in: panel.frame, expanded: model.expanded, hovering: model.hovering, lyrics: model.showsLyrics || model.compactLyricsTransitioning)
    }
    private func openOutputPicker(at screenPoint: NSPoint) -> Bool {
        guard model.acceptsInteraction, model.expanded, !model.outputPickerPresented,
              let button = model.outputPickerButton, button.window === panel,
              button.convert(button.bounds, to: nil).contains(panel.convertPoint(fromScreen: screenPoint)) else { return false }
        model.setOutputPickerPresented(true)
        // Leave mouse-event dispatch before entering NSMenu's tracking loop.
        DispatchQueue.main.async { [weak self, weak button] in
            guard let self, let button, self.model.expanded else {
                self?.model.setOutputPickerPresented(false)
                return
            }
            self.panel.makeKey()
            button.performClick(nil)
        }
        return true
    }
    func trackMouse() {
        guard model.acceptsInteraction, !model.outputPickerPresented else { return }
        let point = NSEvent.mouseLocation
        let inside = interactionRect.contains(point)
        // Reassigning this property also commits AppKit window tags even when the value is unchanged.
        let ignoresMouse = !inside && !model.scrubbing
        if panel.ignoresMouseEvents != ignoresMouse { panel.ignoresMouseEvents = ignoresMouse }
        if model.expandedArtworkReady { model.audioOutputStrip?.updateHover(at: point) }
        // Keep the settled hover width while the lyric wing moves.
        if !model.expanded && model.compactLyricsTransitioning { return }
        if !inside { dismissedUntilExit = false }
        // The visual wing includes the edge that AppKit leaves to the menu bar.
        let lyricSide = model.layout.compactLyricHintRect(in: panel.frame, hovering: model.compactHovering)
        model.hoverLyricSide(!model.expanded && !model.showsLyrics && !dismissedUntilExit
                            && model.lyricHintEligible && lyricSide.contains(point))
        model.hover(inside && !dismissedUntilExit)
    }
    private func handleArtworkScroll(_ event: NSEvent, inPanel: Bool) {
        guard !model.outputPickerPresented, !model.scrubbing, event.momentumPhase.isEmpty,
              !event.phase.contains(.mayBegin) else { return }
        artworkSwipeEnd?.cancel()
        let decision = artworkSwipe.scroll(phase: event.phase,
                                           delta: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY),
                                           startingIn: artworkSwipeRegion(for: event, inPanel: inPanel))
        model.artworkSwipeActive = artworkSwipe.isTrackingTarget
        if let decision {
            finishArtworkSwipe(decision)
        } else if model.canSwipeArtwork {
            model.artworkSwipeOffset = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : artworkSwipe.targetOffset
        }
        if artworkSwipe.isUnphased {
            let end = DispatchWorkItem { [weak self] in
                guard let self, self.model.expanded, self.artworkSwipe.isUnphased else { return }
                self.finishArtworkSwipe(self.artworkSwipe.finish())
            }
            artworkSwipeEnd = end
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: end)
        }
    }

    private func artworkSwipeRegion(for event: NSEvent, inPanel: Bool) -> PanelSwipe.Region {
        guard inPanel, model.canSwipeArtwork else { return .outside }
        let point = panel.convertPoint(toScreen: event.locationInWindow)
        guard interactionRect.contains(point) else { return .outside }
        let bounds = model.layout.expandedArtworkRect(
            in: panel.frame, horizontalInset: NotchCorners.expandedContentInset(topHeight: model.layout.topHeight),
            verticalInset: NotchCorners.contentInset
        )
        let cover = RoundedRectangle(cornerRadius: NotchCorners.contentRadius, style: .continuous)
        return model.expandedArtworkReady && cover.path(in: bounds).contains(point) ? .target : .panel
    }

    private func finishArtworkSwipe(_ action: PanelSwipe.Action) {
        model.artworkSwipeActive = false
        if !model.hovering { model.scheduleClose() }
        switch action {
        case .collapse: collapse()
        case .settle:
            settleArtwork()
        case .positive, .negative:
            guard model.canSwipeArtwork else { return }
            guard media.available else { settleArtwork(); return }
            artworkWait?.cancel()
            outgoingArtworkGeneration = media.artworkGeneration
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let outgoing = model.artworkSlide.map(\.outgoing) ?? media.artwork
            let slide = ArtworkSlide(outgoing: outgoing, direction: action == .positive ? 1 : -1,
                                     phase: reduceMotion ? .waiting : .nudging)
            model.incomingArtworkOpacity = 0
            model.artworkSlide = slide
            if !reduceMotion {
                withAnimation(.easeOut(duration: 0.11)) {
                    model.artworkSwipeOffset = slide.nudgeOffset
                } completion: { [weak self] in
                    self?.returnArtworkWhileWaiting(id: slide.id)
                }
            }
            let wait = DispatchWorkItem { [weak self] in
                guard let self, self.model.artworkSlide?.id == slide.id else { return }
                self.artworkWait = nil
                self.finishArtworkWait(id: slide.id)
            }
            artworkWait = wait
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.25, execute: wait)
            if action == .positive { media.previous() } else { media.next() }
        }
    }

    private func returnArtworkWhileWaiting(id: UUID) {
        guard var slide = model.artworkSlide, slide.id == id, slide.phase == .nudging else { return }
        slide.phase = .returning
        model.artworkSlide = slide
        withAnimation(.easeInOut(duration: 0.16)) {
            model.artworkSwipeOffset = 0
        } completion: { [weak self] in
            guard let self, var slide = self.model.artworkSlide,
                  slide.id == id, slide.phase == .returning else { return }
            // The cover is whole again. A later image can fade in without locking the next gesture.
            slide.phase = .waiting
            self.model.artworkSlide = slide
            self.finishArtworkWait(id: id)
        }
    }

    private func handoffArtworkIfReady(id: UUID) {
        guard let generation = outgoingArtworkGeneration, generation != media.artworkGeneration,
              let artwork = media.resolvedTrackArtwork, var slide = model.artworkSlide, slide.id == id,
              !model.artworkSwipeActive else { return }
        if slide.phase == .waiting {
            releaseArtworkSnapshot(id: id)
            return
        }
        guard slide.phase == .nudging else { return }
        outgoingArtworkGeneration = nil
        artworkWait?.cancel()
        artworkWait = nil
        slide.phase = .arriving
        slide.incoming = artwork
        model.artworkSlide = slide
        let direction = slide.direction
        DispatchQueue.main.async { [weak self] in
            guard let self, self.model.artworkSlide?.id == id else { return }
            withAnimation(.easeOut(duration: 0.24), completionCriteria: .removed) {
                self.model.artworkSwipeOffset = direction * NotchLayout.expandedArtworkSize
                self.model.incomingArtworkOpacity = 1
            } completion: { [weak self] in
                guard let self, self.model.artworkSlide?.id == id else { return }
                self.model.artworkSlide = nil
                self.model.artworkSwipeOffset = 0
                self.model.incomingArtworkOpacity = 0
            }
        }
    }

    private func finishArtworkWait(id: UUID) {
        handoffArtworkIfReady(id: id)
        if artworkWait == nil { releaseArtworkSnapshot(id: id) }
    }

    private func releaseArtworkSnapshot(id: UUID) {
        guard model.artworkSlide?.id == id, model.artworkSlide?.phase == .waiting,
              !model.artworkSwipeActive else { return }
        outgoingArtworkGeneration = nil
        artworkWait?.cancel()
        artworkWait = nil
        withAnimation(.easeInOut(duration: 0.16)) {
            model.artworkSlide = nil
        }
    }

    private func settleArtwork() {
        guard model.canSwipeArtwork else { return }
        let id = model.artworkSlide?.id
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(reduceMotion ? nil : model.resetSpring) {
            model.artworkSwipeOffset = 0
        } completion: { [weak self] in
            if let id { self?.finishArtworkWait(id: id) }
        }
    }

    private func resetArtworkSwipe() {
        artworkSwipeEnd?.cancel()
        artworkSwipeEnd = nil
        artworkWait?.cancel()
        artworkWait = nil
        artworkSwipe.reset()
        outgoingArtworkGeneration = nil
        model.artworkSwipeActive = false
        model.artworkSlide = nil
        model.artworkSwipeOffset = 0
        model.incomingArtworkOpacity = 0
    }

    private func updateLyricPresentation() {
        let compact = model.musicVisible && !model.expanded
        media.lyrics.setPresentation(width: model.lyricsEnabled ? model.layout.lyricWidth : 0,
                                     visible: compact && model.wantsLyrics, lookupVisible: compact)
    }
    private func handleCompactSwipe(_ event: NSEvent, startsInside: Bool) {
        guard model.lyricsEnabled, event.momentumPhase.isEmpty, model.layout.lyricWidth > 0,
              !event.phase.contains(.mayBegin) else { return }
        compactSwipeEnd?.cancel()
        let x = PanelSwipe.lyricDeltaX(event.scrollingDeltaX, invertedFromDevice: event.isDirectionInvertedFromDevice)
        if let action = compactSwipe.scroll(phase: event.phase, delta: CGSize(width: x, height: event.scrollingDeltaY),
                                            startingIn: startsInside ? .target : .outside) {
            finishCompactSwipe(action)
        }
        if compactSwipe.isUnphased {
            let end = DispatchWorkItem { [weak self] in
                guard let self, !self.model.expanded, self.compactSwipe.isUnphased else { return }
                self.finishCompactSwipe(self.compactSwipe.finish())
            }
            compactSwipeEnd = end
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: end)
        }
    }

    private func finishCompactSwipe(_ action: PanelSwipe.Action) {
        guard !model.expanded, model.lyricsEnabled else { return }
        switch action {
        case .positive: media.lyrics.setTrackHidden(false)
        case .negative: media.lyrics.setTrackHidden(true)
        case .collapse, .settle: break
        }
    }

    private func resetCompactSwipe() {
        compactSwipeEnd?.cancel()
        compactSwipeEnd = nil
        compactSwipe.reset()
    }

    @objc func expand() { dismissedUntilExit = false; model.open() }
    @objc func collapse() { dismissedUntilExit = true; model.hover(false); model.close(force: true); panel.invalidateShadow() }
    @objc func togglePin() { model.pinned.toggle(); if model.pinned { model.open() } else { model.scheduleClose() } }
    @objc func reconnect() { media.reconnect() }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) {
        appearanceSubscription?.cancel()
        menuBarTextSubscription?.cancel()
        panelStyleSubscription?.cancel()
        menuBarAppearance.stop()
        presenceSubscription?.cancel()
        lyricsSubscription?.cancel()
        lyricsSettingsSubscription?.cancel()
        artworkUpdates?.cancel()
        resetArtworkSwipe()
        resetCompactSwipe()
        lyricHintSubscription?.cancel()
        media.stop(); mouseTimer?.invalidate(); focusRelease?.cancel()
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }
}

@main enum NotchPlayer {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
