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
        var headers = ["Content-Type": "application/json"]
        let body: Any
        switch (url.host, url.path) {
        case ("lrclib.net", "/api/v2/search"):
            if title == "Pending Song" { return }
            if title == "Locale Song (2026 Version)" && attempt == 1 { status = 503 }
            if ["Backoff Fixture", "Throttled Primary"].contains(title) {
                status = 429
                headers["Retry-After"] = "120"
            }
            if title == "Partial Miss" { status = 503 }
            body = []
        case ("lrclib.net", "/api/search"):
            if title == "Locale Song (2026 Version)" && attempt == 1 { status = 503 }
            let artist = value("artist_name")
            if title == "Success Song" || (title == "Unavailable Secondary" && artist == "地区Fixture Artist") {
                body = [["id": 204, "trackName": title, "artistName": artist, "albumName": "Fixture Album",
                         "duration": 200.0, "syncedLyrics": "[00:04]Only the new song\n[00:12]More test text"]]
            } else {
                body = []
            }
        case ("itunes.apple.com", "/lookup"):
            let chinese = value("country") == "cn"
            let id = Int(value("id"))!
            let song: (title: String, artist: String, album: String, duration: Int)
            switch id {
            case 1001:
                song = chinese ? ("样本曲", "样本艺人", "样本专辑", 200000)
                    : ("Locale Song (2026 Version)", "Fixture Artist", "Fixture Album", 200000)
            case 1002:
                song = ("固定曲名", chinese ? "样本艺人Fixture Artist" : "Fixture Artist", "Fixture Album", 200000)
            case 1003:
                song = ("地区专辑样本", "Fixture Artist", chinese ? "样本专辑" : "Fixture Album", 200000)
            case 1004:
                song = ("同名样本", "Fixture Artist", "Fixture Album", 200000)
            case 1005:
                song = ("不同艺人样本", chinese ? "另一位艺人" : "Different Artist", "Fixture Album", 200000)
            case 1006:
                song = ("不同录音样本", chinese ? "样本艺人" : "Fixture Artist", "Fixture Album", chinese ? 201000 : 200000)
            case 1007:
                song = ("错误编号样本", chinese ? "样本艺人" : "Fixture Artist", "Fixture Album", 200000)
            case 1008:
                song = ("字段不足样本", chinese ? "样本艺人" : "Fixture Artist", "Fixture Album", 200000)
            case 1101, 1102, 1103:
                let titles = ["Throttled Primary", "Unavailable Secondary", "Partial Miss"]
                song = (titles[id - 1101], chinese ? "地区Fixture Artist" : "Fixture Artist", "Fixture Album", 200000)
            default:
                preconditionFailure("Unexpected Apple track ID")
            }
            var record: [String: Any] = ["kind": "song", "trackId": id, "trackName": song.title,
                                         "artistName": song.artist, "collectionName": song.album, "trackTimeMillis": song.duration]
            if id == 1007 && chinese { record["trackId"] = 1099 }
            if id == 1008 && chinese { record.removeValue(forKey: "artistName") }
            body = ["results": [record]]
        case ("music.163.com", "/api/search/get/web"):
            if value("s").hasPrefix("Unavailable Secondary") { status = 503 }
            let songs: [[String: Any]]
            switch value("s") {
            case "样本曲":
                songs = [["id": 2001, "name": "样本曲", "artists": [["name": "样本艺人"]],
                          "album": ["name": "样本专辑"], "duration": 200000]]
            case "固定曲名 样本艺人Fixture Artist":
                songs = [["id": 2003, "name": "固定曲名", "artists": [["name": "样本艺人Fixture Artist"]],
                          "album": ["name": "Fixture Album"], "duration": 200000]]
            case "地区专辑样本 Fixture Artist":
                songs = [["id": 2004, "name": "地区专辑样本", "artists": [["name": "Fixture Artist"]],
                          "album": ["name": "Fixture Album"], "duration": 200000]]
            case "Backoff Fixture Fixture Artist":
                songs = [["id": 2005, "name": "Backoff Fixture", "artists": [["name": "Fixture Artist"]],
                          "album": ["name": "Fixture Album"], "duration": 200000]]
            case "Throttled Primary 地区Fixture Artist":
                songs = [["id": 2006, "name": "Throttled Primary", "artists": [["name": "地区Fixture Artist"]],
                          "album": ["name": "Fixture Album"], "duration": 200000]]
            default:
                songs = []
            }
            body = ["code": 200, "result": ["songs": songs]]
        case ("music.163.com", "/api/song/lyric/v1"):
            precondition(["2001", "2002", "2003", "2004", "2005", "2006"].contains(value("id")))
            body = ["code": 200, "lrc": ["lyric": Self.words]]
        default:
            preconditionFailure("Unexpected lyric request: \(url.host ?? "")\(url.path)")
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                       headerFields: headers)!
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

        func appleRecord(_ fields: [String]) -> CatalogLyrics.AppleTrack {
            .init(kind: "song", trackId: 1100, trackName: fields[0], artistName: fields[1],
                  collectionName: fields[2], trackTimeMillis: 200000)
        }
        let american = ["Fixture Song", "Fixture Artist", "Fixture Album"]
        let chinese = ["地区曲名", "地区艺人", "地区专辑"]
        for changedFields in 0..<8 {
            let alternate = american.indices.map { changedFields & (1 << $0) == 0 ? american[$0] : chinese[$0] }
            for (from, to) in [(american, alternate), (alternate, american)] {
                var info = metadata(from[0], id: "1100")
                info["artist"] = from[1]
                info["album"] = from[2]
                let song = CatalogLyrics(track: ArtworkState.Track(info)!, duration: 200, metadata: info)!
                precondition(song.confirmsAppleTrack(appleRecord(from)))
                let localized = song.localized(using: appleRecord(to))
                if changedFields == 0 {
                    precondition(localized == nil)
                } else if let localized {
                    precondition([localized.title, localized.artist, localized.album] == to && localized.appleCatalogID == nil)
                } else {
                    preconditionFailure("Lost an alternate with changed fields \(changedFields)")
                }
            }
        }

        position(5)
        _ = load(metadata("Locale Song (2026 Version)", id: "1001"))
        await waitFor("locale lookup during a temporary primary failure") { lyrics.ready }
        precondition(LyricsFixture.count("/lookup|cn1001") == 1)
        precondition(LyricsFixture.count("/lookup|us1001") == 1)
        precondition(LyricsFixture.count("/api/v2/search|Locale Song (2026 Version)") == 1)
        precondition(LyricsFixture.count("/api/search/get/web|样本曲 样本艺人") == 1)
        precondition(LyricsFixture.count("/api/search/get/web|样本曲") == 1)
        precondition(!lyrics.line.text.isEmpty)
        position(8)
        precondition(lyrics.ready && lyrics.line.text.isEmpty)
        position(13)
        precondition(!lyrics.line.text.isEmpty)

        position(5)
        _ = load(metadata("固定曲名", id: "1002"))
        await waitFor("localized artist with the same title") { lyrics.ready }
        precondition(!lyrics.line.text.isEmpty && LyricsFixture.count("/api/song/lyric/v1|2003") == 1)

        var chineseAlbum = metadata("地区专辑样本", id: "1003")
        chineseAlbum["album"] = "样本专辑"
        _ = load(chineseAlbum)
        await waitFor("US album name with otherwise identical metadata") { lyrics.ready }
        precondition(!lyrics.line.text.isEmpty && LyricsFixture.count("/api/song/lyric/v1|2004") == 1)

        let rejected = [("同名样本", "1004"), ("不同艺人样本", "1005"), ("不同录音样本", "1006"),
                        ("错误编号样本", "1007"), ("字段不足样本", "1008")]
        for (title, id) in rejected {
            _ = load(metadata(title, id: id))
            await waitFor("declined alternate lookup \(id)") { !lyrics.canHint }
            precondition(!lyrics.ready)
            precondition(LyricsFixture.count("/lookup|cn" + id) == 1)
            precondition(LyricsFixture.count("/lookup|us" + id) == (id == "1007" ? 0 : 1))
            precondition(LyricsFixture.count("/api/search|" + title) == 1)
        }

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

        _ = load(metadata("Backoff Fixture"))
        await waitFor("secondary provider while the first is rate limited") { lyrics.ready }
        precondition(LyricsFixture.count("/api/v2/search|Backoff Fixture") == 1)
        precondition(LyricsFixture.count("/api/search|Backoff Fixture") == 0 && !lyrics.line.text.isEmpty)

        func beginIsolatedLookup(_ title: String, id: String) -> CompactLyrics {
            let isolated = CompactLyrics(progress: progress, network: network)
            isolated.setPresentation(width: 180, visible: true)
            let info = metadata(title, id: id)
            isolated.update(track: ArtworkState.Track(info)!, duration: 200, metadata: info)
            return isolated
        }
        let primary = beginIsolatedLookup("Throttled Primary", id: "1101")
        let secondary = beginIsolatedLookup("Unavailable Secondary", id: "1102")
        let partial = beginIsolatedLookup("Partial Miss", id: "1103")
        await waitFor("alternate lookup while a provider is unavailable") { primary.ready && secondary.ready }
        precondition(!primary.line.text.isEmpty && !secondary.line.text.isEmpty)
        precondition(LyricsFixture.count("/api/v2/search|Throttled Primary") == 1)
        precondition(LyricsFixture.count("/api/search|Throttled Primary") == 0)
        precondition(LyricsFixture.count("/api/search/get/web|Unavailable Secondary Fixture Artist") == 1)
        precondition(LyricsFixture.count("/api/search/get/web|Unavailable Secondary 地区Fixture Artist") == 0)
        await waitFor("an empty line response does not mask a temporary word lookup failure") {
            LyricsFixture.count("/api/search|Partial Miss") == 2
        }
        precondition(LyricsFixture.count("/api/search/get/web|Partial Miss") == 2)
        precondition(!partial.ready && partial.canHint, "A partial provider failure became a cached no-lyrics result")
        for isolated in [primary, secondary, partial] { isolated.setPresentation(width: 0, visible: false) }

        lyrics.setPresentation(width: 0, visible: false)
        network.invalidateAndCancel()
        print("PASS lyric lookup, 16 locale field cases, version checks, rate limit and cache, timeline and song change")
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
