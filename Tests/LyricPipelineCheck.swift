import Foundation

private final class LyricsFixture: URLProtocol {
    private static let lock = NSLock()
    private static var requests: [String: Int] = [:]
    private static var cancelled = 0

    static let words = """
    [00:04.00]Synthetic first phrase
    [00:07.00]
    [00:12.00]Synthetic second phrase
    [99:00.01]Reserved credit
    [99:00.02]Reserved note
    """

    static func count(_ key: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return requests[key, default: 0]
    }

    static var cancellations: Int {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String { fields.first { $0.name == name }?.value ?? "" }
        let title = value("track_name")
        let key = url.path + "|" + title + value("s") + value("country") + value("id")
        Self.lock.lock()
        Self.requests[key, default: 0] += 1
        let attempt = Self.requests[key]!
        Self.lock.unlock()

        var status = 200
        let body: Any
        switch (url.host, url.path) {
        case ("lrclib.net", "/api/v2/search"):
            if title == "Pending Song" { return }
            if title == "Locale Song (2026 Version)" && attempt == 1 { status = 503 }
            body = []
        case ("lrclib.net", "/api/search"):
            if title == "Locale Song (2026 Version)" && attempt == 1 { status = 503 }
            body = title == "Success Song"
                ? [["id": 204, "trackName": title, "artistName": "Fixture Artist", "albumName": "Fixture Album",
                    "duration": 200.0, "syncedLyrics": "[00:04]Only the new song\n[00:12]More test text"]]
                : []
        case ("itunes.apple.com", "/lookup"):
            let chinese = value("country") == "cn"
            body = ["results": [["kind": "song", "trackId": 1001,
                                 "trackName": chinese ? "样本曲" : "Locale Song (2026 Version)",
                                 "artistName": chinese ? "样本艺人" : "Fixture Artist",
                                 "collectionName": chinese ? "样本专辑" : "Fixture Album",
                                 "trackTimeMillis": 200000]]]
        case ("music.163.com", "/api/search/get/web"):
            let songs: [[String: Any]] = value("s") == "样本曲"
                ? [["id": 2001, "name": "样本曲", "artists": [["name": "样本艺人"]],
                    "album": ["name": "样本专辑"], "duration": 200000]]
                : []
            body = ["code": 200, "result": ["songs": songs]]
        case ("music.163.com", "/api/song/lyric/v1"):
            precondition(["2001", "2002"].contains(value("id")))
            body = ["code": 200, "lrc": ["lyric": Self.words]]
        default:
            preconditionFailure("Unexpected lyric request: \(url.host ?? "")\(url.path)")
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        guard request.url?.absoluteString.contains("Pending%20Song") == true else { return }
        Self.lock.lock()
        Self.cancelled += 1
        Self.lock.unlock()
    }
}

@main
struct LyricPipelineCheck {
    @MainActor
    static func main() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LyricsFixture.self]
        let network = URLSession(configuration: config)
        let progress = PlaybackProgress()
        let lyrics = CompactLyrics(progress: progress, network: network)
        func metadata(_ title: String, bundle: String = "com.apple.Music", id: String? = nil) -> [String: Any] {
            var result: [String: Any] = ["title": title, "artist": "Fixture Artist", "album": "Fixture Album",
                                         "bundleIdentifier": bundle, "contentItemIdentifier": title,
                                         "mediaType": "MRMediaRemoteMediaTypeMusic"]
            result["uniqueIdentifier"] = id
            return result
        }
        func load(_ info: [String: Any]) -> ArtworkState.Track {
            let track = ArtworkState.Track(info)!
            lyrics.update(track: track, duration: 200, metadata: info)
            return track
        }
        func position(_ time: Double) {
            progress.update(elapsed: time, timestamp: Date(), rate: 0, duration: 200, playing: false, available: true)
            lyrics.setPresentation(width: 180, visible: true)
        }

        let parsed = LyricCue.parse(LyricsFixture.words)
        precondition(LyricCue.validatedTimeline(parsed, duration: 200).count == 3)
        let playable = Array(parsed.prefix(3))
        precondition(LyricCue.validatedTimeline([playable[0]], duration: 200) == [playable[0]])
        precondition(LyricCue.validatedTimeline([playable[0], parsed.last!], duration: 200).isEmpty)
        precondition(LyricCue.validatedTimeline(playable + [.init(time: 301, text: "Isolated marker")], duration: 200) == playable)
        precondition(LyricCue.validatedTimeline(playable + [.init(time: 211, text: "Overrun")], duration: 200).isEmpty)
        precondition(LyricCue.validatedTimeline(playable + [.init(time: 301, text: "Overrun one"),
                                                           .init(time: 304, text: "Overrun two")], duration: 200).isEmpty)
        let wordData = """
        [4000,1000](4000,1000,0)Hello
        [12000,1000](12000,1000,0)World
        [5940001,1000](5940001,1000,0)Credit
        """
        precondition(LyricWordTiming.yrc(wordData, duration: 200).count == 2)
        let lyricsfile = """
        lines:
          - text: Hello
            start_ms: 4000
            end_ms: 5000
            words:
              - text: Hello
                start_ms: 4000
          - text: World
            start_ms: 12000
          - text: Credit
            start_ms: 5940001
        """
        let wordCues = LyricWordTiming.lyricsfile(lyricsfile, duration: 200)
        precondition(wordCues.count == 2 && wordCues[0].words.first?.time == 4)

        let exactInfo = metadata("Fixture. Song")
        let exact = CatalogLyrics(track: ArtworkState.Track(exactInfo)!, duration: 200, metadata: exactInfo)!
        func record(_ id: Int, title: String = "Fixture. Song", album: String = "Fixture Album",
                    duration: Double = 200, text: String = LyricsFixture.words) -> CatalogLyrics.Record {
            .init(id: id, trackName: title, artistName: "Fixture Artist", albumName: album,
                  duration: duration, instrumental: false, syncedLyrics: text, hasWordSync: true, lyricsfile: nil)
        }
        precondition(exact.bestWordID(in: [record(1, title: "Fixture․ Song"), record(2)]) == 2)
        precondition(exact.verifiedCues(in: record(3, duration: 205)).isEmpty)
        precondition(exact.verifiedCues(in: record(4, album: "Live Edition")).isEmpty)
        precondition(exact.verifiedCues(in: record(5)).count == 3)
        precondition(exact.syncedCues(in: [record(6), record(7, text: "[00:04]A conflict\n[00:12]Different")]).isEmpty)

        var creditedInfo = metadata("Fixture. Song [feat. Test Orchestra]")
        creditedInfo["album"] = "Fixture Album (feat. Test Orchestra) - Single"
        let credited = CatalogLyrics(track: ArtworkState.Track(creditedInfo)!, duration: 200, metadata: creditedInfo)!
        precondition(credited.verifiedCues(in: record(8)).count == 3)
        precondition(credited.verifiedCues(in: record(9, album: "Fixture Album (feat. Another Orchestra)")).isEmpty)
        precondition(credited.verifiedCues(in: record(10, album: "Fixture Album (feat. Test Orchestra) [Live]")).isEmpty)
        precondition(credited.verifiedCues(in: record(11, album: "Fixture Album feat. Test Orchestra - Live")).isEmpty)

        position(5)
        _ = load(metadata("Locale Song (2026 Version)", id: "1001"))
        await waitFor("locale lookup and bounded retry") { lyrics.ready }
        precondition(LyricsFixture.count("/lookup|cn1001") == 1)
        precondition(LyricsFixture.count("/lookup|us1001") == 1)
        precondition(LyricsFixture.count("/api/v2/search|Locale Song (2026 Version)") == 2)
        precondition(LyricsFixture.count("/api/search/get/web|样本曲 样本艺人") == 1)
        precondition(LyricsFixture.count("/api/search/get/web|样本曲") == 1)
        precondition(!lyrics.line.text.isEmpty)
        position(8)
        precondition(lyrics.ready && lyrics.line.text.isEmpty)
        position(13)
        precondition(!lyrics.line.text.isEmpty)

        position(5)
        _ = load(metadata("Native Fixture", bundle: "com.netease.163music", id: "2002"))
        await waitFor("native timeline") { lyrics.ready }
        precondition(!lyrics.line.text.isEmpty)

        _ = load(metadata("Pending Song"))
        await waitFor("request entering flight") { LyricsFixture.count("/api/v2/search|Pending Song") == 1 }
        lyrics.setTrackHidden(true)
        let active = load(metadata("Success Song"))
        await waitFor("new track result") { lyrics.ready }
        await waitFor("old track cancellation") { LyricsFixture.cancellations == 1 }
        precondition(!lyrics.hiddenForTrack && lyrics.line.text == "Only the new song")
        lyrics.update(track: active, duration: 200, metadata: ["playing": false])
        precondition(lyrics.ready && lyrics.line.text == "Only the new song", "Compatible sparse metadata cleared verified lyrics")
        precondition(!CatalogLyrics.canContinue(track: active, metadata: ["contentItemIdentifier": "Another song"]))
        lyrics.update(track: active, duration: 200, metadata: ["mediaType": "MRMediaRemoteMediaTypeVideo"])
        precondition(!lyrics.ready, "An explicitly non-music update kept the previous music lyrics")

        _ = load(metadata("No Lyrics Fixture"))
        await waitFor("confirmed miss") { !lyrics.canHint }
        precondition(!lyrics.ready)
        lyrics.setPresentation(width: 0, visible: false)
        lyrics.setPresentation(width: 180, visible: true)
        precondition(!lyrics.canHint && LyricsFixture.count("/api/v2/search|No Lyrics Fixture") == 1)

        lyrics.setPresentation(width: 0, visible: false)
        network.invalidateAndCancel()
        print("PASS lyrics discovery, version checks, retry and miss cache, timeline, sparse metadata and song change")
    }

    @MainActor
    private static func waitFor(_ context: String, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        precondition(condition(), "Timed out: \(context)")
    }
}
