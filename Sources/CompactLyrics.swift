import AppKit
import SwiftUI

struct LyricCue: Equatable {
    let time: TimeInterval
    let text: String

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
    @Published private(set) var line = LyricPhrase.empty

    private struct TimedPhrase {
        let time: TimeInterval
        let phrase: LyricPhrase
    }

    private final class DirectRequest: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    private static let network: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration, delegate: DirectRequest(), delegateQueue: nil)
    }()

    private let progress: PlaybackProgress
    private var track: ArtworkState.AlbumTrack?
    private var lastAvailability: (track: ArtworkState.AlbumTrack, hasLyrics: Bool)?
    private var nextLookup = Date.distantPast
    private var width: CGFloat = 0
    private var visible = false
    private var request: Task<Void, Never>?
    private var timer: Timer?
    private var cache: [String: [LyricCue]] = [:]
    private var cues: [TimedPhrase] = []

    init(progress: PlaybackProgress) { self.progress = progress }

    func setPresentation(width: CGFloat, visible: Bool) {
        let resized = self.width != width
        self.width = width
        self.visible = visible
        if width == 0 {
            request?.cancel()
            request = nil
            nextLookup = .distantPast
            setCues([])
        } else if resized { load() }
        else { refresh() }
    }

    func update(track: ArtworkState.Track?, duration: Double = 0) {
        let candidate = track.flatMap {
            $0.source == ArtworkState.Track.netEaseSource ? ArtworkState.AlbumTrack(track: $0, duration: duration) : nil
        }
        if self.track != candidate {
            self.track = candidate
            updateHint()
            request?.cancel()
            request = nil
            nextLookup = .distantPast
            if line != .empty { line = .empty }
            setCues([])
        } else {
            refresh()
        }
        if cues.isEmpty { load() }
    }

    private func updateHint() {
        let available = track.map { candidate in
            if let lastAvailability, lastAvailability.track == candidate { return lastAvailability.hasLyrics }
            if let id = candidate.track.providerTrackID, let saved = cache[id] { return !saved.isEmpty }
            return true
        } ?? false
        if canHint != available { canHint = available }
    }

    private func load() {
        guard width > 0, let track else { setCues([]); return }
        guard request == nil, Date() >= nextLookup else { return }
        request = Task { @MainActor [weak self] in
            let id = await Task.detached(priority: .utility) {
                HighResolutionArtwork.netEaseTrackID(track: track.track, duration: track.duration)
            }.value
            guard !Task.isCancelled else { return }
            if let self, let id, let saved = self.cache[id] {
                self.finishLookup(saved, id: id)
                return
            }
            guard let id, id != "0", !id.isEmpty, id.utf8.count <= 20,
                  id.utf8.allSatisfy({ (48...57).contains($0) }),
                  let url = URL(string: "https://music.163.com/api/song/lyric?id=\(id)&lv=1") else {
                self?.finishLookup(nil, id: nil)
                return
            }
            let result = await Self.fetch(url)
            guard !Task.isCancelled else { return }
            self?.finishLookup(result, id: id)
        }
    }

    private func finishLookup(_ result: [LyricCue]?, id: String?) {
        request = nil
        guard let result, let id else {
            // Retry on a subsequent media update, without running another poller.
            nextLookup = Date().addingTimeInterval(10)
            return
        }
        if cache[id] == nil && cache.count >= 24 { cache.removeAll(keepingCapacity: true) }
        cache[id] = result
        if let track { lastAvailability = (track, !result.isEmpty) }
        updateHint()
        nextLookup = result.isEmpty ? .distantFuture : .distantPast
        setCues(width > 0 ? split(result) : [])
    }

    private static func fetch(_ url: URL) async -> [LyricCue]? {
        struct Result: Decodable {
            struct LRC: Decodable { let lyric: String? }
            let code: Int
            let lrc: LRC?
            let nolyric: Bool?
        }
        guard let (data, response) = try? await network.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 256_000,
              let result = try? JSONDecoder().decode(Result.self, from: data),
              result.code == 200 else { return nil }
        guard result.nolyric != true, let lyric = result.lrc?.lyric else { return [] }
        return LyricCue.parse(lyric)
    }

    private func setCues(_ cues: [TimedPhrase]) {
        self.cues = cues
        if ready != !cues.isEmpty { ready = !cues.isEmpty }
        refresh()
    }

    private func refresh() {
        timer?.invalidate()
        timer = nil
        guard visible, !cues.isEmpty else {
            // Keep the last phrase in the outgoing view while the wing closes. Scheduling is stopped.
            if width > 0 && !ready && line != .empty { line = .empty }
            return
        }
        let position = progress.position(at: Date())
        let next = cues.firstIndex { $0.time > position } ?? cues.endIndex
        let phrase = next > 0 ? cues[next - 1].phrase : .empty
        if line != phrase { line = phrase }
        guard next < cues.endIndex, let delay = progress.timeUntilPosition(cues[next].time) else { return }
        let timer = Timer(timeInterval: max(0.015, delay), repeats: false) { [weak self] _ in self?.refresh() }
        timer.tolerance = 0.015
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func split(_ source: [LyricCue]) -> [TimedPhrase] {
        var result: [TimedPhrase] = []
        for (index, cue) in source.enumerated() {
            let end = index + 1 < source.count ? source[index + 1].time : cue.time + 6
            let span = end - cue.time
            let parts = LyricPhrase.layout(cue.text, width: width)
            let count = max(1, parts.reduce(0) { $0 + $1.text.count })
            var shown = 0
            for part in parts {
                // The provider timestamps whole lines; divide their duration between visible phrases.
                let time = cue.time + span * Double(shown) / Double(count)
                result.append(TimedPhrase(time: time, phrase: part))
                shown += part.text.count
            }
        }
        return result
    }
}

struct CompactLyricLine: View {
    @ObservedObject var lyrics: CompactLyrics
    let usesLightText: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Text(lyrics.line.text)
                .font(Font(LyricPhrase.font))
                .foregroundStyle(usesLightText ? Color.white : Color.black.opacity(0.9))
                .shadow(color: (usesLightText ? Color.black : Color.white).opacity(0.26), radius: 1, y: 0.5)
                .lineLimit(1)
                .id(lyrics.line.text)
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .offset(y: 8).combined(with: .opacity),
                                                                 removal: .offset(y: -8).combined(with: .opacity)))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 20)
        .clipped()
        .animation(.easeInOut(duration: 0.22), value: lyrics.line)
    }
}
