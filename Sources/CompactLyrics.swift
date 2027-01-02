import AppKit
import Combine
import SwiftUI

struct LyricCue: Equatable {
    struct Word: Equatable {
        let text: String
        let time: TimeInterval
    }

    let time: TimeInterval
    let text: String
    let words: [Word]
    let end: TimeInterval?

    init(time: TimeInterval, text: String, words: [Word] = [], end: TimeInterval? = nil) {
        self.time = time
        self.text = text
        self.words = words
        self.end = end
    }

    static func validatedTimeline(_ cues: [LyricCue], duration: TimeInterval, minimumLines: Int = 1) -> [LyricCue] {
        guard zip(cues, cues.dropFirst()).allSatisfy({ $0.time < $1.time }) else { return [] }
        let playable = duration > 0 ? cues.prefix { $0.time <= duration + 2 } : cues[...]
        let required = playable.count == cues.count ? minimumLines : max(minimumLines, 2)
        guard playable.lazy.filter({ !$0.text.isEmpty }).prefix(required).count == required else { return [] }
        // Some LRC catalogs put unsynced credits at 99:00.xxx. A single isolated
        // timestamp far beyond the recording can also be discarded; a real overrun cannot.
        let overflow = cues.dropFirst(playable.count).filter { !(5940..<5941).contains($0.time) }
        guard overflow.isEmpty ||
            (overflow.count == 1 && overflow[0].time - duration >= max(60, duration * 0.25)) else { return [] }
        return Array(playable)
    }

    private static let stamp = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#)
    private static let offset = try! NSRegularExpression(pattern: #"(?im)^\s*\[offset:\s*([+-]?\d+)\s*\]"#)

    static func parse(_ lrc: String) -> [LyricCue] {
        let source = lrc as NSString
        let match = offset.firstMatch(in: lrc, range: NSRange(location: 0, length: source.length))
        let adjustment = match.flatMap { Double(source.substring(with: $0.range(at: 1))) } ?? 0
        var cues: [TimeInterval: String] = [:]
        for line in lrc.components(separatedBy: .newlines) {
            let text = line as NSString
            let range = NSRange(location: 0, length: text.length)
            let timings = stamp.matches(in: line, range: range)
            var previousEnd = 0
            for timing in timings {
                let gap = NSRange(location: previousEnd, length: timing.range.location - previousEnd)
                guard text.substring(with: gap).trimmingCharacters(in: .whitespaces).isEmpty else { break }
                previousEnd = NSMaxRange(timing.range)
            }
            guard previousEnd > 0 else { continue }
            let lyric = text.substring(from: previousEnd).trimmingCharacters(in: .whitespaces)
            for timing in timings where NSMaxRange(timing.range) <= previousEnd {
                let minutes = Double(text.substring(with: timing.range(at: 1))) ?? 0
                let seconds = Double(text.substring(with: timing.range(at: 2))) ?? 0
                let fractionRange = timing.range(at: 3)
                let fraction = fractionRange.location == NSNotFound ? 0 : Double("0." + text.substring(with: fractionRange)) ?? 0
                cues[max(0, minutes * 60 + seconds + fraction + adjustment / 1000)] = lyric
            }
        }
        let result = cues.keys.sorted().map { LyricCue(time: $0, text: cues[$0]!) }
        return result.lazy.filter { !$0.text.isEmpty }.prefix(2).count == 2 ? result : []
    }
}

struct LyricPhrase: Equatable {
    let text: String

    static let font = NSFont.menuBarFont(ofSize: 0)
    static let empty = Self(text: "")

    static func layout(_ text: String, width: CGFloat) -> [Self] {
        guard !text.isEmpty else { return [.empty] }
        if text.range(of: #"(?=\p{L})[^\p{Latin}]"#, options: .regularExpression) == nil {
            return latinPhrases(text, width: width)
        }
        return characterPhrases(text, width: width).map { Self(text: $0) }
    }

    private static func fits(_ text: String, width: CGFloat) -> Bool {
        (text as NSString).size(withAttributes: [.font: font]).width <= width - 1
    }

    private static func latinPhrases(_ text: String, width: CGFloat) -> [Self] {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [.empty] }
        return wordGroups(words, width: width).map { Self(text: $0) }
    }

    private static func wordGroups(_ words: [Substring], width: CGFloat) -> [String] {
        var groups: [[Substring]] = []
        var phrase: [Substring] = []
        for word in words {
            let next = phrase + [word]
            if !phrase.isEmpty && !fits(next.joined(separator: " "), width: width) {
                groups.append(phrase)
                phrase = [word]
            } else {
                phrase = next
            }
        }
        groups.append(phrase)

        // Give a short final fragment more context when both phrases still fit.
        if groups.count > 1 {
            let previous = groups.count - 2
            let last = groups.count - 1
            while groups[last].count < 3, groups[previous].count > groups[last].count + 1,
                  let word = groups[previous].last,
                  fits(([word] + groups[last]).joined(separator: " "), width: width) {
                groups[previous].removeLast()
                groups[last].insert(word, at: 0)
            }
        }
        return groups.map { $0.joined(separator: " ") }
    }

    private static func characterPhrases(_ text: String, width: CGFloat) -> [String] {
        var remaining = text
        var parts: [String] = []
        while !remaining.isEmpty && !fits(remaining, width: width) {
            var limit = remaining.startIndex
            var boundary: String.Index?
            for position in remaining.indices {
                let end = remaining.index(after: position)
                guard fits(String(remaining[..<end]), width: width) else { break }
                limit = end
                let character = remaining[position]
                if character.isWhitespace || "，。；、！？,.!?;—".contains(character) { boundary = end }
            }
            guard limit > remaining.startIndex else { break }
            let preferred = boundary.flatMap {
                remaining.distance(from: remaining.startIndex, to: $0) * 2
                    >= remaining.distance(from: remaining.startIndex, to: limit) ? $0 : nil
            }
            let split = preferred ?? limit
            parts.append(String(remaining[..<split]).trimmingCharacters(in: .whitespaces))
            remaining = String(remaining[split...]).trimmingCharacters(in: .whitespaces)
        }
        parts.append(remaining)
        return parts
    }
}

final class CompactLyricsSettings: ObservableObject {
    private static let key = "ShowsCompactLyrics"

    @Published var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Self.key) }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.object(forKey: Self.key) as? Bool ?? true
    }
}

final class CompactLyrics: ObservableObject {
    @Published private(set) var ready = false
    @Published private(set) var canHint = false
    @Published private(set) var hiddenForTrack = false
    @Published private(set) var line = LyricPhrase.empty

    private struct TimedPhrase {
        let time: TimeInterval
        let phrase: LyricPhrase
    }

    private final class DirectRequest: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    private static let defaultNetwork: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration, delegate: DirectRequest(), delegateQueue: nil)
    }()

    private enum Track: Equatable {
        case netEase(ArtworkState.AlbumTrack)
        case catalog(CatalogLyrics)

        var cacheKey: CacheKey? {
            switch self {
            case .netEase(let track):
                return track.track.providerTrackID.map(CacheKey.netEase)
                    ?? CatalogLyrics(nativeNetEase: track).map(CacheKey.netEaseSearch)
            case .catalog(let track): return .catalog(track)
            }
        }
    }

    private enum CacheKey: Hashable {
        case netEase(String)
        case netEaseSearch(CatalogLyrics)
        case catalog(CatalogLyrics)
    }

    private let progress: PlaybackProgress
    private let requestData: (URLRequest) async throws -> (Data, URLResponse)
    private let resolveNativeID: @Sendable (ArtworkState.AlbumTrack) -> String?
    private let readPlaybackCache: @Sendable (NetEasePlaybackCache.Playback) -> NetEasePlaybackCache.Snapshot?
    private let now: () -> Date
    private let health: LyricHealthMonitor
    private var track: Track?
    private var presentationTrack: ArtworkState.AlbumTrack?
    private var catalogIdentity: ArtworkState.Track?
    private var lastAvailability: (track: Track, hasLyrics: Bool)?
    private var nextLookup = Date.distantPast
    private struct NativeConflictRetry {
        let ordinaryCheckAt: Date
        let expires: Date
        var checkedWhilePlaying = false
        var sawPause = false
        var checkedAfterResume = false
    }
    private var nativeConflictRetry: NativeConflictRetry?
    private struct NativeLookupFailure {
        var id: String?
        let canWake: Bool
        let durationMismatch: Bool
        var timedOut = false
        var exhaustedByTimeout = false
    }
    private var nativeFailure: NativeLookupFailure?
    private var usedNativeFailureWake = false
    private var usedNativeTimeoutRecovery = false
    private var nativeRetryTimer: Timer?
    private var netEasePlayback: NetEasePlaybackCache.Playback?
    private var netEasePausedMicros: Double?
    private var playbackCacheEpoch: UInt64 = 0
    private var playbackCacheEvidence: (revision: UUID, playback: NetEasePlaybackCache.Playback,
                                        candidates: Set<Int>, sample: NetEasePlaybackCache.Snapshot)?
    private var catalogPausedUntil: [CatalogProvider: Date] = [:]
    private var appleCatalogPausedUntil = Date.distantPast
    private var width: CGFloat = 0
    private var visible = false
    private var lookupVisible = false
    private var request: Task<Void, Never>? {
        didSet {
            lookupStartedAt = request == nil ? nil : now()
            if request == nil { healthRetry = false }
        }
    }
    private var lookupStartedAt: Date?
    private var lookupRevision = UUID()
    private var healthTrack = UUID()
    private var cueOwner: UUID?
    private var lineOwner: UUID?
    private var healthTimeline: (revision: UUID, source: [LyricCue], phrases: [TimedPhrase])?
    private var filteredMiss = false
    private var knownUntimedMiss = false
    private var healthProvider: LyricHealthMonitor.Provider?
    private var healthStage: LyricHealthMonitor.Stage?
    private var supportedHealthInput = false
    private var healthTimer: Timer?
    private var healthWake: Date?
    private var healthRetry = false
    private var checkingHealth = false
    private var timer: Timer?
    private struct CachedLookup {
        let cues: [LyricCue]
        let expires: Date
        let filtered: Bool
        let knownUntimed: Bool
        let nativeIDConflict: Bool
        let nativeCandidates: [Int]
    }

    private var cache: [CacheKey: CachedLookup] = [:]
    private var cues: [TimedPhrase] = []

    convenience init(progress: PlaybackProgress, network: URLSession? = nil, now: @escaping () -> Date = Date.init,
                     health: LyricHealthMonitor? = LyricHealthMonitor.preview()) {
        let session = network ?? Self.defaultNetwork
        self.init(progress: progress, now: now, health: health, requestData: { try await session.data(for: $0) })
    }

    init(progress: PlaybackProgress, now: @escaping () -> Date = Date.init, health: LyricHealthMonitor? = nil,
         resolveNativeID: @escaping @Sendable (ArtworkState.AlbumTrack) -> String? = {
             HighResolutionArtwork.netEaseTrackID(track: $0.track, duration: $0.duration)
         },
         readPlaybackCache: @escaping @Sendable (NetEasePlaybackCache.Playback) -> NetEasePlaybackCache.Snapshot? = {
             NetEasePlaybackCache.snapshot(playback: $0)
         },
         requestData: @escaping (URLRequest) async throws -> (Data, URLResponse)) {
        self.progress = progress
        self.requestData = requestData
        self.resolveNativeID = resolveNativeID
        self.readPlaybackCache = readPlaybackCache
        self.now = now
        self.health = health ?? LyricHealthMonitor()
    }

    deinit {
        timer?.invalidate()
        nativeRetryTimer?.invalidate()
        healthTimer?.invalidate()
        request?.cancel()
    }

    func setTrackHidden(_ hidden: Bool) {
        guard hiddenForTrack != hidden else { return }
        hiddenForTrack = hidden
        if !hidden, case .netEase = track, visible, lookupVisible, cues.isEmpty {
            retryNativeIDForConflict(allowOrdinaryCheck: true)
            load()
        }
        scheduleNativeRetry()
        checkHealth()
    }

    private func samePresentationTrack(_ previous: ArtworkState.AlbumTrack, _ next: ArtworkState.AlbumTrack) -> Bool {
        let a = previous.track, b = next.track
        func compatible(_ x: String, _ y: String) -> Bool { x.isEmpty || y.isEmpty || x == y }
        guard a.source == b.source, a.title == b.title, compatible(a.album, b.album),
              previous.duration <= 0 || next.duration <= 0 || abs(previous.duration - next.duration) <= 2
                || (a.source == ArtworkState.Track.netEaseSource && a == b) else { return false }
        if let first = a.providerTrackID, let second = b.providerTrackID, first != second { return false }
        if compatible(a.artist, b.artist) { return true }
        // NetEase alternates between the lead artist and the complete credit list.
        return a.source == ArtworkState.Track.netEaseSource &&
            (a.artist.hasPrefix(b.artist + "/") || b.artist.hasPrefix(a.artist + "/"))
    }

    func setPresentation(width: CGFloat, visible: Bool, lookupVisible: Bool? = nil) {
        defer { scheduleNativeRetry(); checkHealth() }
        let lookupVisible = lookupVisible ?? visible
        let resized = self.width != width
        let returnedToLyrics = width > 0 && visible && lookupVisible
            && (self.width == 0 || !self.visible || !self.lookupVisible)
        self.width = width
        self.visible = visible
        self.lookupVisible = lookupVisible
        if width == 0 {
            request?.cancel()
            request = nil
            switch track {
            case .netEase: break
            default: nextLookup = .distantPast
            }
            setCues([])
        } else {
            if returnedToLyrics && cues.isEmpty { retryNativeIDForConflict(allowOrdinaryCheck: true) }
            if resized { load() }
            else {
                refresh()
                if lookupVisible && cues.isEmpty { load() }
            }
        }
    }

    func update(track: ArtworkState.Track?, duration: Double = 0, metadata: [String: Any] = [:]) {
        defer { scheduleNativeRetry(); checkHealth() }
        var resetHidden = false
        if let track {
            let next = ArtworkState.AlbumTrack(track: track, duration: duration)
            if let previous = presentationTrack {
                resetHidden = !samePresentationTrack(previous, next)
            } else {
                healthTrack = UUID()
            }
            presentationTrack = next
        } else if metadata.isEmpty {
            presentationTrack = nil
            resetHidden = true
        }
        let candidate: Track? = track.flatMap {
            if $0.source == ArtworkState.Track.netEaseSource {
                return .netEase(ArtworkState.AlbumTrack(track: $0, duration: duration))
            }
            let knownAppleID: Int64?
            if case .catalog(let previous) = self.track, catalogIdentity == $0 {
                knownAppleID = previous.appleCatalogID
            } else {
                knownAppleID = nil
            }
            if let song = CatalogLyrics(track: $0, duration: duration, metadata: metadata, knownAppleCatalogID: knownAppleID) {
                return .catalog(song)
            }
            // Preserve the last validated lookup only when playback still identifies the same song.
            if case .catalog(let previous) = self.track, catalogIdentity == $0,
               (duration == 0 || abs(duration - previous.duration) <= 2),
               CatalogLyrics.canContinue(track: $0, metadata: metadata) {
                return self.track
            }
            return nil
        }
        if case .catalog = candidate { catalogIdentity = track }
        else { catalogIdentity = nil }
        let observedPlayback: NetEasePlaybackCache.Playback?
        let elapsedMicros = (metadata["elapsedTimeMicros"] as? NSNumber)?.doubleValue
        if case .netEase = candidate, metadata["title"] as? String == track?.title {
            observedPlayback = NetEasePlaybackCache.Playback(metadata: metadata, now: now())
        } else {
            observedPlayback = nil
        }
        let restartedPlayback: Bool
        if let previous = netEasePlayback, let observedPlayback {
            // The client can rotate the item identifier when resuming. A matching
            // nonzero pause position still belongs to the same recording.
            let resumed = netEasePausedMicros.map { paused in
                paused >= 250_000 && elapsedMicros.map { abs($0 - paused) <= 150_000 } == true
            } ?? false
            restartedPlayback = previous.pid != observedPlayback.pid || (previous.item != observedPlayback.item
                && observedPlayback.startedAt.timeIntervalSince(previous.startedAt) > 2 && !resumed)
            if resumed && !restartedPlayback { netEasePlayback?.item = observedPlayback.item }
        } else {
            restartedPlayback = false
        }
        if candidate == self.track, case .netEase = candidate, metadata["playing"] as? Bool == false {
            if let elapsedMicros, elapsedMicros.isFinite { netEasePausedMicros = elapsedMicros }
        } else if candidate != self.track || metadata["playing"] as? Bool == true {
            netEasePausedMicros = nil
        }
        if resetHidden { healthTrack = UUID() }
        if self.track != candidate || restartedPlayback {
            let correctingNativeDuration: Bool
            if case .netEase(let previous) = self.track, case .netEase(let next) = candidate {
                let sameProviderID = previous.track.providerTrackID.map { $0 == next.track.providerTrackID } ?? false
                correctingNativeDuration = !restartedPlayback && (previous.track == next.track || sameProviderID)
                    && previous.duration != next.duration
            } else { correctingNativeDuration = false }
            if !correctingNativeDuration || observedPlayback != nil { netEasePlayback = observedPlayback }
            self.track = candidate
            lookupRevision = UUID()
            playbackCacheEvidence = nil
            healthTimeline = nil
            filteredMiss = false
            knownUntimedMiss = false
            nativeConflictRetry = nil
            if correctingNativeDuration {
                // Only the provider can carry its stable ID across a duration correction.
                // Recheck local matches against the new duration after any real cooldown.
                nativeFailure?.id = nil
            } else {
                nativeFailure = nil
                usedNativeFailureWake = false
                usedNativeTimeoutRecovery = false
            }
            healthProvider = nil
            healthStage = nil
            updateHint()
            request?.cancel()
            request = nil
            if nativeFailure == nil || nativeFailure?.durationMismatch == true { nextLookup = .distantPast }
            if line != .empty { line = .empty }
            lineOwner = nil
            setCues([])
        } else {
            if netEasePlayback == nil { netEasePlayback = observedPlayback }
            refresh()
        }
        supportedHealthInput = candidate != nil
            || (track.map { CatalogLyrics.supports(track: $0, metadata: metadata) } ?? false)
        if supportedHealthInput && candidate == nil { healthStage = .incompleteMetadata }
        if resetHidden { setTrackHidden(false) }
        if cues.isEmpty {
            retryNativeIDForConflict(allowOrdinaryCheck: metadata["title"] as? String == track?.title)
            load()
        }
    }

    private func updateHint() {
        let available = track.map { candidate in
            if let lastAvailability, lastAvailability.track == candidate { return lastAvailability.hasLyrics }
            if let key = candidate.cacheKey, let saved = cachedLookup(for: key) { return !saved.cues.isEmpty }
            return true
        } ?? false
        if canHint != available { canHint = available }
    }

    private func retryNativeIDForConflict(allowOrdinaryCheck: Bool) {
        guard case .netEase = track, var retry = nativeConflictRetry, now() < retry.expires else { return }
        guard progress.isAdvancing else {
            retry.sawPause = true
            nativeConflictRetry = retry
            return
        }
        guard request == nil, nativeFailure == nil, nativeRetryEligible,
              now() >= (catalogPausedUntil[.netEase] ?? .distantPast) else { return }

        if retry.sawPause && !retry.checkedAfterResume {
            retry.checkedAfterResume = true
            if allowOrdinaryCheck && now() >= retry.ordinaryCheckAt { retry.checkedWhilePlaying = true }
        } else if allowOrdinaryCheck, !retry.checkedWhilePlaying, now() >= retry.ordinaryCheckAt {
            retry.checkedWhilePlaying = true
        } else {
            return
        }
        // Ordinary media frames get one local check. Keep the other for resuming
        // playback, when the client may finally have written the recording ID.
        nativeConflictRetry = retry
        load(onlyVerifiedNativeID: true)
    }

    private var nativeRetryEligible: Bool {
        width > 0 && visible && lookupVisible && !hiddenForTrack && cues.isEmpty && progress.isAdvancing
            && (progress.duration == 0 || progress.position(at: now()) < progress.duration)
    }

    private var requiresNativeTimeoutRecovery: Bool {
        nativeFailure?.exhaustedByTimeout == true && nativeConflictRetry == nil && !filteredMiss
    }

    private func scheduleNativeRetry() {
        nativeRetryTimer?.invalidate()
        nativeRetryTimer = nil
        guard case .netEase = track, nativeRetryEligible else {
            playbackCacheEvidence = nil
            playbackCacheEpoch &+= 1
            return
        }
        guard request == nil else { return }
        let blockedUntil = catalogPausedUntil[.netEase] ?? .distantPast
        let fireAt: Date
        if let failure = nativeFailure {
            guard failure.canWake && !usedNativeFailureWake else { return }
            fireAt = max(nextLookup, blockedUntil)
        } else if let conflict = nativeConflictRetry, !conflict.checkedWhilePlaying {
            fireAt = max(conflict.ordinaryCheckAt.addingTimeInterval(2), blockedUntil)
            guard max(now(), fireAt) < conflict.expires else { return }
        } else { return }

        let revision = lookupRevision
        let timer = Timer(fire: max(fireAt, now()), interval: 0, repeats: false) { [weak self] _ in
            guard let self, self.lookupRevision == revision else { return }
            self.nativeRetryTimer = nil
            guard self.nativeRetryEligible, self.request == nil else { return }
            if self.nativeFailure != nil {
                self.load()
            } else {
                self.retryNativeIDForConflict(allowOrdinaryCheck: true)
            }
            self.scheduleNativeRetry()
        }
        nativeRetryTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func load(widenNetEaseSearch: Bool = false, onlyVerifiedNativeID: Bool = false,
                      recoveringNativeTimeout: Bool = false) {
        guard width > 0, let track else { setCues([]); return }
        guard request == nil, onlyVerifiedNativeID || now() >= nextLookup else { return }
        if let retry = nativeConflictRetry, !onlyVerifiedNativeID, nativeFailure == nil {
            // Keep the original cache lifetime across panel visibility changes.
            guard now() >= retry.expires else { return }
            nativeConflictRetry = nil
        }
        let revision = lookupRevision
        if case .catalog(let song) = track {
            guard lookupVisible else { return }
            let key = CacheKey.catalog(song)
            if let entry = cachedLookup(for: key) {
                applyLookup(entry)
                return
            }
            request = Task { @MainActor [weak self] in
                await self?.loadCatalog(song, track: track, key: key, revision: revision, widenNetEaseSearch: widenNetEaseSearch)
            }
            return
        }
        guard case .netEase(let song) = track else { return }
        // After the ordinary retry also times out, let the existing health budget
        // arbitrate every trigger, including incoming media and presentation events.
        if requiresNativeTimeoutRecovery && !recoveringNativeTimeout { return }
        if nativeFailure != nil && (!lookupVisible || hiddenForTrack) { return }
        if let until = catalogPausedUntil[.netEase], now() < until {
            nextLookup = max(nextLookup, until)
            healthProvider = .netEase
            healthStage = .rateLimited
            return
        }
        let retryID = nativeFailure?.id
        request = Task { @MainActor [weak self, resolveNativeID] in
            let id: String?
            if let retryID { id = retryID }
            else { id = await Task.detached(priority: .utility) { resolveNativeID(song) }.value }
            guard !Task.isCancelled, let self, self.track == track, self.lookupRevision == revision else { return }
            defer { self.scheduleNativeRetry() }
            let evidence = LookupEvidence(widenNetEaseSearch: widenNetEaseSearch)
            if onlyVerifiedNativeID && (!self.visible || !self.lookupVisible || self.hiddenForTrack || !self.progress.isAdvancing) {
                self.request = nil
                return
            }
            var key: CacheKey
            if let id, id != "0", !id.isEmpty, id.utf8.count <= 20,
               id.utf8.allSatisfy({ (48...57).contains($0) }) {
                key = .netEase(id)
            } else if !self.lookupVisible || self.hiddenForTrack {
                self.request = nil
                return
            } else if let search = CatalogLyrics(nativeNetEase: song) {
                key = .netEaseSearch(search)
                if let candidates = self.cachedLookup(for: key)?.nativeCandidates, !candidates.isEmpty {
                    let verified = await self.playbackCacheID(candidates, revision: revision, waitForReader: !onlyVerifiedNativeID)
                    guard !Task.isCancelled, self.lookupRevision == revision else { return }
                    if let verified { key = .netEase(String(verified)) }
                }
                if onlyVerifiedNativeID, case .netEaseSearch = key {
                    // Neither local source identified the recording. Keep the catalog conflict.
                    self.request = nil
                    return
                }
            } else if onlyVerifiedNativeID {
                self.request = nil
                return
            } else {
                self.healthProvider = .netEase
                self.healthStage = .missingNativeID
                self.finishLookup(nil, key: nil)
                return
            }
            if let entry = self.cachedLookup(for: key) {
                self.request = nil
                self.applyLookup(entry)
                return
            }
            let usesNativeWake = self.nativeFailure != nil && !self.usedNativeFailureWake
            if recoveringNativeTimeout {
                guard self.nativeRetryEligible, !self.usedNativeTimeoutRecovery else { self.request = nil; return }
                self.usedNativeTimeoutRecovery = true
            }
            if self.nativeFailure != nil {
                guard self.lookupVisible, !self.hiddenForTrack else { self.request = nil; return }
                // Media, presentation and the one-shot wake share the same due retry.
                self.usedNativeFailureWake = true
            }
            let response: CatalogResult<[LyricCue]>
            switch key {
            case .netEase(let id):
                response = await self.fetchNetEaseID(id, duration: song.duration, evidence: evidence, native: true)
            case .netEaseSearch(let search):
                response = await self.fetchNetEaseCatalog(search, evidence: evidence, nativeRevision: revision)
            case .catalog:
                preconditionFailure("A native lookup cannot use the cross-provider cache")
            }
            guard !Task.isCancelled, self.track == track, self.lookupRevision == revision else { return }
            if case .deferred = response {
                self.request = nil
                if self.lookupVisible && !self.hiddenForTrack { self.load() }
                return
            }
            self.healthProvider = .netEase
            self.healthStage = response.failureStage
            if let verified = evidence.playbackID { key = .netEase(String(verified)) }
            if case .found(let cues) = response {
                // A file-backed result belongs to the confirmed ID. Another playback with
                // identical metadata must independently identify its recording.
                self.finishLookup(cues, key: key, filtered: evidence.suspiciousMiss || evidence.nativeIDConflict,
                                  knownUntimed: evidence.explicitlyUntimed && !evidence.nativeIDConflict,
                                  nativeIDConflict: evidence.nativeIDConflict,
                                  nativeCandidates: evidence.nativeIDConflict ? evidence.nativeCandidates : [])
            } else {
                let id: String?
                if case .netEase(let verified) = key { id = verified } else { id = nil }
                self.request = nil
                self.nextLookup = self.now().addingTimeInterval(10)
                switch response {
                case .paused(let end):
                    self.catalogPausedUntil[.netEase] = end
                    self.nextLookup = max(self.nextLookup, end)
                    self.nativeFailure = NativeLookupFailure(id: id, canWake: true, durationMismatch: false)
                case .timedOut:
                    let exhausted = self.nativeFailure?.timedOut == true
                        && (usesNativeWake || self.nativeFailure?.exhaustedByTimeout == true)
                    self.nativeFailure = NativeLookupFailure(id: id, canWake: true, durationMismatch: false,
                                                              timedOut: true, exhaustedByTimeout: exhausted)
                case .temporaryFailure, .invalidResponse:
                    self.nativeFailure = NativeLookupFailure(id: id, canWake: true, durationMismatch: false)
                case .durationMismatch:
                    self.nativeFailure = NativeLookupFailure(id: id, canWake: true, durationMismatch: true)
                default:
                    self.nativeFailure = NativeLookupFailure(id: id, canWake: false, durationMismatch: false)
                }
                self.checkHealth()
            }
        }
    }

    private func finishLookup(_ result: [LyricCue]?, key: CacheKey?, filtered: Bool = false,
                              knownUntimed: Bool = false, nativeIDConflict: Bool = false, nativeCandidates: [Int] = []) {
        request = nil
        guard let result, let key else {
            // Retry on a subsequent media update, without running another poller.
            nextLookup = now().addingTimeInterval(10)
            checkHealth()
            return
        }
        publishLookup(result, key: key, filtered: filtered, knownUntimed: knownUntimed,
                      nativeIDConflict: nativeIDConflict, nativeCandidates: nativeCandidates)
    }

    private func cachedLookup(for key: CacheKey) -> CachedLookup? {
        guard let entry = cache[key], entry.expires > now() else { return nil }
        return entry
    }

    private func publishLookup(_ result: [LyricCue], key: CacheKey, filtered: Bool = false,
                               knownUntimed: Bool = false, nativeIDConflict: Bool = false, nativeCandidates: [Int] = []) {
        if cache[key] == nil && cache.count >= 24 { cache.removeAll(keepingCapacity: true) }
        // A provider can add timed lyrics later. Age misses out on subsequent playback events.
        let expires = result.isEmpty ? now().addingTimeInterval(600) : .distantFuture
        let entry = CachedLookup(cues: result, expires: expires, filtered: filtered, knownUntimed: knownUntimed,
                                 nativeIDConflict: nativeIDConflict, nativeCandidates: nativeCandidates)
        cache[key] = entry
        applyLookup(entry)
    }

    private func applyLookup(_ entry: CachedLookup) {
        nativeFailure = nil
        if entry.nativeIDConflict {
            if nativeConflictRetry == nil {
                nativeConflictRetry = NativeConflictRetry(ordinaryCheckAt: now().addingTimeInterval(3), expires: entry.expires)
            }
        } else {
            nativeConflictRetry = nil
        }
        let empty = entry.cues.isEmpty
        filteredMiss = empty && entry.filtered
        knownUntimedMiss = empty && entry.knownUntimed
        healthStage = empty ? (entry.knownUntimed ? .noTimedLyrics : entry.filtered ? .rejectedCandidate : .noCandidate) : nil
        if let track { lastAvailability = (track, !empty) }
        updateHint()
        nextLookup = empty ? entry.expires : .distantPast
        let phrases = width > 0 ? split(entry.cues) : []
        if !phrases.isEmpty {
            healthTimeline = (lookupRevision, entry.cues, phrases)
        }
        setCues(phrases)
    }

    private enum CatalogProvider: CaseIterable, Hashable { case lrclib, netEase }

    private enum CatalogResult<Value> {
        case found(Value)
        case timedOut
        case temporaryFailure
        case paused(until: Date)
        case invalidResponse
        case durationMismatch
        case deferred
        case unavailable

        func recoveryDate(at now: Date) -> Date? {
            switch self {
            case .timedOut, .temporaryFailure: return now.addingTimeInterval(2)
            case .paused(let date): return max(date, now.addingTimeInterval(1))
            default: return nil
            }
        }

        var incompleteSearch: CatalogResult<[LyricCue]>? {
            switch self {
            case .timedOut: return .timedOut
            case .temporaryFailure: return .temporaryFailure
            case .invalidResponse: return .invalidResponse
            case .durationMismatch: return .durationMismatch
            default: return nil
            }
        }

        var failureStage: LyricHealthMonitor.Stage? {
            switch self {
            case .timedOut: return .timeout
            case .temporaryFailure: return .temporarilyUnavailable
            case .paused: return .rateLimited
            case .invalidResponse, .durationMismatch: return .invalidResponse
            case .unavailable: return .unavailable
            case .found, .deferred: return nil
            }
        }

        func decode<Decoded>(_ transform: (Value) -> Decoded?) -> CatalogResult<Decoded> {
            switch self {
            case .found(let value): return transform(value).map(CatalogResult<Decoded>.found) ?? .invalidResponse
            case .timedOut: return .timedOut
            case .temporaryFailure: return .temporaryFailure
            case .paused(let date): return .paused(until: date)
            case .invalidResponse: return .invalidResponse
            case .durationMismatch: return .durationMismatch
            case .deferred: return .deferred
            case .unavailable: return .unavailable
            }
        }
    }

    private struct CatalogSearch {
        var misses = Set<CatalogProvider>()
        var retries: [CatalogProvider: Date] = [:]
        var lines: [LyricCue]?
    }

    // Request-local only. Provider evidence never stores catalog identifiers or text.
    private final class LookupEvidence {
        var filteredProvider: LyricHealthMonitor.Provider?
        var explicitlyUntimed = false
        var nativeIDConflict = false
        var nativeCandidates: [Int] = []
        var playbackID: Int?
        let widenNetEaseSearch: Bool
        var suspiciousMiss: Bool { filteredProvider != nil && !explicitlyUntimed }

        init(widenNetEaseSearch: Bool = false) {
            self.widenNetEaseSearch = widenNetEaseSearch
        }
    }

    @MainActor
    private func searchCatalog(_ song: CatalogLyrics, providers: [CatalogProvider], track: Track,
                               key: CacheKey, revision: UUID, evidence: LookupEvidence?,
                               keeping lines: [LyricCue]?) async -> CatalogSearch? {
        var search = CatalogSearch(lines: lines)
        for provider in providers {
            guard !Task.isCancelled, self.track == track, lookupRevision == revision else { return nil }
            guard lookupVisible else { request = nil; return nil }
            if let until = catalogPausedUntil[provider], until > now() {
                healthProvider = provider == .lrclib ? .lrclib : .netEase
                healthStage = .rateLimited
                search.retries[provider] = until
                continue
            }
            let result: CatalogResult<[LyricCue]>
            switch provider {
            case .lrclib: result = await fetchLRCLIB(song, evidence: evidence)
            case .netEase: result = await fetchNetEaseCatalog(song, evidence: evidence)
            }
            guard !Task.isCancelled, self.track == track, lookupRevision == revision else { return nil }
            if let stage = result.failureStage {
                healthProvider = provider == .lrclib ? .lrclib : .netEase
                healthStage = stage
            }
            switch result {
            case .found(let cues) where cues.isEmpty:
                search.misses.insert(provider)
            case .found(let cues):
                if let lines = search.lines, provider == .netEase {
                    finishLookup(LyricWordTiming.overlay(cues, on: lines), key: key)
                    return nil
                }
                if provider == .lrclib, !cues.contains(where: { !$0.words.isEmpty }) {
                    // Show known lines while checking the same recording for word timing.
                    search.lines = cues
                    publishLookup(cues, key: key)
                } else {
                    finishLookup(cues, key: key)
                    return nil
                }
            case .paused(let until):
                catalogPausedUntil[provider] = until
                search.retries[provider] = result.recoveryDate(at: now())
            case .timedOut, .temporaryFailure:
                search.retries[provider] = result.recoveryDate(at: now())
            case .invalidResponse, .durationMismatch, .deferred, .unavailable:
                break
            }
        }
        return search
    }

    @MainActor
    private func loadCatalog(_ song: CatalogLyrics, track: Track, key: CacheKey, revision: UUID, widenNetEaseSearch: Bool) async {
        let evidence = LookupEvidence(widenNetEaseSearch: widenNetEaseSearch)
        let allProviders = CatalogProvider.allCases
        var providers = allProviders
        var originalMisses = Set<CatalogProvider>()
        var alternateMisses = Set<CatalogProvider>()
        var alternateChecked = Set<CatalogProvider>()
        var retryAlternate = Set<CatalogProvider>()
        let appleID = song.album.isEmpty ? nil : song.appleCatalogID
        var localized: CatalogResult<CatalogLyrics?>?
        var appleRetryAt: Date?
        var lines: [LyricCue]?

        for pass in 0...1 {
            guard let original = await searchCatalog(song, providers: providers, track: track, key: key, revision: revision,
                                                     evidence: evidence,
                                                     keeping: lines) else { return }
            originalMisses.formUnion(original.misses)
            lines = original.lines

            if lines == nil, let appleID, !originalMisses.isEmpty,
               localized == nil || appleRetryAt.map({ $0 <= now() }) == true {
                guard lookupVisible else { request = nil; return }
                if appleCatalogPausedUntil > now() {
                    appleRetryAt = appleCatalogPausedUntil
                } else {
                    let result = await fetchLocalizedAppleSong(song, id: appleID)
                    guard !Task.isCancelled, self.track == track, lookupRevision == revision else { return }
                    if case .paused(let until) = result { appleCatalogPausedUntil = until }
                    if let stage = result.failureStage {
                        healthProvider = .appleCatalog
                        healthStage = stage
                    }
                    localized = result
                    appleRetryAt = result.recoveryDate(at: now())
                }
            }

            var alternateRetries: [CatalogProvider: Date] = [:]
            if case .found(let alternate?) = localized {
                // A healthy source can use the verified alternate now. Never include a
                // source whose original search failed or is still waiting to retry.
                let eligible = allProviders.filter { provider in
                    originalMisses.contains(provider)
                        && (!alternateChecked.contains(provider) || retryAlternate.contains(provider))
                }
                guard let search = await searchCatalog(alternate, providers: eligible, track: track, key: key, revision: revision,
                                                       evidence: evidence,
                                                       keeping: lines) else { return }
                alternateChecked.formUnion(eligible)
                alternateMisses.formUnion(search.misses)
                alternateRetries = search.retries
                lines = search.lines
            }

            let deadline = now().addingTimeInterval(60)
            let originalRetries = original.retries.filter { $0.value <= deadline }
            let localizedRetries = alternateRetries.filter { $0.value <= deadline }
            var retryDates = Array(originalRetries.values) + Array(localizedRetries.values)
            if let appleRetryAt, appleRetryAt <= deadline { retryDates.append(appleRetryAt) }
            guard pass == 0, lookupVisible, let retryAt = retryDates.max() else { break }
            do { try await Task.sleep(for: .seconds(max(0, retryAt.timeIntervalSince(now())))) }
            catch { return }
            providers = allProviders.filter { originalRetries[$0] != nil }
            retryAlternate = Set(localizedRetries.keys)
        }

        guard !Task.isCancelled, self.track == track, lookupRevision == revision else { return }
        if let lines {
            finishLookup(lines, key: key)
        } else if originalMisses.count != allProviders.count {
            deferCatalogLookup()
        } else if appleID == nil {
            healthProvider = evidence.filteredProvider
            finishLookup([], key: key, filtered: evidence.suspiciousMiss, knownUntimed: evidence.explicitlyUntimed)
        } else if case .found(let alternate) = localized, alternate == nil || alternateMisses.count == allProviders.count {
            healthProvider = evidence.filteredProvider
            finishLookup([], key: key, filtered: evidence.suspiciousMiss, knownUntimed: evidence.explicitlyUntimed)
        } else {
            // An incomplete metadata or provider lookup is not a confirmed absence.
            deferCatalogLookup(until: appleCatalogPausedUntil)
        }
    }

    private func deferCatalogLookup(until earliest: Date = .distantPast) {
        // After the bounded retry, wait for a playback or presentation event and honor backoff.
        request = nil
        nextLookup = max(now().addingTimeInterval(30), earliest)
        checkHealth()
    }

    private func fetchAppleTrack(id: Int64, country: String) async -> CatalogResult<CatalogLyrics.AppleTrack?> {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")
        components?.queryItems = [URLQueryItem(name: "id", value: String(id)),
                                  URLQueryItem(name: "country", value: country)]
        guard let url = components?.url else { return .unavailable }
        return await catalogData(url).decode { data -> CatalogLyrics.AppleTrack?? in
            guard let response = try? JSONDecoder().decode(CatalogLyrics.AppleLookup.self, from: data) else { return nil }
            return .some(response.song(id: id))
        }
    }

    private func fetchLocalizedAppleSong(_ song: CatalogLyrics, id: Int64) async -> CatalogResult<CatalogLyrics?> {
        // A numeric Now Playing ID alone is insufficient: confirm it identifies the
        // reported recording in either storefront before trying the other set of metadata.
        let china = await fetchAppleTrack(id: id, country: "cn")
        guard case .found(let chinese) = china else { return china.decode { _ in nil } }
        guard let chinese, !Task.isCancelled else { return .found(nil) }
        let unitedStates = await fetchAppleTrack(id: id, country: "us")
        guard case .found(let american) = unitedStates else { return unitedStates.decode { _ in nil } }
        guard let american, let first = chinese.trackTimeMillis, let second = american.trackTimeMillis,
              abs(Double(first) - Double(second)) <= 50 else { return .found(nil) }
        if song.confirmsAppleTrack(american) { return .found(song.localized(using: chinese)) }
        if song.confirmsAppleTrack(chinese) { return .found(song.localized(using: american)) }
        return .found(nil)
    }

    private func fetchLRCLIB(_ song: CatalogLyrics, evidence: LookupEvidence?) async -> CatalogResult<[LyricCue]> {
        var wordLookupFailure: CatalogResult<[LyricCue]>?
        if let url = song.wordSearchURL {
            let result = await catalogData(url).decode { data in
                try? JSONDecoder().decode([CatalogLyrics.Record].self, from: data)
            }
            guard !Task.isCancelled else { return .unavailable }
            if case .paused(let until) = result { return .paused(until: until) }
            wordLookupFailure = result.incompleteSearch
            if case .found(let records) = result, let evidence {
                let flags = song.diagnosticCandidates(records, summaryOnly: true)
                if flags.filtered { evidence.filteredProvider = .lrclib }
                evidence.explicitlyUntimed = evidence.explicitlyUntimed || flags.explicitlyUntimed
            }
            if case .found(let records) = result, let id = song.bestWordID(in: records),
               let recordURL = URL(string: "https://lrclib.net/api/get/\(id)") {
                let record = await catalogData(recordURL).decode { data in
                    try? JSONDecoder().decode(CatalogLyrics.Record.self, from: data)
                }
                if case .paused(let until) = record { return .paused(until: until) }
                wordLookupFailure = record.incompleteSearch
                if case .found(let record) = record, record.id == id {
                    let cues = song.verifiedCues(in: record)
                    if !cues.isEmpty { return .found(cues) }
                }
            }
        }
        guard !Task.isCancelled else { return .unavailable }
        guard let url = song.searchURL else { return .unavailable }
        let lines: CatalogResult<[LyricCue]> = await catalogData(url).decode { data in
            guard let records = try? JSONDecoder().decode([CatalogLyrics.Record].self, from: data) else { return nil }
            if let evidence {
                let flags = song.diagnosticCandidates(records)
                if flags.filtered { evidence.filteredProvider = .lrclib }
                evidence.explicitlyUntimed = evidence.explicitlyUntimed || flags.explicitlyUntimed
            }
            return song.syncedCues(in: records)
        }
        if case .found(let cues) = lines, cues.isEmpty, let wordLookupFailure {
            return wordLookupFailure
        }
        return lines
    }

    private func fetchNetEaseIDs(_ song: CatalogLyrics, includeArtist: Bool, limit: Int = 15,
                                 evidence: LookupEvidence?, nativeFallback: Bool) async -> CatalogResult<[Int]> {
        guard let url = song.netEaseSearchURL(includeArtist: includeArtist, limit: limit) else { return .unavailable }
        return await catalogData(url).decode { data in
            guard let response = try? JSONDecoder().decode(CatalogLyrics.NetEaseSearch.self, from: data),
                  response.code == 200 else { return nil }
            let songs = response.result?.songs ?? []
            let ids = song.bestNetEaseIDs(in: songs, nativeFallback: nativeFallback)
            if ids.isEmpty, let evidence, song.hasPlausibleNetEaseCandidate(songs) { evidence.filteredProvider = .netEase }
            return ids
        }
    }

    private func playbackCacheID(_ candidates: [Int], revision: UUID, waitForReader: Bool) async -> Int? {
        guard (2...30).contains(candidates.count), let playback = netEasePlayback, nativeRetryEligible else { return nil }
        let candidateSet = Set(candidates)
        let epoch = playbackCacheEpoch
        let read = readPlaybackCache
        func stillPlaying() -> Bool {
            !Task.isCancelled && lookupRevision == revision && netEasePlayback == playback
                && playbackCacheEpoch == epoch && nativeRetryEligible
        }
        func inspect() async -> Int? {
            let latest = await Task.detached(priority: .utility) { read(playback) }.value
            guard stillPlaying() else { return nil }
            let prior = playbackCacheEvidence.flatMap { evidence in
                evidence.revision == revision && evidence.playback == playback && evidence.candidates == candidateSet
                    ? evidence.sample : nil
            }
            guard let latest else { playbackCacheEvidence = nil; return nil }
            switch NetEasePlaybackCache.verify(candidates: candidateSet, latest: latest, previous: prior,
                                              startedAt: playback.startedAt) {
            case .verified(let id):
                playbackCacheEvidence = nil
                return id
            case .waitingForMovement:
                playbackCacheEvidence = (revision, playback, candidateSet, latest)
            case .rejected:
                playbackCacheEvidence = nil
            }
            return nil
        }
        if let id = await inspect() { return id }
        // Search can finish before the player opens its reader. Give an unresolved
        // edition one more chance at startup, without polling the cache.
        guard stillPlaying(), waitForReader, now().timeIntervalSince(playback.startedAt) <= 5 else { return nil }
        do { try await Task.sleep(for: .milliseconds(800)) } catch { return nil }
        guard stillPlaying() else { return nil }
        return await inspect()
    }

    private func fetchNetEaseCatalog(_ song: CatalogLyrics, evidence: LookupEvidence?,
                                    nativeRevision: UUID? = nil) async -> CatalogResult<[LyricCue]> {
        let nativeFallback = nativeRevision != nil
        if nativeFallback && (!lookupVisible || hiddenForTrack) { return .deferred }
        var search = await fetchNetEaseIDs(song, includeArtist: true, evidence: evidence, nativeFallback: nativeFallback)
        // A combined query can omit the exact track from the result window. Broaden
        // discovery only when there were no matches and the edition can be checked.
        if case .found(let ids) = search, ids.isEmpty, !song.album.isEmpty, !Task.isCancelled {
            if nativeFallback && (!lookupVisible || hiddenForTrack) { return .deferred }
            // A retry after rejection can inspect more candidates using
            // the same search fields. Every returned candidate goes through the same matcher.
            let limit = evidence?.widenNetEaseSearch == true ? 30 : 15
            search = await fetchNetEaseIDs(song, includeArtist: false, limit: limit, evidence: evidence, nativeFallback: nativeFallback)
        }
        guard case .found(let ids) = search else { return search.decode { _ in nil } }
        if let nativeRevision, let evidence, (2...30).contains(ids.count) {
            evidence.nativeCandidates = ids
            let verified = await playbackCacheID(ids, revision: nativeRevision, waitForReader: true)
            guard !Task.isCancelled else { return .unavailable }
            guard lookupVisible, !hiddenForTrack else { return .deferred }
            if let id = verified {
                evidence.playbackID = id
                if let cached = cachedLookup(for: .netEase(String(id))) { return .found(cached.cues) }
                return await fetchNetEaseID(String(id), duration: song.duration, evidence: evidence, native: true)
                    .decode { song.netEaseCues($0) }
            }
        }

        // Only the local check can resolve a larger tie. Cap the lyric requests for consensus.
        guard ids.count <= (nativeFallback ? 3 : 2) else {
            evidence?.filteredProvider = .netEase
            if nativeFallback { evidence?.nativeIDConflict = true }
            return .found([])
        }

        var best: [LyricCue] = []
        for id in ids {
            guard !Task.isCancelled else { return .unavailable }
            if nativeFallback && (!lookupVisible || hiddenForTrack) { return .deferred }
            let response = await fetchNetEaseID(String(id), duration: song.duration, evidence: evidence, native: nativeFallback)
                .decode { song.netEaseCues($0) }
            guard case .found(let cues) = response else { return response }
            guard !cues.isEmpty else {
                // One playable alias is insufficient to establish agreement if another
                // same-ranked ID provides no verifiable timeline at all.
                if nativeFallback && ids.count > 1 {
                    evidence?.filteredProvider = .netEase
                    evidence?.nativeIDConflict = true
                    return .found([])
                }
                continue
            }
            // Every tied native ID must agree on both words and synchronized times.
            if !best.isEmpty && cues != best {
                evidence?.filteredProvider = .netEase
                if nativeFallback { evidence?.nativeIDConflict = true }
                return .found([])
            }
            best = cues
        }
        return .found(best)
    }

    private func catalogData(_ url: URL) async -> CatalogResult<Data> {
        var request = URLRequest(url: url)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        request.setValue("notchplayer/\(version) (https://github.com/thorpjia-cloud/notchplayer)", forHTTPHeaderField: "User-Agent")
        let data: Data
        let rawResponse: URLResponse
        do {
            (data, rawResponse) = try await requestData(request)
        } catch let error as URLError {
            switch error.code {
            case .timedOut:
                return .timedOut
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .networkConnectionLost, .notConnectedToInternet:
                return .temporaryFailure
            default:
                return .unavailable
            }
        } catch {
            return .unavailable
        }
        guard let response = rawResponse as? HTTPURLResponse else { return .unavailable }
        let retryAfter = response.value(forHTTPHeaderField: "Retry-After")
        if response.statusCode == 429 || (response.statusCode == 503 && retryAfter != nil) {
            let header = retryAfter?.trimmingCharacters(in: .whitespaces) ?? ""
            if let seconds = Int(header), seconds >= 0 {
                return .paused(until: now().addingTimeInterval(Double(seconds)))
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
            return .paused(until: formatter.date(from: header) ?? now().addingTimeInterval(60))
        }
        if [500, 502, 503, 504].contains(response.statusCode) { return .temporaryFailure }
        guard response.statusCode == 200 else { return .unavailable }
        guard data.count <= 1_000_000 else { return .invalidResponse }
        return .found(data)
    }

    private struct NetEaseLyricResponse: Decodable {
        struct LRC: Decodable { let lyric: String? }
        let code: Int
        let lrc: LRC?
        let yrc: LRC?
        let nolyric: Bool?

        func cues(duration: TimeInterval) -> [LyricCue] {
            guard nolyric != true else { return [] }
            let parsed = lrc?.lyric.map(LyricCue.parse) ?? []
            let plain = LyricCue.validatedTimeline(parsed, duration: duration)
            let timed = yrc?.lyric.map { LyricWordTiming.yrc($0, duration: duration) } ?? []
            return LyricWordTiming.overlay(timed, on: plain)
        }
    }

    private func fetchNetEaseID(_ id: String, duration: TimeInterval, evidence: LookupEvidence? = nil,
                                native: Bool = false) async -> CatalogResult<[LyricCue]> {
        var confirmedUntimed = false
        var missingFields = false
        func decode(_ response: CatalogResult<Data>) -> CatalogResult<[LyricCue]> {
            var durationMismatch = false
            confirmedUntimed = false
            missingFields = false
            let decoded = response.decode { data -> [LyricCue]? in
                guard let payload = try? JSONDecoder().decode(NetEaseLyricResponse.self, from: data),
                      payload.code == 200 else { return nil }
                if payload.nolyric == true {
                    confirmedUntimed = true
                    evidence?.explicitlyUntimed = true
                } else if native, payload.lrc?.lyric == nil, payload.yrc?.lyric == nil {
                    missingFields = true
                    return nil
                }
                let cues = payload.cues(duration: duration)
                if native, cues.isEmpty, duration > 0, !payload.cues(duration: 0).isEmpty {
                    durationMismatch = true
                    return nil
                }
                return cues
            }
            return durationMismatch ? .durationMismatch : decoded
        }
        let newer = URL(string: "https://music.163.com/api/song/lyric/v1?id=\(id)&lv=-1&yv=0")!
        let result = decode(await catalogData(newer))
        if case .found(let cues) = result, !cues.isEmpty { return result }
        if case .paused = result { return result }
        let newerConfirmedUntimed = confirmedUntimed
        let newerMissingFields = missingFields
        guard !Task.isCancelled else { return .unavailable }
        let legacy = URL(string: "https://music.163.com/api/song/lyric?id=\(id)&lv=1")!
        let fallback = decode(await catalogData(legacy))
        if native && ((newerConfirmedUntimed && missingFields) || (confirmedUntimed && newerMissingFields)) { return .found([]) }
        if case .durationMismatch = result, case .invalidResponse = fallback { return result }
        // An empty legacy response cannot establish a miss while the richer source is unreachable.
        if case .found(let cues) = fallback, cues.isEmpty, let failure = result.incompleteSearch {
            return failure
        }
        return fallback
    }

    private func setCues(_ cues: [TimedPhrase]) {
        self.cues = cues
        cueOwner = cues.isEmpty ? nil : lookupRevision
        if ready != !cues.isEmpty { ready = !cues.isEmpty }
        refresh()
    }

    private func refresh() {
        defer { checkHealth() }
        timer?.invalidate()
        timer = nil
        guard visible, !cues.isEmpty else {
            // Keep the last phrase in the outgoing view while the wing closes. Scheduling is stopped.
            if width > 0 && !ready && line != .empty { line = .empty; lineOwner = nil }
            return
        }
        let instant = now()
        let position = progress.position(at: instant)
        let next = cues.firstIndex { $0.time > position } ?? cues.endIndex
        let phrase = next > 0 ? cues[next - 1].phrase : .empty
        lineOwner = cueOwner
        if line != phrase { line = phrase }
        guard next < cues.endIndex, let delay = progress.timeUntilPosition(cues[next].time, at: instant) else { return }
        let fireAt = instant.addingTimeInterval(max(0.015, delay))
        let timer = Timer(fire: fireAt, interval: 0, repeats: false) { [weak self] _ in self?.refresh() }
        timer.tolerance = 0.015
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func checkHealth() {
        guard !checkingHealth else { return }
        checkingHealth = true
        let instant = now()
        let position = progress.position(at: instant)
        let hasPlayback = width > 0 && visible && lookupVisible && !hiddenForTrack && supportedHealthInput
            && progress.isAdvancing && (progress.duration == 0 || position < progress.duration)
        if healthRetry && !hasPlayback {
            request?.cancel()
            request = nil
            nextLookup = max(nextLookup, instant.addingTimeInterval(30))
        }
        let reference = healthTimeline?.revision == lookupRevision ? healthTimeline : nil
        let expectedTimeline = hasPlayback ? (cues.isEmpty ? reference?.phrases ?? [] : cues) : []
        let expected = expectedTimeline.last { $0.time <= position }?.phrase ?? .empty
        let next = expectedTimeline.first { $0.time > position }
        let delay = next.flatMap { progress.timeUntilPosition($0.time, at: instant) }
        let lookup: LyricHealthMonitor.Lookup
        if ready { lookup = .loaded }
        else if request != nil { lookup = .requesting }
        else if filteredMiss { lookup = .filteredCandidates }
        else if let lastAvailability, lastAvailability.track == track, !lastAvailability.hasLyrics {
            lookup = knownUntimedMiss ? .noMatch : .unverifiedEmpty
        }
        else { lookup = nextLookup > instant ? .retrying : .waiting }
        let stale = (cueOwner.map { $0 != lookupRevision } ?? false)
            || (!line.text.isEmpty && lineOwner != lookupRevision)
        let nativeRetryHandled = nativeFailure.map { $0.canWake || usedNativeFailureWake } ?? false
        let canRecoverNativeTimeout = hasPlayback && request == nil && requiresNativeTimeoutRecovery && !usedNativeTimeoutRecovery
        let canRetryAt: Date
        if canRecoverNativeTimeout {
            canRetryAt = max(nextLookup, catalogPausedUntil[.netEase] ?? .distantPast)
        } else {
            canRetryAt = track == nil || nativeConflictRetry != nil || nativeRetryHandled ? Date.distantFuture
                : lookupStartedAt?.addingTimeInterval(75) ?? (filteredMiss ? instant : nextLookup)
        }
        let source: LyricHealthMonitor.Source
        switch presentationTrack?.track.source {
        case ArtworkState.Track.netEaseSource: source = .netEase
        case "com.apple.Music": source = .appleMusic
        case "com.spotify.client": source = .spotify
        default: source = .unknown
        }
        let sample = LyricHealthMonitor.Sample(
            track: supportedHealthInput ? healthTrack : nil, eligible: hasPlayback, position: position, lookup: lookup,
            ready: ready, showingText: !line.text.isEmpty, expectsText: !expected.text.isEmpty,
            hasReference: reference != nil, matchesTimeline: line == expected, stale: stale,
            nextCueCheck: delay.map { instant.addingTimeInterval($0 + 0.65) }, recoveryAllowedAt: canRetryAt,
            source: source, provider: healthProvider, stage: healthStage
        )
        let decision = health.evaluate(sample, at: instant)
        if let recovery = decision.recovery {
            switch recovery {
            case .restoreTimeline:
                if let reference { setCues(split(reference.source)) }
            case .refreshLine:
                refresh()
            case .discardStale:
                line = .empty
                lineOwner = nil
                if let reference { setCues(split(reference.source)) }
                else {
                    setCues([])
                    load()
                    healthRetry = request != nil
                }
            case .retryLookup:
                if canRecoverNativeTimeout {
                    load(recoveringNativeTimeout: true)
                } else {
                    request?.cancel()
                    request = nil
                    let rejectedCandidates = filteredMiss
                    if rejectedCandidates, let key = track?.cacheKey { cache[key] = nil }
                    filteredMiss = false
                    nextLookup = .distantPast
                    load(widenNetEaseSearch: rejectedCandidates)
                }
                healthRetry = request != nil
            }
        }
        checkingHealth = false
        scheduleHealth(at: decision.recovery == nil ? decision.wake : instant.addingTimeInterval(0.03))
    }

    private func scheduleHealth(at next: Date?) {
        if let next, let healthWake, abs(next.timeIntervalSince(healthWake)) < 0.10 { return }
        healthTimer?.invalidate()
        healthTimer = nil
        healthWake = next
        guard let next else { return }
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            self?.healthWake = nil
            self?.checkHealth()
        }
        healthTimer = timer
        timer.tolerance = 0.10
        RunLoop.main.add(timer, forMode: .common)
    }

    private func split(_ source: [LyricCue]) -> [TimedPhrase] {
        let intervals: [TimeInterval?] = zip(source, source.dropFirst()).map { current, following in
            let interval = following.time - current.time
            guard !current.text.isEmpty, !following.text.isEmpty, (0.35...16).contains(interval) else {
                return nil
            }
            return interval
        }
        let trackCadence = Self.median(intervals.compactMap { $0 }) ?? 4
        let trackEnd = progress.duration > 0 ? progress.duration : .infinity
        var result: [TimedPhrase] = []
        for (index, cue) in source.enumerated() {
            guard cue.time < trackEnd else { break }
            guard !cue.text.isEmpty else {
                result.append(TimedPhrase(time: cue.time, phrase: .empty))
                continue
            }
            let nextStart = index + 1 < source.count ? source[index + 1].time : .infinity
            let nearby = intervals[max(0, index - 3)..<min(intervals.count, index + 4)].compactMap { $0 }
            let cadence = nearby.count >= 3 ? (Self.median(nearby) ?? trackCadence) : trackCadence
            let gap = nextStart - cue.time
            let includesBreak = gap > max(8, cadence * 1.8)
            // LRC gives the beginning of every line. Estimate subphrases only within the
            // sung portion, leaving a clear interval during an instrumental or outro.
            let windowEnd = includesBreak ? cue.time + min(16, max(3, cadence * 1.25)) : nextStart
            let end = min(windowEnd, trackEnd)
            let span = end - cue.time
            let parts = LyricPhrase.layout(cue.text, width: width)
            if let starts = LyricWordTiming.fragmentStarts(for: cue, phrases: parts, before: min(nextStart, trackEnd)) {
                for (time, part) in zip(starts, parts) {
                    result.append(TimedPhrase(time: time, phrase: part))
                }
                // Honor the source's line end during breaks, but avoid flicker at short pauses.
                let estimatedEnd = max(windowEnd, (cue.words.last?.time ?? cue.time) + 0.6)
                let timedEnd = min(cue.end ?? estimatedEnd, trackEnd)
                if timedEnd < nextStart, nextStart - timedEnd >= 1.2 {
                    result.append(TimedPhrase(time: timedEnd, phrase: .empty))
                }
                continue
            }
            let count = max(1, parts.reduce(0) { $0 + $1.text.count })
            var shown = 0
            for part in parts {
                let time = cue.time + span * Double(shown) / Double(count)
                result.append(TimedPhrase(time: time, phrase: part))
                shown += part.text.count
            }
            if includesBreak || trackEnd < nextStart {
                result.append(TimedPhrase(time: end, phrase: .empty))
            }
        }
        return result
    }

    private static func median(_ intervals: [TimeInterval]) -> TimeInterval? {
        let sorted = intervals.sorted()
        guard !sorted.isEmpty else { return nil }
        let middle = sorted.count / 2
        return (sorted[(sorted.count - 1) / 2] + sorted[middle]) / 2
    }
}

private extension CompactLyrics {
    var displayRevision: UUID { lookupRevision }
}

struct CompactLyricLine: View {
    let lyrics: CompactLyrics
    let usesLightText: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NativeLine(lyrics: lyrics, usesLightText: usesLightText, reduceMotion: reduceMotion)
            .frame(maxWidth: .infinity)
            .frame(height: 20)
            .clipped()
    }

    private struct NativeLine: NSViewRepresentable {
        let lyrics: CompactLyrics
        let usesLightText: Bool
        let reduceMotion: Bool

        func makeNSView(context: Context) -> LineView { LineView(frame: .zero) }
        func updateNSView(_ view: LineView, context: Context) {
            view.configure(usesLightText: usesLightText, reduceMotion: reduceMotion)
            view.observe(lyrics)
        }
        static func dismantleNSView(_ view: LineView, coordinator: ()) { view.stopObserving() }
    }

    final class LineView: NSView {
        private let labels = [CATextLayer(), CATextLayer()]
        private var current = 0
        private var revision: UUID?
        private var showedText = false
        private var usesLightText = true
        private var reduceMotion = false
        private weak var lyrics: CompactLyrics?
        private var subscription: AnyCancellable?

        override init(frame: NSRect) {
            super.init(frame: frame)
            let backing = CALayer()
            backing.masksToBounds = true
            layer = backing
            wantsLayer = true
            setAccessibilityRole(.staticText)
            setAccessibilityElement(false)

            for label in labels {
                label.alignmentMode = .center
                label.truncationMode = .end
                label.isWrapped = false
                label.opacity = 0
                label.shadowOpacity = 0.26
                label.shadowRadius = 1
                label.shadowOffset = CGSize(width: 0, height: -0.5)
                label.contentsScale = 2
                backing.addSublayer(label)
            }
        }

        required init?(coder: NSCoder) { nil }

        override var isOpaque: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            let font = LyricPhrase.font
            let height = ceil(font.ascender - font.descender + font.leading)
            let frame = CGRect(x: bounds.minX, y: bounds.midY - height / 2, width: bounds.width, height: height)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for label in labels where label.frame != frame { label.frame = frame }
            CATransaction.commit()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateContentsScale()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            updateContentsScale()
        }

        private func updateContentsScale() {
            guard let scale = window?.backingScaleFactor else { return }
            for label in labels where label.contentsScale != scale { label.contentsScale = scale }
        }

        func configure(usesLightText: Bool, reduceMotion: Bool) {
            if self.reduceMotion != reduceMotion && reduceMotion {
                for label in labels { label.removeAnimation(forKey: "slide") }
            }
            self.reduceMotion = reduceMotion
            guard self.usesLightText != usesLightText else { return }
            self.usesLightText = usesLightText
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for label in labels {
                if let text = (label.string as? NSAttributedString)?.string { write(text, to: label) }
            }
            CATransaction.commit()
        }

        func observe(_ lyrics: CompactLyrics) {
            guard self.lyrics !== lyrics else { return }
            stopObserving()
            self.lyrics = lyrics
            subscription = lyrics.$line.removeDuplicates().sink { [weak self, weak lyrics] phrase in
                guard let self, let lyrics else { return }
                self.show(phrase.text, revision: lyrics.displayRevision)
            }
        }

        func stopObserving() {
            subscription?.cancel()
            subscription = nil
            lyrics = nil
            revision = nil
            showedText = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for label in labels {
                label.removeAllAnimations()
                label.string = nil
                label.opacity = 0
            }
            CATransaction.commit()
            setAccessibilityValue(nil)
            setAccessibilityElement(false)
        }

        private func write(_ text: String, to label: CATextLayer) {
            let foreground = usesLightText ? NSColor.white : NSColor.black.withAlphaComponent(0.9)
            label.string = NSAttributedString(string: text, attributes: [.font: LyricPhrase.font, .foregroundColor: foreground])
            label.shadowColor = (usesLightText ? NSColor.black : NSColor.white).cgColor
        }

        func show(_ text: String, revision: UUID) {
            let outgoing = labels[current]
            if self.revision == revision, (outgoing.string as? NSAttributedString)?.string == text { return }
            let animate = self.revision == revision && showedText
            self.revision = revision
            showedText = animate || !text.isEmpty

            // Start the exit from the visible position even if the previous entry is still moving.
            let presentation = outgoing.presentation()
            let outgoingOpacity = presentation?.opacity ?? outgoing.opacity
            let outgoingOffset = presentation?.transform.m42 ?? 0
            current = 1 - current
            let incoming = labels[current]

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            outgoing.removeAllAnimations()
            incoming.removeAllAnimations()
            write(text, to: incoming)
            incoming.opacity = text.isEmpty ? 0 : 1
            outgoing.opacity = 0
            if animate {
                if outgoingOpacity > 0 {
                    animateLayer(outgoing, keyPath: "opacity", key: "fade", from: CGFloat(outgoingOpacity), to: 0)
                    if !reduceMotion { animateLayer(outgoing, keyPath: "transform.translation.y", key: "slide", from: outgoingOffset, to: 8) }
                }
                if !text.isEmpty {
                    animateLayer(incoming, keyPath: "opacity", key: "fade", from: 0, to: 1)
                    if !reduceMotion { animateLayer(incoming, keyPath: "transform.translation.y", key: "slide", from: -8, to: 0) }
                }
            }
            CATransaction.commit()

            setAccessibilityValue(text.isEmpty ? nil : text)
            setAccessibilityElement(!text.isEmpty)
        }

        private func animateLayer(_ label: CATextLayer, keyPath: String, key: String, from: CGFloat, to: CGFloat) {
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = from
            animation.toValue = to
            animation.duration = 0.16
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            label.add(animation, forKey: key)
        }
    }
}
