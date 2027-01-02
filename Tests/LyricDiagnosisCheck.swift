import AppKit
import Combine
import SQLite3
import SwiftUI

// Substitute the two audio boundaries only. No sound capture or device observer
// is started while the real MediaService reads the temporary Perl fixture.
final class AudioSpectrum {
    private(set) var source: SpectrumSource?
    func update(source: SpectrumSource?, playing: Bool) { self.source = source }
    func stop() {}
}
final class OutputVolume {
    func start() {}
    func stop() {}
}
final class AudioOutputStripView: NSView {}

private final class DiagnosisLyrics: URLProtocol {
    static let words = "[00:04]First fixture phrase\n[00:07]\n[00:12]Second fixture phrase"
    static let lock = NSLock()
    private static var counts: [String: Int] = [:]
    static func count(_ key: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return counts[key, default: 0]
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ key: String) -> String { items.first { $0.name == key }?.value ?? "" }
        let title = value("track_name")
        let key = url.path + "|" + title + value("s") + value("id")
        Self.lock.lock()
        Self.counts[key, default: 0] += 1
        let count = Self.counts[key]!
        Self.lock.unlock()

        var malformed = false
        let body: Any
        switch (url.host, url.path) {
        case ("lrclib.net", "/api/v2/search"):
            malformed = title == "Malformed Word" && count == 1
            body = []
        case ("lrclib.net", "/api/search"):
            if title == "Timeout Fixture" && count == 1 {
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                return
            }
            let transient = ["Malformed Word", "Expiring Miss", "Timeout Fixture"]
            let usable = title == "Clock Fixture" || (transient.contains(title) && count > 1)
            let instrumental = title == "Instrumental Fixture"
            let plain = title == "Plain Fixture"
            body = usable || instrumental || plain
                ? [["id": 2501, "trackName": title, "artistName": "Fixture Artist", "albumName": "Fixture Album",
                    "duration": 200.0, "instrumental": instrumental, "syncedLyrics": plain ? "No timing" : Self.words]]
                : []
        case ("music.163.com", "/api/search/get/web"):
            let songs: [[String: Any]] = value("s") == "Malformed NetEase Fixture Artist"
                ? [["id": 2502, "name": "Malformed NetEase", "artists": [["name": "Fixture Artist"]],
                    "album": ["name": "Fixture Album"], "duration": 200000]] : []
            body = ["code": 200, "result": ["songs": songs]]
        case ("music.163.com", "/api/song/lyric/v1"):
            precondition(value("id") == "2502")
            malformed = count == 1
            body = ["code": 200, "lrc": ["lyric": Self.words]]
        case ("music.163.com", "/api/song/lyric"):
            body = ["code": 200, "nolyric": true]
        default:
            preconditionFailure("Unexpected fixture URL")
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let contents = malformed ? Data("{".utf8) : try! JSONSerialization.data(withJSONObject: body)
        client?.urlProtocol(self, didLoad: contents)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
private final class OutOfOrderLyrics {
    private var attempts: [String: Int] = [:]
    private var held: [String: CheckedContinuation<Void, Never>] = [:]
    private(set) var deliveredLate = 0

    func isHeld(_ title: String) -> Bool { held[title] != nil }
    func release(_ title: String) { held.removeValue(forKey: title)?.resume() }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        if url.host == "music.163.com" {
            precondition(url.path == "/api/search/get/web")
            return (Data(#"{"code":200,"result":{"songs":[]}}"#.utf8), response)
        }
        precondition(url.host == "lrclib.net")
        if url.path == "/api/v2/search" { return (Data("[]".utf8), response) }
        precondition(url.path == "/api/search")
        let title = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            .first { $0.name == "track_name" }!.value!
        attempts[title, default: 0] += 1
        let attempt = attempts[title]!
        let old = attempt == 1
        if old {
            // Intentional: simulate a transport completing even after Task cancellation.
            await withCheckedContinuation { held[title] = $0 }
            deliveredLate += 1
        }
        let line = old ? "Old \(title)" : "New \(title)"
        let data = try JSONSerialization.data(withJSONObject: [
            ["id": 2503, "trackName": title, "artistName": "Fixture Artist", "albumName": "Fixture Album",
             "duration": 200, "syncedLyrics": "[00:04]\(line)\n[00:12]\(line)"]
        ])
        return (data, response)
    }
}

private final class FixtureDefaults: UserDefaults {
    private var values: [String: Any] = [:]
    override func object(forKey defaultName: String) -> Any? { values[defaultName] }
    override func set(_ value: Any?, forKey defaultName: String) { values[defaultName] = value }
    override func set(_ value: Bool, forKey defaultName: String) { values[defaultName] = value }
}

@main enum LyricDiagnosisCheck {
    private static func metadata(_ title: String) -> [String: Any] {
        ["title": title, "artist": "Fixture Artist", "album": "Fixture Album", "bundleIdentifier": "com.apple.Music",
         "contentItemIdentifier": title, "mediaType": "MRMediaRemoteMediaTypeMusic", "durationMicros": 200_000_000,
         "playing": false]
    }

    @MainActor static func main() async {
        if CommandLine.arguments.contains("--process-fixture") {
            FileHandle.standardOutput.write(Data("ready\n".utf8))
            try? await Task.sleep(for: .seconds(8))
            return
        }
        // Register the fixture as an AppKit process for the source-liveness checks.
        // Native lyric layer rendering does not initialize NSApplication by itself.
        _ = NSApplication.shared
        await fixtureProcessChecks()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DiagnosisLyrics.self]
        let network = URLSession(configuration: config)
        defer { network.invalidateAndCancel() }
        let listener = MediaService()
        listener.start()
        precondition(listener.error == "无法连接系统正在播放" && !listener.available)
        let root = ProcessInfo.processInfo.environment["NOTCH_DIAGNOSIS_FIXTURE"]!
        try! FileManager.default.createSymbolicLink(atPath: root + "/fixture-perl", withDestinationPath: "/usr/bin/perl")
        await waitFor("listener disconnect after invalid frames") { listener.error == "音乐连接已断开，请从菜单重新连接" }
        precondition(!listener.available, "Malformed or incomplete messages started a media session")
        await waitFor("restarted listener and split JSON frame") { listener.title == "Fixture recovered" }
        precondition(listener.available && !listener.sessionActive && listener.error == nil)
        listener.stop()
        print("PASS A2 missing executable, malformed message, disconnect, split-frame recovery and shutdown")

        let service = MediaService()
        service.lyrics = CompactLyrics(progress: service.progress, network: network)
        service.lyrics.setPresentation(width: 180, visible: true)
        var frame = metadata("Clock Fixture")
        frame["elapsedTimeMicros"] = 13_000_000
        service.apply(frame)
        await waitFor("fixture lyrics ready") { service.lyrics.ready && !service.lyrics.line.text.isEmpty }
        let before = service.lyrics.line
        service.lyrics.setTrackHidden(true)
        frame.removeValue(forKey: "elapsedTimeMicros")
        frame.removeValue(forKey: "durationMicros")
        frame.removeValue(forKey: "playing")
        service.apply(frame)
        precondition(service.progress.position(at: Date()) == 13 && service.duration == 200 && service.lyrics.line == before
                     && service.lyrics.hiddenForTrack,
                     "A same-recording frame without elapsed time reset the displayed lyric")
        service.lyrics.setTrackHidden(false)
        precondition(!service.lyrics.hiddenForTrack)
        frame["elapsedTimeMicros"] = 0
        service.apply(frame)
        precondition(service.progress.position(at: Date()) == 0 && service.lyrics.ready && service.lyrics.line.text.isEmpty)
        let blankImage = render(service.lyrics, lightText: true)
        frame["elapsedTimeMicros"] = 5_000_000
        service.apply(frame)
        precondition(!service.lyrics.line.text.isEmpty && render(service.lyrics, lightText: true) != blankImage)
        precondition(render(service.lyrics, lightText: false) != render(service.lyrics, lightText: true))
        frame["elapsedTimeMicros"] = 8_000_000
        service.apply(frame)
        precondition(service.lyrics.ready && service.lyrics.line.text.isEmpty)
        frame["elapsedTimeMicros"] = 13_000_000
        service.apply(frame)
        precondition(service.lyrics.line == before)
        frame["playing"] = true
        frame["playbackRate"] = 1.5
        service.apply(frame)
        let runningBefore = service.progress.position()
        frame.removeValue(forKey: "elapsedTimeMicros")
        frame.removeValue(forKey: "playing")
        frame.removeValue(forKey: "playbackRate")
        service.apply(frame)
        precondition(service.playing && service.progress.position() >= runningBefore)
        try? await Task.sleep(for: .milliseconds(120))
        precondition(service.progress.position() - runningBefore > 0.12 && service.lyrics.line == before)
        frame["playing"] = false
        frame["elapsedTimeMicros"] = 90_000_000
        service.apply(frame)
        precondition(service.lyrics.ready && service.lyrics.line.text.isEmpty)
        let next = metadata("Next Track")
        var missingClock = next
        missingClock.removeValue(forKey: "durationMicros")
        service.lyrics.setTrackHidden(true)
        service.apply(missingClock)
        precondition(service.progress.position(at: Date()) == 0 && service.duration == 0
                     && !service.lyrics.ready && !service.lyrics.hiddenForTrack)
        print("PASS B5/C1/C3/C4 real media frame: sparse pause, explicit zero, seek, blank interval, new track, offscreen text")
        let excluded: [String: Any] = ["title": "Fixture project", "playing": true, "bundleIdentifier": "com.apple.logic10"]
        let idle = MediaService()
        idle.apply(excluded)
        idle.apply(["title": "Fixture project", "playing": true])
        precondition(!idle.available, "An excluded or unidentified project opened the player")

        // The real playback service uses the process's liveness for session retention.
        // Reuse the current fixture process identity and the stubbed spectrum.
        let helperPID: Int32 = 107
        let player = MediaService(bundleForProcess: { $0 == helperPID ? "com.openai.codex.helper" : nil })
        player.lyrics = CompactLyrics(progress: player.progress, network: network)
        player.lyrics.setPresentation(width: 180, visible: true)
        var accepted = metadata("Clock Fixture")
        accepted["processIdentifier"] = ProcessInfo.processInfo.processIdentifier
        accepted["playing"] = true
        accepted["elapsedTimeMicros"] = 13_000_000
        player.apply(accepted)
        await waitFor("player has active lyrics") { player.lyrics.ready && !player.lyrics.line.text.isEmpty }
        player.apply(excluded)
        player.apply(["playing": false])
        precondition(player.title == accepted["title"] as? String && player.playing && player.lyrics.ready)
        player.apply(accepted)
        precondition(player.playing && player.lyrics.ready)
        let codex = "com.openai.codex"
        let codexFrame: [String: Any] = ["title": "Fixture task", "playing": true, "bundleIdentifier": codex]
        let codexHelper: [String: Any] = ["title": "Fixture task", "playing": true, "parentApplicationBundleIdentifier": codex]
        let directHelper: [String: Any] = ["title": "Fixture task", "playing": true, "bundleIdentifier": "com.openai.codex.helper"]
        let pidOnlyHelper: [String: Any] = ["title": "Fixture task", "playing": true, "processIdentifier": helperPID]
        let musicSpectrum = player.spectrum.source
        for blocked in [codexFrame, codexHelper, directHelper, pidOnlyHelper] {
            let cold = MediaService(bundleForProcess: { $0 == helperPID ? "com.openai.codex.helper" : nil })
            cold.apply(blocked)
            cold.apply(["title": "Unattributed task", "playing": true])
            precondition(!cold.available && !cold.sessionActive && !cold.canControlPlayback,
                         "Codex and following anonymous frames must not start playback")
            let previousArtwork = player.artworkGeneration
            let previousPosition = player.progress.position()
            let previousLine = player.lyrics.line
            player.apply(blocked)
            player.apply(["title": "Unattributed task", "playing": true, "elapsedTimeMicros": 0])
            precondition(player.title == accepted["title"] as? String && player.playing && player.lyrics.ready && !player.canControlPlayback,
                         "Codex must not replace an established player")
            precondition(player.artworkGeneration == previousArtwork && player.progress.position() >= previousPosition
                         && player.spectrum.source == musicSpectrum && player.lyrics.line == previousLine)
            player.apply(accepted)
            precondition(player.canControlPlayback)
        }
        for paused in [false, nil] as [Bool?] {
            var foreign = metadata("Paused elsewhere")
            foreign["bundleIdentifier"] = "com.spotify.client"
            foreign["playing"] = paused
            player.apply(foreign)
            precondition(player.title == accepted["title"] as? String && player.playing && player.lyrics.ready && !player.canControlPlayback,
                         "A paused or incomplete foreign frame must not replace a live session")
        }
        var pausedMusic = accepted
        pausedMusic["playing"] = false
        player.apply(pausedMusic)
        precondition(player.canControlPlayback && !player.playing && player.sessionActive && player.lyrics.ready)
        player.apply(accepted)
        precondition(player.canControlPlayback && player.playing && player.sessionActive)

        let safariPID = ProcessInfo.processInfo.processIdentifier
        var safari: [String: Any] = ["title": "Browser track", "playing": true, "parentApplicationBundleIdentifier": "com.apple.Safari",
                                   "bundleIdentifier": "com.apple.WebKit.GPU", "processIdentifier": safariPID]
        player.apply(safari)
        let browserSpectrum = SpectrumSource.reportedProcess(owner: "com.apple.Safari", bundle: "com.apple.WebKit.GPU", pid: safariPID)
        precondition(player.title == "Browser track" && player.playing && player.canControlPlayback && player.spectrum.source == browserSpectrum)
        safari.removeValue(forKey: "parentApplicationBundleIdentifier")
        safari["playing"] = false
        player.apply(safari)
        precondition(!player.playing && player.canControlPlayback && player.spectrum.source == browserSpectrum)

        player.apply(codexFrame)
        player.reconnect()
        precondition(!player.canControlPlayback, "Reconnecting must not release an outstanding control block")
        player.stop()
        player.apply(["title": "Anonymous after reconnect", "playing": true])
        precondition(player.title == "Browser track" && !player.canControlPlayback)
        var spotify = metadata("Spotify starts")
        spotify["bundleIdentifier"] = "com.spotify.client"
        spotify["playing"] = true
        spotify["processIdentifier"] = safariPID
        player.apply(spotify)
        precondition(player.title == "Spotify starts" && player.playing && player.canControlPlayback)
        print("PASS live source arbitration and command protection through Codex, stale frames, Safari helpers and reconnect")

        var fakeNow = Date()
        let clock = PlaybackProgress()
        clock.update(elapsed: 13, timestamp: fakeNow, rate: 0, duration: 200, playing: false, available: true)
        await checkNativeNetEaseFallback(progress: clock)
        func isolated(_ title: String, shown: Bool = true) -> CompactLyrics {
            let result = CompactLyrics(progress: clock, network: network, now: { fakeNow })
            result.setPresentation(width: 180, visible: shown, lookupVisible: shown)
            result.update(track: ArtworkState.Track(metadata(title)), duration: 200, metadata: metadata(title))
            return result
        }

        let malformedWord = isolated("Malformed Word")
        let malformedNetEase = isolated("Malformed NetEase")
        await waitFor("both malformed paths exhausted") {
            DiagnosisLyrics.count("/api/search/get/web|Malformed Word") == 1
                && DiagnosisLyrics.count("/api/song/lyric|2502") == 1
        }
        try? await Task.sleep(for: .milliseconds(100))
        precondition(malformedWord.canHint && malformedNetEase.canHint && !malformedWord.ready && !malformedNetEase.ready,
                     "Malformed data was cached as verified no lyrics")
        fakeNow = fakeNow.addingTimeInterval(31)
        for pair in [("Malformed Word", malformedWord), ("Malformed NetEase", malformedNetEase)] {
            let info = metadata(pair.0)
            pair.1.update(track: ArtworkState.Track(info), duration: 200, metadata: info)
        }
        await waitFor("malformed providers recover after cooldown") { malformedWord.ready && malformedNetEase.ready }
        precondition(!malformedWord.line.text.isEmpty && !malformedNetEase.line.text.isEmpty)
        let timeout = CompactLyrics(progress: clock, network: network)
        let timeoutInfo = metadata("Timeout Fixture")
        timeout.setPresentation(width: 180, visible: true)
        timeout.update(track: ArtworkState.Track(timeoutInfo), duration: 200, metadata: timeoutInfo)
        await waitFor("bounded network timeout retry") { timeout.ready }
        precondition(DiagnosisLyrics.count("/api/search|Timeout Fixture") == 2)

        let miss = isolated("Expiring Miss")
        await waitFor("confirmed miss is cached") { !miss.canHint }
        fakeNow = fakeNow.addingTimeInterval(599)
        miss.setPresentation(width: 0, visible: false)
        miss.setPresentation(width: 180, visible: true)
        precondition(DiagnosisLyrics.count("/api/search|Expiring Miss") == 1 && !miss.ready)
        fakeNow = fakeNow.addingTimeInterval(1)
        let missInfo = metadata("Expiring Miss")
        miss.update(track: ArtworkState.Track(missInfo), duration: 200, metadata: missInfo)
        await waitFor("expired negative cache recovers on the next event") { miss.ready }
        precondition(DiagnosisLyrics.count("/api/search|Expiring Miss") == 2)
        print("PASS B9/B11 invalid responses, timeout retry, 30 second cooldown, 600 second miss expiry")

        let plain = isolated("Plain Fixture")
        let instrumental = isolated("Instrumental Fixture")
        await waitFor("non-synchronized and instrumental results") { !plain.canHint && !instrumental.canHint }
        precondition(!plain.ready && !instrumental.ready)
        print("PASS B8 explicit instrumental and metadata with no timing")

        let transport = OutOfOrderLyrics()
        let race = CompactLyrics(progress: clock, now: { fakeNow }, requestData: transport.data(for:))
        race.setPresentation(width: 180, visible: true)
        let raceA = metadata("Race A")
        race.update(track: ArtworkState.Track(raceA), duration: 200, metadata: raceA)
        await waitFor("first A request in flight") { transport.isHeld("Race A") }
        let raceB = metadata("Race B")
        race.update(track: ArtworkState.Track(raceB), duration: 200, metadata: raceB)
        await waitFor("B request in flight") { transport.isHeld("Race B") }
        race.update(track: ArtworkState.Track(raceA), duration: 200, metadata: raceA)
        await waitFor("new A loads before the old responses") { race.line.text == "New Race A" }
        transport.release("Race B")
        transport.release("Race A")
        await waitFor("both old responses actually returned") { transport.deliveredLate == 2 }
        try? await Task.sleep(for: .milliseconds(50))
        precondition(race.line.text == "New Race A", "A stale response overwrote the current lyric")
        let widthTrack = metadata("Width Fixture")
        race.update(track: ArtworkState.Track(widthTrack), duration: 200, metadata: widthTrack)
        await waitFor("pending request before zero width") { transport.isHeld("Width Fixture") }
        race.setPresentation(width: 0, visible: false)
        precondition(!race.ready)
        race.setPresentation(width: 180, visible: true)
        await waitFor("renewed room starts a fresh lookup") { race.line.text == "New Width Fixture" }
        transport.release("Width Fixture")
        await waitFor("zero-width request actually returned late") { transport.deliveredLate == 3 }
        try? await Task.sleep(for: .milliseconds(50))
        precondition(race.line.text == "New Width Fixture")
        let closed = isolated("Closed Fixture", shown: false)
        precondition(DiagnosisLyrics.count("/api/v2/search|Closed Fixture") == 0 && !closed.ready)
        closed.setPresentation(width: 180, visible: true)
        await waitFor("closing the full panel permits a lookup") { !closed.canHint }
        print("PASS B2/B10 expanded lookup suppression, rapid A-B-A late replies, zero-width cancellation and recovery")

        modelAndGeometryChecks()
        providerAndTimingChecks()
        try! netEaseChecks()
        service.stop()
    }

    @MainActor private static func fixtureProcessChecks() async {
        for _ in 0..<2 {
            let process = Process()
            process.executableURL = Bundle.main.executableURL!
            process.arguments = ["--process-fixture"]
            let pipe = Pipe()
            process.standardOutput = pipe
            precondition(!process.isRunning)
            try! process.run()
            precondition(String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self) == "ready\n")
            precondition(process.isRunning)
            process.terminate()
            await waitFor("isolated application process exits") { !process.isRunning }
            precondition(process.terminationReason == .uncaughtSignal)
        }
        print("PASS A1 isolated application absent, launched, terminated and launched again")
    }

    @MainActor private static func render(_ lyrics: CompactLyrics, lightText: Bool) -> Data {
        let frame = CGRect(x: 0, y: 0, width: 180, height: 20)
        let view = CompactLyricLine.LineView(frame: frame)
        view.configure(usesLightText: lightText, reduceMotion: false)
        view.observe(lyrics)
        view.layer?.frame = frame
        view.layout()
        let canvas = CGContext(data: nil, width: Int(frame.width), height: Int(frame.height),
                               bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        view.layer!.render(in: canvas)
        return Data(bytes: canvas.data!, count: canvas.bytesPerRow * canvas.height)
    }

    @MainActor private static func modelAndGeometryChecks() {
        let model = NookModel()
        let narrow = NotchLayout(reservedTop: 32, menuBarInset: 32, notchGap: 174, screenWidth: 1050)
        let wide = NotchLayout(reservedTop: 32, menuBarInset: 32, notchGap: 174, screenWidth: 1512)
        let defaults = FixtureDefaults(suiteName: "test.notchplayer.lyrics-diagnosis")!
        let setting = CompactLyricsSettings(defaults: defaults)
        precondition(setting.isEnabled)
        setting.isEnabled = false
        precondition(!CompactLyricsSettings(defaults: defaults).isEnabled)
        model.layout = wide
        model.setLyrics(wanted: setting.isEnabled, ready: true)
        precondition(!model.showsLyrics)
        setting.isEnabled = true
        model.setLyrics(wanted: setting.isEnabled, ready: true)
        precondition(model.showsLyrics && wide.lyricWidth == 180)
        model.layout = narrow
        precondition(!model.showsLyrics && narrow.lyricWidth == 0)
        model.layout = wide
        precondition(model.showsLyrics)

        var swipe = PanelSwipe(allowsCollapse: false)
        for natural in [true, false] {
            let right = PanelSwipe.lyricDeltaX(natural ? 60 : -60, invertedFromDevice: natural)
            let left = PanelSwipe.lyricDeltaX(natural ? -60 : 60, invertedFromDevice: natural)
            _ = swipe.scroll(phase: .began, delta: CGSize(width: left, height: 0), startingIn: .target)
            precondition(swipe.scroll(phase: .ended, delta: .zero, startingIn: .target) == .negative)
            _ = swipe.scroll(phase: .began, delta: CGSize(width: right, height: 0), startingIn: .target)
            precondition(swipe.scroll(phase: .ended, delta: .zero, startingIn: .target) == .positive)
            _ = swipe.scroll(phase: .began, delta: CGSize(width: right, height: 0), startingIn: .outside)
            precondition(swipe.scroll(phase: .ended, delta: .zero, startingIn: .target) == .settle)
            _ = swipe.scroll(phase: .began, delta: CGSize(width: left, height: 0), startingIn: .target)
            precondition(swipe.scroll(phase: .cancelled, delta: .zero, startingIn: .target) == .settle)
        }
        model.musicVisible = true
        model.acceptsInteraction = true
        model.open()
        precondition(model.expanded)
        model.close(force: true)
        precondition(!model.expanded && model.showsLyrics)

        for screen in [CGRect(x: 0, y: 0, width: 1512, height: 982), CGRect(x: -1512, y: 145, width: 1512, height: 982)] {
            let panel = NotchLayout.panelFrame(on: screen, layout: wide)
            precondition(panel.midX == screen.midX && panel.maxY == screen.maxY)
            for expanded in [false, true] {
                let hitRect = wide.interactionRect(in: panel, expanded: expanded, hovering: true, lyrics: true)
                precondition(panel.contains(hitRect) && hitRect.maxY == screen.maxY)
            }
        }
        precondition(GlassMotion.compactReveal(progress: 0) == 1 && GlassMotion.compactReveal(progress: 1) == 0)
        precondition(GlassMotion.contentReveal(progress: 0) == 0 && GlassMotion.contentReveal(progress: 1) == 1)
        print("PASS A4/B1/B2/C4 simulated screens, view readiness, width, settings, gestures and panel state")
    }

    private static func providerAndTimingChecks() {
        var info = metadata("Spotify Fixture")
        info["bundleIdentifier"] = "com.spotify.client"
        info["mediaType"] = "kMRMediaRemoteNowPlayingInfoTypeAudio"
        info["contentItemIdentifier"] = "spotify:episode:fixture"
        func supported(_ snapshot: [String: Any]) -> Bool {
            guard let track = ArtworkState.Track(snapshot) else { return false }
            return CatalogLyrics(track: track, duration: 200, metadata: snapshot) != nil
        }
        precondition(!supported(info))
        info["contentItemIdentifier"] = "spotify:track:fixture"
        precondition(supported(info))
        var browser = info
        browser["bundleIdentifier"] = "test.fixture.browser"
        precondition(!supported(browser))
        var missingArtist = metadata("Missing Artist")
        missingArtist.removeValue(forKey: "artist")
        precondition(!supported(missingArtist) && supported(metadata("Missing Artist")))
        var state = ArtworkState()
        state.receive(info, now: 0)
        let verified = state.track!
        state.receive(["playing": false], now: 1)
        precondition(state.track == verified && CatalogLyrics.canContinue(track: verified, metadata: ["playing": false]))
        state.receive(["contentItemIdentifier": "spotify:track:other"], now: 2)
        precondition(state.track == nil)
        state.receive(info, now: 3)
        precondition(state.track == verified)
        print("PASS B3/B5 supported Spotify track, non-music filter, missing metadata and contradictory identity")

        let timestamp = Date(timeIntervalSince1970: 1_000)
        let progress = PlaybackProgress()
        progress.update(elapsed: 5, timestamp: timestamp, rate: 2, duration: 20, playing: true, available: true)
        precondition(progress.position(at: timestamp.addingTimeInterval(3)) == 11)
        precondition(progress.timeUntilPosition(13, at: timestamp.addingTimeInterval(3)) == 1)
        progress.update(elapsed: 11, timestamp: timestamp, rate: 2, duration: 20, playing: false, available: true)
        precondition(progress.position(at: timestamp.addingTimeInterval(50)) == 11)
        precondition(progress.timeUntilPosition(13, at: timestamp) == nil)

        let plain = LyricCue.parse("[00:04]Hello world\n[00:12]Next")
        let words = LyricWordTiming.yrc("[4000,1800](4000,600,0)Hello (4600,1200,0)world\n[12000,1500](12000,1500,0)Next",
                                        duration: 200)
        let parts = [LyricPhrase(text: "Hello"), LyricPhrase(text: "world")]
        let combined = LyricWordTiming.overlay(words, on: plain)
        precondition(LyricWordTiming.fragmentStarts(for: combined[0], phrases: parts, before: 12) == [4, 4.6])
        precondition(LyricWordTiming.fragmentStarts(for: combined[0], phrases: parts, before: 4.4) == nil)
        precondition(LyricWordTiming.overlay([], on: plain) == plain)
        print("PASS C2/C3 word timing, bounded fallback, 2× playback and paused clock")
    }

    private static func netEaseChecks() throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NOTCH_DIAGNOSIS_FIXTURE"]!)
        let database = root.appendingPathComponent("catalog.sqlite")
        var db: OpaquePointer?
        precondition(sqlite3_open(database.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        precondition(sqlite3_exec(db, "CREATE TABLE dbTrack(jsonStr TEXT); CREATE TABLE historyTracks(jsonStr TEXT, playtime INTEGER);",
                                 nil, nil, nil) == SQLITE_OK)
        for (id, title, album, artists) in [(301, "Editions", "Original", ["Lead"]), (302, "Editions", "Remaster", ["Lead"]),
                                            (303, "Collaboration", "Album", ["Lead", "Guest"]),
                                            (304, "Collaboration", "Other Album", ["Lead", "Another"]),
                                            (305, "Invalid ID", "Album", ["Lead"])] {
            let record: [String: Any] = ["name": title, "id": id == 305 ? "invalid" as Any : id,
                                         "duration": 200_000, "artists": artists.map { ["name": $0] }, "album": ["name": album]]
            let data = String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self)
            var statement: OpaquePointer?
            precondition(sqlite3_prepare_v2(db, "INSERT INTO dbTrack VALUES (?)", -1, &statement, nil) == SQLITE_OK)
            precondition(sqlite3_bind_text(statement, 1, data, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK)
            precondition(sqlite3_step(statement) == SQLITE_DONE)
            sqlite3_finalize(statement)
        }
        func resolve(_ title: String, album: String, artist: String = "Lead", id: String? = nil,
                     duration: Double = 200, dbURL: URL = database) -> String? {
            var info: [String: Any] = ["title": title, "album": album, "artist": artist,
                                       "bundleIdentifier": ArtworkState.Track.netEaseSource]
            info["uniqueIdentifier"] = id
            return HighResolutionArtwork.netEaseTrackID(track: ArtworkState.Track(info)!, duration: duration, database: dbURL)
        }
        precondition(resolve("Nothing", album: "", id: "900") == "900")
        precondition(resolve("Editions", album: "") == nil && resolve("Editions", album: "Remaster") == "302")
        precondition(resolve("Collaboration", album: "Album") == "303")
        precondition(resolve("Collaboration", album: "Album", artist: "Lead/Guest") == "303")
        precondition(resolve("Collaboration", album: "Wrong") == nil && resolve("Collaboration", album: "Album", duration: 180) == nil)
        precondition(resolve("Invalid ID", album: "Album") == nil)
        precondition(resolve("Editions", album: "Original", dbURL: root.appendingPathComponent("missing.sqlite")) == nil)
        print("PASS B4 isolated SQLite invalid, missing, ambiguous and matched NetEase IDs")
    }

    @MainActor private static func checkNativeNetEaseFallback(progress: PlaybackProgress) async {
        var searched: [String] = []
        var fetched: [String] = []
        let lyrics = CompactLyrics(progress: progress, resolveNativeID: { $0.track.providerTrackID }) { request in
            let url = request.url!
            precondition(url.host == "music.163.com")
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            let body: [String: Any]
            switch url.path {
            case "/api/search/get/web":
                let query = items.first { $0.name == "s" }!.value!
                precondition(!query.contains("Fixture Album"), "Album must stay on device for a native search")
                searched.append(query)
                let title = String(query.dropLast(" Fixture Artist".count))
                func candidate(_ id: Int, album: String = "Fixture Album", artist: String = "Fixture Artist",
                               length: Int = 200024) -> [String: Any] {
                    ["id": id, "name": title, "artists": [["name": artist]], "album": ["name": album], "duration": length]
                }
                var candidates = [candidate(3101), candidate(3103, album: "Other Album"),
                                  candidate(3104, artist: "Other Artist"), candidate(3105, length: 200600)]
                switch title {
                case "Matching Fixture": candidates += [candidate(3106), candidate(3107)]
                case "Ambiguous Fixture": candidates += [candidate(3106), candidate(3108)]
                case "Missing Timeline Fixture": candidates += [candidate(3106), candidate(3109)]
                case "Over Budget Fixture": candidates += [candidate(3106), candidate(3107), candidate(3108)]
                default: break
                }
                body = ["code": 200, "result": ["songs": candidates]]
            case "/api/song/lyric/v1":
                let id = items.first { $0.name == "id" }!.value!
                precondition(["3101", "3102", "3106", "3107", "3108", "3109"].contains(id))
                fetched.append(id)
                if id == "3109" {
                    body = ["code": 200, "nolyric": true]
                } else {
                    let timeline = id == "3108" ? DiagnosisLyrics.words.replacingOccurrences(of: "[00:12]", with: "[00:11]")
                                               : DiagnosisLyrics.words
                    body = ["code": 200, "lrc": ["lyric": timeline]]
                }
            case "/api/song/lyric":
                precondition(items.first { $0.name == "id" }?.value == "3109")
                body = ["code": 200, "nolyric": true]
            default:
                preconditionFailure("Unexpected native fallback request")
            }
            return (try JSONSerialization.data(withJSONObject: body),
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        func use(_ title: String, id: String? = nil) {
            var frame = metadata(title)
            frame["bundleIdentifier"] = ArtworkState.Track.netEaseSource
            frame["uniqueIdentifier"] = id
            lyrics.update(track: ArtworkState.Track(frame), duration: 200, metadata: frame)
        }
        lyrics.setPresentation(width: 180, visible: true)
        use("Native Fixture")
        await waitFor("native fallback displays verified timed lyrics") { lyrics.ready && !lyrics.line.text.isEmpty }
        precondition(searched == ["Native Fixture Fixture Artist"] && fetched == ["3101"])
        use("Matching Fixture")
        await waitFor("three matching IDs agree on text and timing") { lyrics.ready && !lyrics.line.text.isEmpty }
        precondition(fetched.suffix(3) == ["3101", "3106", "3107"])
        use("Ambiguous Fixture")
        await waitFor("native fallback rejects conflicting IDs") { !lyrics.canHint }
        precondition(!lyrics.ready && fetched.suffix(3) == ["3101", "3106", "3108"])
        use("Missing Timeline Fixture")
        await waitFor("a missing timeline does not establish agreement") { !lyrics.canHint }
        precondition(!lyrics.ready && fetched.suffix(3) == ["3101", "3106", "3109"])
        let verificationCount = fetched.count
        use("Over Budget Fixture")
        await waitFor("four candidates are outside the request budget") { !lyrics.canHint }
        precondition(!lyrics.ready && fetched.count == verificationCount)
        use("Direct Fixture", id: "3102")
        await waitFor("trusted native ID still uses the direct path") { lyrics.ready && !lyrics.line.text.isEmpty }
        precondition(searched.count == 5 && fetched.count == verificationCount + 1 && fetched.last == "3102")
        print("PASS NetEase native fallback: unique match, three agreeing IDs, conflicts, missing timeline, request cap and direct IDs")
    }

    @MainActor private static func waitFor(_ context: String, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(4)
        while !condition() && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        precondition(condition(), "Timed out: \(context)")
    }
}
