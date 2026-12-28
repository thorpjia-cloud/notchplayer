import AppKit

private final class FixtureClock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

@main enum LyricHealthCheck {
    @MainActor static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try stateAndJournal(directory.appendingPathComponent("state"))
        try await recoveryWithoutMediaEvents(directory.appendingPathComponent("pipeline"))
        try await catalogExclusionsAndRateLimit(directory.appendingPathComponent("catalog"))
        print("PASS timed lyric monitoring, held-off recovery, misclassification guards, restart, rotation and trial expiry")
    }

    @MainActor private static func stateAndJournal(_ directory: URL) throws {
        let start = ISO8601DateFormatter().date(from: "2026-12-27T16:00:00Z")!
        let trial = DateInterval(start: start, duration: 100_000)
        let clock = FixtureClock(start.addingTimeInterval(4))
        let journal = LyricHealthJournal(directory: directory, version: "fixture", trial: trial, now: { clock.now })
        let monitor = LyricHealthMonitor(trial: trial, journal: journal)
        let id = UUID()

        func step(_ seconds: TimeInterval, track: UUID = id, eligible: Bool = true,
                  lookup: LyricHealthMonitor.Lookup = .waiting, ready: Bool = false, text: Bool = false,
                  expected: Bool = false, reference: Bool = false, matches: Bool = true,
                  stale: Bool = false, allowed: TimeInterval = 0) -> LyricHealthMonitor.Decision {
            journal.flush()
            clock.now = start.addingTimeInterval(seconds)
            return monitor.evaluate(.init(track: track, eligible: eligible, position: seconds, lookup: lookup, ready: ready,
                                          showingText: text, expectsText: expected, hasReference: reference,
                                          matchesTimeline: matches, stale: stale, nextCueCheck: nil,
                                          recoveryAllowedAt: start.addingTimeInterval(allowed)), at: clock.now)
        }

        precondition(step(-1).recovery == nil)
        precondition(step(1).wake == start.addingTimeInterval(31))
        precondition(step(30).recovery == nil)
        let limited = step(31, allowed: 60)
        precondition(limited.recovery == nil && limited.wake == start.addingTimeInterval(60))
        precondition(step(59, allowed: 60).recovery == nil)
        precondition(step(60, allowed: 60).recovery == .retryLookup)
        precondition(step(61, lookup: .requesting).recovery == nil)
        precondition(step(62, lookup: .loaded, ready: true, text: true, expected: true, reference: true).recovery == nil)
        precondition(step(63, expected: false, reference: true).recovery == nil)
        precondition(step(66, expected: true, reference: true).recovery == nil)
        precondition(step(67, expected: true, reference: true).recovery == .restoreTimeline)
        _ = step(68, lookup: .loaded, ready: true, text: true, expected: true, reference: true)
        // Once a track has used both recovery attempts, a third anomaly is recorded without retrying.
        _ = step(70, lookup: .loaded, ready: true, text: true, expected: true, reference: true, matches: false)
        precondition(step(71, lookup: .loaded, ready: true, text: true, expected: true, reference: true, matches: false).recovery == nil)

        let next = UUID()
        precondition(step(72, track: next, ready: true, text: true, stale: true).recovery == .discardStale)
        _ = step(73, track: next, lookup: .requesting)
        journal.flush()
        let beforeNewTimeline = try records(directory.appendingPathComponent("lyrics-monitor.jsonl"))
        let staleEvents = beforeNewTimeline.filter { $0["reason"] as? String == "staleTrack" }
        precondition(staleEvents.map { $0["event"] as? String } == ["anomaly", "recoveryAttempt"])
        _ = step(74, track: next, lookup: .loaded, ready: true, reference: true)
        _ = step(75, track: next, lookup: .loaded, ready: true, text: true, expected: true, reference: true)
        _ = step(76, track: next, lookup: .loaded, ready: true, text: true, expected: true, reference: true)
        _ = step(77, track: next, lookup: .loaded, ready: true, text: true, expected: true, reference: true, matches: false)
        precondition(step(78, track: next, lookup: .loaded, ready: true, text: true, expected: true,
                          reference: true, matches: false).recovery == .refreshLine)
        _ = step(79, track: next, lookup: .loaded, ready: true, text: true, expected: true, reference: true)

        let instrumental = UUID()
        _ = step(80, track: instrumental, lookup: .noMatch)
        precondition(step(112, track: instrumental, lookup: .noMatch).recovery == nil)
        let hidden = UUID()
        _ = step(113, track: hidden, eligible: false)
        precondition(step(150, track: hidden, eligible: false).recovery == nil)
        let filtered = UUID()
        _ = step(151, track: filtered, lookup: .filteredCandidates)
        precondition(step(182, track: filtered, lookup: .filteredCandidates).recovery == .retryLookup)
        _ = step(183, track: filtered, eligible: false)
        let unknown = UUID()
        _ = step(184, track: unknown, lookup: .unverifiedEmpty)
        precondition(step(215, track: unknown, lookup: .unverifiedEmpty).recovery == nil)
        precondition(step(250, track: unknown, lookup: .unverifiedEmpty).recovery == nil)
        journal.flush()

        let events = try records(directory.appendingPathComponent("lyrics-monitor.jsonl"))
        precondition(events.contains { $0["reason"] as? String == "lostTimeline" && $0["event"] as? String == "recovered" })
        precondition(events.contains { $0["reason"] as? String == "stalledLine" && $0["event"] as? String == "unresolved" })
        precondition(events.contains { $0["reason"] as? String == "filteredCandidates" && $0["event"] as? String == "interrupted" })
        precondition(!events.contains { ($0["trackID"] as? String) == instrumental.uuidString || ($0["trackID"] as? String) == hidden.uuidString })
        let statusURL = directory.appendingPathComponent("lyrics-monitor-status.json")
        let firstStatus = try object(statusURL)
        precondition(firstStatus["unknownEmptyByDay"] as? [String: Int] == ["2026-12-28": 1])
        let firstUse = firstStatus["lastEligibleAt"] as! String
        let restarted = LyricHealthJournal(directory: directory, version: "fixture", trial: trial, now: { clock.now })
        clock.now = start.addingTimeInterval(300)
        restarted.status(at: clock.now, eligible: false, lastEligible: nil)
        restarted.flush()
        let restartStatus = try object(statusURL)
        precondition(restartStatus["lastEligibleAt"] as? String == firstUse)
        precondition(restartStatus["unknownEmptyByDay"] as? [String: Int] == ["2026-12-28": 1])
        clock.now = start.addingTimeInterval(86_410)
        restarted.status(at: clock.now, eligible: true, lastEligible: clock.now)
        restarted.flush()
        let nextDay = try object(statusURL)
        precondition(nextDay["activityDays"] as? [String] == ["2026-12-28", "2026-12-29"])
        let lastStatus = try Data(contentsOf: statusURL)
        clock.now = trial.end
        restarted.status(at: clock.now, eligible: false, lastEligible: clock.now)
        _ = monitor.evaluate(.init(track: id, eligible: true, position: 100, lookup: .waiting, ready: false,
                                   showingText: false, expectsText: false, hasReference: false, matchesTimeline: true,
                                   stale: false, nextCueCheck: nil, recoveryAllowedAt: clock.now), at: clock.now)
        restarted.flush()
        journal.flush()
        precondition(try! Data(contentsOf: statusURL) == lastStatus)

        clock.now = start.addingTimeInterval(800)
        let rotatingDir = directory.appendingPathComponent("rotation")
        let rotating = LyricHealthJournal(directory: rotatingDir, version: "fixture", trial: trial, limit: 512, now: { clock.now })
        for _ in 0..<12 {
            rotating.event(.init(time: clock.now, version: "fixture", event: "anomaly", trackID: id, episodeID: UUID(),
                                 reason: .lostTimeline, lookup: .waiting, ready: false, expectsText: false,
                                 showingText: false, action: nil))
        }
        rotating.flush()
        let files = try FileManager.default.contentsOfDirectory(at: rotatingDir, includingPropertiesForKeys: [.fileSizeKey])
        precondition(files.count == 4 && files.allSatisfy { (try! $0.resourceValues(forKeys: [.fileSizeKey]).fileSize!) <= 512 })
    }

    @MainActor private static func recoveryWithoutMediaEvents(_ directory: URL) async throws {
        let now = Date()
        let trial = DateInterval(start: now.addingTimeInterval(-60), duration: 120)
        let journal = LyricHealthJournal(directory: directory, version: "fixture", trial: trial)
        let health = LyricHealthMonitor(trial: trial, journal: journal, lookupGrace: 0.20)
        let progress = PlaybackProgress()
        progress.update(elapsed: 12, timestamp: now, rate: 2, duration: 100, playing: true, available: true)
        let transport = HealthFixture()
        let lyrics = CompactLyrics(progress: progress, health: health, requestData: transport.request)
        let metadata: [String: Any] = ["title": "Synthetic Playback", "artist": "Fixture Artist", "album": "Fixture Album",
                                        "bundleIdentifier": "com.apple.Music", "mediaType": "MRMediaRemoteMediaTypeMusic"]
        lyrics.setPresentation(width: 180, visible: true)
        lyrics.update(track: ArtworkState.Track(metadata), duration: 100, metadata: metadata)
        let deadline = Date().addingTimeInterval(4)
        while lyrics.line.text != "Synthetic second" && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(lyrics.ready && lyrics.line.text == "Synthetic second")
        try await Task.sleep(for: .milliseconds(120))
        journal.flush()
        let path = directory.appendingPathComponent("lyrics-monitor.jsonl")
        let events = try records(path)
        precondition(events.map { $0["event"] as? String } == ["anomaly", "recoveryAttempt", "recovered"])
        precondition(events.allSatisfy { $0["reason"] as? String == "filteredCandidates" })
        precondition(events.allSatisfy { $0["source"] as? String == "appleMusic"
            && $0["stage"] as? String == "rejectedCandidate" && $0["provider"] as? String == "lrclib" })
        precondition(transport.lineRequests == 2)
        let payload = try String(contentsOf: path, encoding: .utf8)
        for privateText in ["Synthetic Playback", "Fixture Artist", "Fixture Album", "Synthetic second"] {
            precondition(!payload.contains(privateText))
        }
        lyrics.setPresentation(width: 180, visible: false)
    }

    @MainActor private static func catalogExclusionsAndRateLimit(_ directory: URL) async throws {
        let metadata: [String: Any] = ["title": "Synthetic Playback", "artist": "Fixture Artist", "album": "Fixture Album",
                                        "bundleIdentifier": "com.apple.Music", "mediaType": "MRMediaRemoteMediaTypeMusic"]
        for mode in [HealthFixture.Mode.instrumental, .empty, .rateLimited] {
            let instant = Date()
            let trial = DateInterval(start: instant.addingTimeInterval(-60), duration: 120)
            let destination = directory.appendingPathComponent(mode.rawValue)
            let journal = LyricHealthJournal(directory: destination, version: "fixture", trial: trial)
            let health = LyricHealthMonitor(trial: trial, journal: journal, lookupGrace: 0.16)
            let progress = PlaybackProgress()
            progress.update(elapsed: 12, timestamp: instant, rate: 4, duration: 100, playing: true, available: true)
            let transport = HealthFixture(mode: mode)
            let lyrics = CompactLyrics(progress: progress, health: health, requestData: transport.request)
            lyrics.setPresentation(width: 180, visible: true)
            lyrics.update(track: ArtworkState.Track(metadata), duration: 100, metadata: metadata)
            try await Task.sleep(for: .milliseconds(390))
            journal.flush()
            let status = try object(destination.appendingPathComponent("lyrics-monitor-status.json"))
            let empty = status["unknownEmptyByDay"] as! [String: Int]
            let path = destination.appendingPathComponent("lyrics-monitor.jsonl")
            precondition(!lyrics.ready && transport.wordRequests == 1)
            if mode == .rateLimited {
                precondition(transport.lineRequests == 0 && empty.isEmpty)
                let stalled = try records(path)
                precondition(stalled.count == 1 && stalled[0]["event"] as? String == "anomaly")
                precondition(stalled[0]["stage"] as? String == "rateLimited" && stalled[0]["provider"] as? String == "lrclib")
            } else {
                precondition(transport.lineRequests == 1 && !FileManager.default.fileExists(atPath: path.path))
                precondition(empty.values.reduce(0, +) == (mode == .empty ? 1 : 0))
            }
            lyrics.setPresentation(width: 180, visible: false)
            journal.flush()
        }
    }

    private static func records(_ url: URL) throws -> [[String: Any]] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]
        }
    }

    private static func object(_ url: URL) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }
}

@MainActor private final class HealthFixture {
    enum Mode: String { case recover, instrumental, empty, rateLimited }
    let mode: Mode
    private(set) var lineRequests = 0
    private(set) var wordRequests = 0

    init(mode: Mode = .recover) { self.mode = mode }

    func request(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        let body: Any
        var status = 200
        var headers: [String: String]?
        switch (url.host, url.path) {
        case ("lrclib.net", "/api/search"):
            lineRequests += 1
            if mode == .empty {
                body = []
            } else {
                body = [["id": 11, "trackName": "Synthetic Playback",
                         "artistName": mode == .recover && lineRequests == 1 ? "Different Artist" : "Fixture Artist",
                         "albumName": "Fixture Album", "duration": 100, "instrumental": mode == .instrumental,
                         "syncedLyrics": "[00:04.00]Synthetic first\n[00:12.00]Synthetic second\n[00:25.00]Synthetic third"]]
            }
        case ("lrclib.net", "/api/v2/search"):
            wordRequests += 1
            if mode == .rateLimited {
                status = 429
                headers = ["Retry-After": "120"]
            }
            body = []
        case ("music.163.com", "/api/search/get/web"): body = ["code": 200, "result": ["songs": []]]
        default: preconditionFailure("Unexpected diagnostic URL")
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        return (try JSONSerialization.data(withJSONObject: body), response)
    }
}
