import AppKit

struct PanelSwipe {
    enum Region { case outside, panel, target }
    enum Action: Equatable { case settle, positive, negative, collapse }
    private enum Input { case phased, unphased }

    let threshold: CGFloat
    let horizontalRatio: CGFloat
    let allowsCollapse: Bool
    private var input: Input?
    private var region: Region = .outside
    private var x: CGFloat = 0
    private var y: CGFloat = 0
    var isUnphased: Bool { input == .unphased }
    var isTrackingTarget: Bool { input != nil && region == .target }

    init(threshold: CGFloat = 45, horizontalRatio: CGFloat = 1, allowsCollapse: Bool = true) {
        self.threshold = threshold
        self.horizontalRatio = horizontalRatio
        self.allowsCollapse = allowsCollapse
    }

    var targetOffset: CGFloat {
        guard isTrackingTarget, abs(x) > abs(y) else { return 0 }
        return max(-30, min(30, x * 0.52))
    }

    static func lyricDeltaX(_ delta: CGFloat, invertedFromDevice: Bool) -> CGFloat {
        // Match the physical finger direction with either macOS scroll preference.
        invertedFromDevice ? delta : -delta
    }

    mutating func scroll(phase: NSEvent.Phase, delta: CGSize, startingIn start: @autoclosure () -> Region) -> Action? {
        if phase.contains(.cancelled) { return finish(commit: false) }
        if phase.contains(.began) {
            reset()
            input = .phased
            region = start()
        } else if phase.isEmpty {
            if input == nil {
                input = .unphased
                region = start()
            }
            guard isUnphased else { return nil }
        } else {
            guard input == .phased, phase.contains(.changed) || phase.contains(.ended) else { return nil }
        }
        x += delta.width
        y += delta.height
        return phase.contains(.ended) ? finish() : nil
    }

    mutating func finish(commit: Bool = true) -> Action {
        defer { reset() }
        guard commit, region != .outside else { return .settle }
        if abs(x) > abs(y) * horizontalRatio, abs(x) > threshold {
            guard region == .target else { return .settle }
            return x > 0 ? .positive : .negative
        }
        return allowsCollapse && y > 24 ? .collapse : .settle
    }

    mutating func reset() {
        input = nil
        region = .outside
        x = 0
        y = 0
    }
}

struct ArtworkSlide {
    enum Phase { case nudging, returning, waiting, arriving }
    static let nudgeDistance: CGFloat = 48
    let id = UUID()
    let outgoing: NSImage?
    let direction: CGFloat
    var phase: Phase = .nudging
    var incoming: NSImage?
    var nudgeOffset: CGFloat { direction * Self.nudgeDistance }
}
