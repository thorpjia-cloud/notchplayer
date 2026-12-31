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
        try await recoveryOutsideRecordingWindow(directory.appendingPathComponent("recording-window"))
        try await recoveryWithoutMediaEvents(directory.appendingPathComponent("pipeline"))
        try await retryNetEaseWithWiderSearch(directory.appendingPathComponent("wider-search"))
        try await retryNativeConflictOnPlayback(directory.appendingPathComponent("native-conflict"))
        try await nativeConflictWakesWithoutFrames(directory.appendingPathComponent("native-wake"))
        try await nativeVisibilityDefersLookup()
        await nativeIncompleteAndDurationReplay()
        try await nativeFailureSharesWakeBudget()
        try await nativeTimeoutRecovery(directory.appendingPathComponent("native-timeout"))
        await resolveNativeConflictFromCacheReader()
        try await resolveAgedCacheAfterConflict()
        try await catalogExclusionsAndRateLimit(directory.appendingPathComponent("catalog"))
        print("PASS timed lyric monitoring, held-off recovery, misclassification guards, restart, rotation and trial expiry")
    }

    @MainActor private static func stateAndJournal(_ directory: URL) throws {
        let start = ISO8601DateFormatter().date(from: "2026-12-27T16:00:00Z")!
        let trial = DateInterval(start: start, duration: 100_000)
        let clock = FixtureClock(start.addingTimeInterval(4))
        let journal = LyricHealthJournal(directory: directory, version: "fixture", trial: trial, now: { clock.now })
        let monitor = LyricHealthMonitor(journal: journal)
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

        precondition(step(-1, eligible: false).recovery == nil)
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
        journal.flush()
        let duringGap = try records(directory.appendingPathComponent("lyrics-monitor.jsonl"))
        precondition(!duringGap.contains { $0["reason"] as? String == "staleTrack" && $0["event"] as? String == "recovered" },
                     "An empty interval must not count as recovery")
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
        let gap = UUID()
        precondition(step(251, track: gap, ready: true, text: true, stale: true).recovery == .discardStale)
        _ = step(296, track: gap, lookup: .loaded, ready: true, reference: true)
        journal.flush()

        let events = try records(directory.appendingPathComponent("lyrics-monitor.jsonl"))
        precondition(events.contains { $0["reason"] as? String == "lostTimeline" && $0["event"] as? String == "recovered" })
        precondition(events.contains { $0["reason"] as? String == "stalledLine" && $0["event"] as? String == "unresolved" })
        precondition(events.contains { $0["reason"] as? String == "filteredCandidates" && $0["event"] as? String == "interrupted" })
        precondition(events.filter { $0["trackID"] as? String == gap.uuidString }.map { $0["event"] as? String }
                     == ["anomaly", "recoveryAttempt", "timelineReadyInGap"])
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
        let health = LyricHealthMonitor(journal: journal, lookupGrace: 0.20)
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

    @MainActor private static func recoveryOutsideRecordingWindow(_ directory: URL) async throws {
        for recording in ["none", "before", "expired", "crossing"] {
            let start = Date().addingTimeInterval(-29)
            let clock = FixtureClock(start)
            let progress = PlaybackProgress()
            progress.update(elapsed: 0, timestamp: start, rate: 1, duration: 100, playing: true, available: true)
            let trial: DateInterval
            switch recording {
            case "before": trial = DateInterval(start: start.addingTimeInterval(60), duration: 120)
            case "expired": trial = DateInterval(start: start.addingTimeInterval(-120), duration: 60)
            default: trial = DateInterval(start: start.addingTimeInterval(-60), duration: 92)
            }
            let destination = directory.appendingPathComponent(recording)
            let journal = LyricHealthJournal(directory: destination, version: "fixture", trial: trial, now: { clock.now })
            let health = recording == "none" ? nil : LyricHealthMonitor(journal: journal)
            let transport = HealthFixture()
            transport.holdRecovery = recording == "crossing"
            let lyrics = CompactLyrics(progress: progress, now: { clock.now }, health: health, requestData: transport.request)
            let spotify = recording == "expired" || recording == "none"
            let metadata: [String: Any] = ["title": "Synthetic Playback", "artist": "Fixture Artist", "album": "Fixture Album",
                                            "bundleIdentifier": spotify ? "com.spotify.client" : "com.apple.Music",
                                            "mediaType": "MRMediaRemoteMediaTypeMusic"]
            lyrics.setPresentation(width: 180, visible: true)
            lyrics.update(track: ArtworkState.Track(metadata), duration: 100, metadata: metadata)
            await waitFor("\(recording): initial rejected lookup") { transport.lineRequests == 1 && !lyrics.canHint }
            clock.now = start.addingTimeInterval(31)
            let status = destination.appendingPathComponent("lyrics-monitor-status.json")
            let eventLog = destination.appendingPathComponent("lyrics-monitor.jsonl")
            if recording == "crossing" {
                await waitFor("recovery request starts within the trial") { transport.pendingRecovery != nil }
                journal.flush()
                let before = try [Data(contentsOf: status), Data(contentsOf: eventLog)]
                clock.now = start.addingTimeInterval(33)
                lyrics.setPresentation(width: 180, visible: true)
                transport.releaseRecovery()
                await waitFor("trial ending must not cancel an in-flight recovery") { lyrics.ready && !lyrics.line.text.isEmpty }
                journal.flush()
                precondition(try! [Data(contentsOf: status), Data(contentsOf: eventLog)] == before)
            } else {
                await waitFor("\(recording): recovery needs no recorder or new media snapshot") { lyrics.ready && !lyrics.line.text.isEmpty }
                journal.flush()
                precondition(!FileManager.default.fileExists(atPath: destination.path))
            }
            precondition(transport.lineRequests == 2)
            lyrics.setPresentation(width: 0, visible: false)
        }
        print("PASS automatic Apple Music and Spotify recovery without a recorder and across the recording cutoff")
    }

    @MainActor private static func catalogExclusionsAndRateLimit(_ directory: URL) async throws {
        let metadata: [String: Any] = ["title": "Synthetic Playback", "artist": "Fixture Artist", "album": "Fixture Album",
                                        "bundleIdentifier": "com.apple.Music", "mediaType": "MRMediaRemoteMediaTypeMusic"]
        for mode in [HealthFixture.Mode.instrumental, .empty, .rateLimited] {
            let instant = Date()
            let trial = DateInterval(start: instant.addingTimeInterval(-60), duration: 120)
            let destination = directory.appendingPathComponent(mode.rawValue)
            let journal = LyricHealthJournal(directory: destination, version: "fixture", trial: trial)
            let health = LyricHealthMonitor(journal: journal, lookupGrace: 0.16)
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

    @MainActor private static func retryNetEaseWithWiderSearch(_ directory: URL) async throws {
        let metadata: [String: Any] = ["title": "Synthetic Playback", "artist": "Fixture Artist", "album": "Fixture Album",
                                        "bundleIdentifier": "com.apple.Music", "mediaType": "MRMediaRemoteMediaTypeMusic"]
        let track = ArtworkState.Track(metadata)
        for mode in [HealthFixture.Mode.netEaseWiderSearch, .netEaseWrongEdition] {
            let instant = Date()
            let trial = DateInterval(start: instant.addingTimeInterval(-60), duration: 240)
            let destination = directory.appendingPathComponent(mode.rawValue)
            let clock = FixtureClock(instant)
            let journal = LyricHealthJournal(directory: destination, version: "fixture", trial: trial, now: { clock.now })
            let health = LyricHealthMonitor(journal: journal)
            let progress = PlaybackProgress()
            progress.update(elapsed: 0, timestamp: instant, rate: 1, duration: 100, playing: true, available: true)
            let transport = HealthFixture(mode: mode)
            let lyrics = CompactLyrics(progress: progress, now: { clock.now }, health: health, requestData: transport.request)
            lyrics.setPresentation(width: 180, visible: true)
            lyrics.update(track: track, duration: 100, metadata: metadata)
            await waitFor("initial NetEase queries complete") { transport.netEaseQueries.count == 2 && !lyrics.canHint }
            precondition(!lyrics.ready)
            journal.flush()
            clock.now = instant.addingTimeInterval(31)
            lyrics.setPresentation(width: 180, visible: true)
            await waitFor("recovery expands the candidate window") { transport.netEaseLimits.contains(30) }
            await waitFor("the wider result was processed") { mode == .netEaseWiderSearch ? lyrics.ready : !lyrics.canHint }
            if mode == .netEaseWiderSearch { precondition(lyrics.ready && lyrics.line.text == "Synthetic third") }
            else { precondition(!lyrics.ready && transport.netEaseLyricsRequests == 0) }
            journal.flush()
            clock.now = instant.addingTimeInterval(78)
            lyrics.setPresentation(width: 180, visible: true)
            journal.flush()
            let events = try records(destination.appendingPathComponent("lyrics-monitor.jsonl"))
            precondition(events.map { $0["event"] as? String } == ["anomaly", "recoveryAttempt", mode == .netEaseWiderSearch ? "recovered" : "unresolved"])
            precondition(transport.netEaseLimits == [15, 15, 15, 30], "Retry must bypass the negative cache and widen only the fallback query")
            precondition(transport.netEaseLimits.filter { $0 == 30 }.count == 1)
            lyrics.setPresentation(width: 180, visible: false)
            journal.flush()
        }
    }

    @MainActor private static func retryNativeConflictOnPlayback(_ directory: URL) async throws {
        for monitored in [false, true] {
            let instant = Date()
            let clock = FixtureClock(instant)
            let progress = PlaybackProgress()
            let trial = DateInterval(start: instant.addingTimeInterval(-60), duration: 1800)
            let journal = LyricHealthJournal(directory: directory, version: "fixture", trial: trial, now: { clock.now })
            let monitor = monitored ? LyricHealthMonitor(journal: journal) : nil
            let transport = NativeConflictTransport()
            let oracle = NativeIDFixture()
            let lyrics = CompactLyrics(progress: progress, now: { clock.now }, health: monitor,
                                       resolveNativeID: { oracle.resolve($0) }, requestData: transport.request)
            func snapshot(_ offset: TimeInterval, position: Double = 22, playing: Bool = true, following: Bool = false) {
                clock.now = instant.addingTimeInterval(offset)
                progress.update(elapsed: position, timestamp: clock.now, rate: playing ? 1 : 0,
                                duration: 100, playing: playing, available: true)
                var media: [String: Any] = ["title": following ? "Following Track" : "Sample Track",
                                            "artist": "Fixture Artist", "album": "Fixture Record",
                                            "bundleIdentifier": ArtworkState.Track.netEaseSource]
                if following { media["uniqueIdentifier"] = "44" }
                lyrics.update(track: ArtworkState.Track(media), duration: 100, metadata: media)
            }

            lyrics.setPresentation(width: 180, visible: true)
            snapshot(0, position: 0)
            await waitFor("native candidate conflict") { !lyrics.canHint && transport.lyricIDs == ["41", "42"] }
            precondition(!lyrics.ready && transport.searches == 1)

            let initialOffset: TimeInterval
            if monitored {
                clock.now = instant.addingTimeInterval(45)
                lyrics.setPresentation(width: 180, visible: true)
                journal.flush()
                let events = try records(directory.appendingPathComponent("lyrics-monitor.jsonl"))
                precondition(events.map { $0["event"] as? String } == ["anomaly"])
                precondition(transport.searches == 1 && oracle.checks == 1, "Monitor must not restart the catalog search")
                initialOffset = 45
            } else {
                snapshot(601)
                await waitFor("expired conflict can use the normal search again") { transport.lyricIDs.count == 4 }
                precondition(transport.searches == 2)
                snapshot(605, following: true)
                await waitFor("another track loads") { lyrics.line.text == "Following phrase" }
                snapshot(608)
                await waitFor("cache re-entry rechecks the local ID") { !lyrics.ready && !lyrics.canHint && oracle.checks == 4 }
                try await Task.sleep(for: .milliseconds(50))
                initialOffset = 608
            }
            let searches = transport.searches
            let initialChecks = oracle.checks
            snapshot(initialOffset + 4)
            await waitFor("ordinary frame gets its one local check") { oracle.checks == initialChecks + 1 }
            // Let the detached result reach the main actor before the follow-up frames.
            try await Task.sleep(for: .milliseconds(50))
            snapshot(initialOffset + 15)
            precondition(oracle.checks == initialChecks + 1, "Ordinary frames must preserve the resume check")
            precondition(transport.searches == searches && !lyrics.ready)

            snapshot(initialOffset + 25, playing: false)
            // The running app keeps its lyric width while the full panel has focus.
            let unavailableWidth: CGFloat = monitored ? 180 : 0
            lyrics.setPresentation(width: unavailableWidth, visible: false, lookupVisible: false)
            oracle.set("43")
            snapshot(initialOffset + 230)
            precondition(oracle.checks == initialChecks + 1, "The expanded panel must not start a hidden lookup")
            lyrics.setTrackHidden(true)
            lyrics.setPresentation(width: 180, visible: true)
            precondition(oracle.checks == initialChecks + 1, "Per-track hiding must block local recovery")
            lyrics.setPresentation(width: unavailableWidth, visible: false, lookupVisible: false)
            lyrics.setTrackHidden(false)

            transport.holdVerifiedResponse = monitored
            lyrics.setPresentation(width: 180, visible: true)
            if monitored {
                await waitFor("returning to the notch starts the verified request without another media frame") {
                    transport.pendingResponse != nil
                }
                lyrics.setPresentation(width: 180, visible: true)
                precondition(oracle.checks == initialChecks + 2)
                snapshot(initialOffset + 231, following: true)
                await waitFor("following track wins") { lyrics.line.text == "Following phrase" }
                transport.releaseHeldResponse()
                await waitFor("late result actually reaches the transport boundary") { transport.deliveredLate }
                await Task.yield()
                precondition(lyrics.line.text == "Following phrase")
            } else {
                await waitFor("cached conflict recovers after resume without waiting ten minutes") {
                    lyrics.ready && lyrics.line.text == "Aligned phrase"
                }
                precondition(oracle.checks == initialChecks + 2)
            }
            precondition(transport.searches == searches && transport.lyricIDs.filter { $0 == "43" }.count == 1)
            lyrics.setPresentation(width: 0, visible: false)
            journal.flush()
        }
        print("PASS NetEase conflict resumes on return to the notch, respects cached expiry and hiding, and rejects late replies")
    }

    @MainActor private static func waitFor(_ reason: String, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(condition(), reason)
    }

    private static func nativeTrack(id: String? = nil) -> ArtworkState.Track {
        var metadata = ["title": "Sample Track", "artist": "Fixture Artist", "album": "Fixture Record",
                        "bundleIdentifier": ArtworkState.Track.netEaseSource]
        metadata["uniqueIdentifier"] = id
        return ArtworkState.Track(metadata)!
    }

    @MainActor private static func nativeConflictWakesWithoutFrames(_ directory: URL) async throws {
        for monitored in [false, true] {
            let start = Date().addingTimeInterval(-4)
            let clock = FixtureClock(start)
            let progress = PlaybackProgress()
            progress.update(elapsed: 16, timestamp: start, rate: 1, duration: 100, playing: true, available: true)
            let trial = DateInterval(start: start.addingTimeInterval(-60), duration: 1800)
            let journal = LyricHealthJournal(directory: directory, version: "fixture", trial: trial, now: { clock.now })
            let monitor = monitored ? LyricHealthMonitor(journal: journal) : nil
            let transport = NativeConflictTransport()
            let oracle = NativeIDFixture()
            let lyrics = CompactLyrics(progress: progress, now: { clock.now }, health: monitor,
                                       resolveNativeID: { oracle.resolve($0) }, requestData: transport.request)
            lyrics.setPresentation(width: 180, visible: true)
            lyrics.update(track: nativeTrack(), duration: 100)
            await waitFor("initial edition conflict") { !lyrics.canHint && transport.lyricIDs == ["41", "42"] }

            if monitored { lyrics.setPresentation(width: 180, visible: false) }
            // The provider ID arrives after the ordinary three-second media check can run,
            // but no media event accompanies it.
            clock.now = start.addingTimeInterval(4)
            oracle.set("43")
            clock.now = start.addingTimeInterval(6)
            if monitored {
                try await Task.sleep(for: .milliseconds(1150))
                precondition(oracle.checks == 1 && transport.lyricIDs == ["41", "42"])
                lyrics.setPresentation(width: 180, visible: true)
            }
            await waitFor("one local wake must recover the edition without a media frame") { lyrics.ready && !lyrics.line.text.isEmpty }
            precondition(oracle.checks == 2 && transport.searches == 1 && transport.lyricIDs == ["41", "42", "43"])
            lyrics.setPresentation(width: 0, visible: false)
        }
        print("PASS bounded NetEase conflict wake with monitoring off and return to visibility with monitoring on")
    }

    @MainActor private static func nativeVisibilityDefersLookup() async throws {
        for hiddenByGesture in [false, true] {
            let transport = NativeConflictTransport()
            let oracle = NativeIDFixture()
            let lyrics = CompactLyrics(progress: PlaybackProgress(), resolveNativeID: { oracle.resolve($0) },
                                       requestData: transport.request)
            lyrics.setPresentation(width: 180, visible: false, lookupVisible: hiddenByGesture)
            lyrics.setTrackHidden(hiddenByGesture)
            lyrics.update(track: nativeTrack(), duration: 100)
            try await Task.sleep(for: .milliseconds(100))
            precondition(transport.searches == 0)
            lyrics.setPresentation(width: 180, visible: true)
            if hiddenByGesture { lyrics.setTrackHidden(false) }
            await waitFor("reopening after a deferral must immediately search once") { !lyrics.canHint && transport.lyricIDs.count == 2 }
            precondition(transport.searches == 1)
            lyrics.setPresentation(width: 0, visible: false)
        }

        let transport = NativeConflictTransport()
        transport.holdSearch = true
        let lyrics = CompactLyrics(progress: PlaybackProgress(), resolveNativeID: { _ in nil }, requestData: transport.request)
        lyrics.setPresentation(width: 180, visible: true)
        lyrics.update(track: nativeTrack(), duration: 100)
        await waitFor("catalog search is in flight") { transport.pendingSearch != nil }
        lyrics.setPresentation(width: 180, visible: false)
        transport.releaseSearch()
        try await Task.sleep(for: .milliseconds(100))
        precondition(transport.lyricIDs.isEmpty)
        lyrics.setPresentation(width: 180, visible: true)
        await waitFor("closing the panel after an interrupted candidate lookup") { !lyrics.canHint && transport.lyricIDs.count == 2 }
        precondition(transport.searches == 2)
        lyrics.setPresentation(width: 0, visible: false)
        print("PASS collapsed and gesture-hidden NetEase requests resume immediately after deferral")
    }

    @MainActor private static func nativeIncompleteAndDurationReplay() async {
        for mode in [NativePayloadTransport.Mode.incomplete, .shortDuration, .noLyric, .legacyLyrics] {
            let start = Date().addingTimeInterval(-9)
            let clock = FixtureClock(start)
            let progress = PlaybackProgress()
            progress.update(elapsed: 45, timestamp: start, rate: 1, duration: 100, playing: true, available: true)
            let transport = NativePayloadTransport(mode)
            let lyrics = CompactLyrics(progress: progress, now: { clock.now }, requestData: transport.request)
            let track = nativeTrack(id: "43")
            lyrics.setPresentation(width: 180, visible: true)
            lyrics.update(track: track, duration: mode == .shortDuration ? 20 : 100)
            await waitFor("first NetEase attempt completes") { transport.attempts >= 2 }
            if mode == .legacyLyrics {
                await waitFor("the legacy interface can return words when v1 says nolyric") { lyrics.ready && !lyrics.line.text.isEmpty }
                precondition(transport.attempts == 2)
                lyrics.setPresentation(width: 0, visible: false)
                continue
            }
            precondition(!lyrics.ready)
            if mode == .shortDuration {
                lyrics.update(track: track, duration: 100)
            } else {
                clock.now = start.addingTimeInterval(11)
            }
            if mode == .noLyric {
                lyrics.update(track: track, duration: 100)
                precondition(!lyrics.ready && transport.attempts == 2 && !lyrics.canHint)
            } else {
                await waitFor("incomplete or rejected timeline must recover without a 600-second miss") {
                    lyrics.ready && !lyrics.line.text.isEmpty
                }
                precondition(transport.attempts == 3)
            }
            lyrics.setPresentation(width: 0, visible: false)
        }
        print("PASS incomplete NetEase payload wakes once, corrected duration revalidates, and confirmed misses stay cached")
    }

    @MainActor private static func nativeFailureSharesWakeBudget() async throws {
        let start = Date().addingTimeInterval(-22)
        let clock = FixtureClock(start)
        let progress = PlaybackProgress()
        progress.update(elapsed: 22, timestamp: start, rate: 0, duration: 100, playing: false, available: true)
        let transport = NativePayloadTransport(.rateLimited)
        let lyrics = CompactLyrics(progress: progress, now: { clock.now }, requestData: transport.request)
        let track = nativeTrack(id: "43")
        lyrics.setPresentation(width: 180, visible: true)
        lyrics.update(track: track, duration: 100)
        await waitFor("first request observes Retry-After") { transport.attempts == 1 }

        clock.now = start.addingTimeInterval(11)
        lyrics.setPresentation(width: 0, visible: false)
        lyrics.update(track: track, duration: 101)
        lyrics.setPresentation(width: 180, visible: true)
        try await Task.sleep(for: .milliseconds(75))
        precondition(transport.attempts == 1, "Reopening and duration correction must preserve the network deadline")

        clock.now = start.addingTimeInterval(13)
        progress.update(elapsed: 22, timestamp: clock.now, rate: 1, duration: 101, playing: true, available: true)
        lyrics.update(track: track, duration: 101)
        await waitFor("the media frame makes the due retry") { transport.attempts == 3 }
        clock.now = start.addingTimeInterval(24)
        try await Task.sleep(for: .milliseconds(1150))
        precondition(transport.attempts == 3, "A media-triggered retry must spend the same no-frame wake budget")
        lyrics.setPresentation(width: 0, visible: false)
        print("PASS Retry-After survives reopening and same-ID duration updates; due media retry consumes the single wake")
    }

    @MainActor private static func nativeTimeoutRecovery(_ directory: URL) async throws {
        for scenario in ["no recorder", "recording", "persistent", "hidden", "new track", "mixed failure", "pause and resume", "panel return"] {
            let start = Date().addingTimeInterval(-43)
            let clock = FixtureClock(start)
            let progress = PlaybackProgress()
            progress.update(elapsed: 0, timestamp: start, rate: 1, duration: 100, playing: true, available: true)
            let trial = DateInterval(start: start.addingTimeInterval(-60), duration: 1800)
            let journal = LyricHealthJournal(directory: directory, version: "fixture", trial: trial, now: { clock.now })
            let recorder = scenario == "recording" ? LyricHealthMonitor(journal: journal) : nil
            var rounds = 0
            var following = 0
            let lyrics = CompactLyrics(progress: progress, now: { clock.now }, health: recorder, requestData: { request in
                let url = request.url!
                let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value
                precondition(url.host == "music.163.com" && url.path.hasPrefix("/api/song/lyric"))
                if id == "44" { following += 1 }
                else {
                    precondition(id == "43")
                    rounds += 1
                    let completions: [TimeInterval] = [6, 12, 28, 34, 50, 56]
                    if rounds <= 4 || (rounds <= 6 && scenario == "persistent") {
                        clock.now = start.addingTimeInterval(completions[rounds - 1])
                        if scenario == "mixed failure" && rounds > 2 {
                            return (Data(), HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil)!)
                        }
                        throw URLError(.timedOut)
                    }
                }
                let cues = ["code": 200, "lrc": ["lyric": "[00:40]Recovered fixture\n[00:52]Second fixture\n[01:08]Third fixture\n[01:22]Final fixture"]] as [String: Any]
                return (try JSONSerialization.data(withJSONObject: cues),
                        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
            let track = nativeTrack(id: "43")
            lyrics.setPresentation(width: 180, visible: true)
            lyrics.update(track: track, duration: 100)
            await waitFor("initial call and legacy fallback both time out") { rounds == 2 }
            clock.now = start.addingTimeInterval(22)
            lyrics.update(track: track, duration: 100)
            await waitFor("native retry and legacy fallback both finish") { rounds == 4 }

            if scenario == "hidden" { lyrics.setTrackHidden(true) }
            if scenario == "pause and resume" {
                clock.now = start.addingTimeInterval(37)
                progress.update(elapsed: 37, timestamp: clock.now, rate: 0, duration: 100, playing: false, available: true)
                lyrics.update(track: track, duration: 100)
            }
            if scenario == "panel return" {
                clock.now = start.addingTimeInterval(37)
                lyrics.setPresentation(width: 180, visible: false)
            }
            if scenario == "new track" {
                lyrics.update(track: nativeTrack(id: "44"), duration: 100)
                await waitFor("new track receives its own lyrics") { following == 1 && lyrics.ready }
            }
            clock.now = start.addingTimeInterval(43)
            if scenario == "persistent" { lyrics.update(track: track, duration: 100) }
            precondition(rounds == 4, "Native timeout recovery cannot bypass the 10-second cooldown")
            clock.now = start.addingTimeInterval(44)
            if scenario == "pause and resume" || scenario == "panel return" {
                try await Task.sleep(for: .milliseconds(1150))
                precondition(rounds == 4, "An interrupted playback cannot use its pending recovery")
                clock.now = start.addingTimeInterval(48)
                if scenario == "pause and resume" {
                    progress.update(elapsed: 37, timestamp: clock.now, rate: 1, duration: 100, playing: true, available: true)
                    lyrics.update(track: track, duration: 100)
                } else {
                    lyrics.setPresentation(width: 180, visible: true)
                }
                clock.now = start.addingTimeInterval(77)
                lyrics.setPresentation(width: 180, visible: true)
                precondition(rounds == 4, "Returning playback must still satisfy the visibility grace period")
                clock.now = start.addingTimeInterval(80)
                lyrics.setPresentation(width: 180, visible: true)
                await waitFor("\(scenario): qualifies again for the unused recovery") { rounds == 5 && lyrics.ready && !lyrics.line.text.isEmpty }
            } else if scenario == "persistent" {
                lyrics.update(track: track, duration: 100)
                lyrics.setPresentation(width: 180, visible: true)
                await waitFor("due frame and presentation share one recovery") { rounds == 6 }
                clock.now = start.addingTimeInterval(67)
                lyrics.update(track: track, duration: 100)
                try await Task.sleep(for: .milliseconds(100))
                precondition(rounds == 6 && !lyrics.ready, "Repeated timeouts must not renew the extra recovery")
            } else if ["hidden", "new track", "mixed failure"].contains(scenario) {
                try await Task.sleep(for: .milliseconds(1150))
                precondition(rounds == 4)
            } else {
                await waitFor("\(scenario): timeout recovery wakes without a media frame") { rounds == 5 && lyrics.ready && !lyrics.line.text.isEmpty }
            }
            lyrics.setPresentation(width: 0, visible: false)
            if recorder != nil {
                journal.flush()
                let events = try records(directory.appendingPathComponent("lyrics-monitor.jsonl"))
                precondition(events.map { $0["event"] as? String } == ["anomaly", "recoveryAttempt", "recovered"])
            }
        }
        print("PASS NetEase two-timeout recovery wakes once, shares media and visibility triggers, and respects track and failure boundaries")
    }

    private static func cacheReader(_ id: Int, createdAt: Date, offset: Int64 = 1,
                                    descriptor: Int32 = 11, inode: UInt64 = 101) -> NetEasePlaybackCache.Reader {
        let epoch = createdAt.timeIntervalSince1970
        let seconds = Int64(epoch.rounded(.down))
        return .init(id: id, descriptor: descriptor, device: 1, inode: inode, birthSeconds: seconds,
                     birthNanoseconds: Int64((epoch - Double(seconds)) * 1_000_000_000), offset: offset)
    }

    @MainActor private static func resolveNativeConflictFromCacheReader() async {
        let start = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let candidates: Set<Int> = [41, 42, 43]
        typealias Snapshot = NetEasePlaybackCache.Snapshot
        let active = cacheReader(42, createdAt: start.addingTimeInterval(-0.854))
        let prefetched = cacheReader(41, createdAt: start, offset: 0)
        let old = cacheReader(41, createdAt: start.addingTimeInterval(-100))
        let unrelated = cacheReader(44, createdAt: start)
        func verify(_ readers: [NetEasePlaybackCache.Reader]) -> NetEasePlaybackCache.Verification {
            NetEasePlaybackCache.verify(candidates: candidates,
                                      latest: Snapshot(launchDate: start, readers: readers, completeForComparison: true),
                                      previous: nil, startedAt: start)
        }
        precondition(verify([active]) == .verified(42))
        for readers in [[prefetched], [old], [unrelated], [old, active], [prefetched, active], [unrelated, active]] {
            if case .verified = verify(readers) { preconditionFailure("An unverified file selected an edition") }
        }

        let clock = FixtureClock(start)
        let progress = PlaybackProgress()
        let transport = NativeConflictTransport()
        let lyrics = CompactLyrics(progress: progress, now: { clock.now }, resolveNativeID: { _ in nil },
                                   readPlaybackCache: { playback in
            let elapsed = playback.startedAt.timeIntervalSince(start)
            let id: Int
            if (19...21).contains(elapsed) {
                id = 42
            } else if (59...61).contains(elapsed) {
                id = 41
            } else {
                return nil
            }
            return Snapshot(launchDate: start, readers: [cacheReader(id, createdAt: playback.startedAt)], completeForComparison: true)
        }, requestData: transport.request)
        var track: ArtworkState.Track?
        func begin(_ offset: TimeInterval, item: String, position: Double = 0, playing: Bool = true) {
            clock.now = start.addingTimeInterval(offset)
            let rate: Double = playing ? 1 : 0
            progress.update(elapsed: position, timestamp: clock.now, rate: rate, duration: 100, playing: playing, available: true)
            let media: [String: Any] = ["title": "Sample Track", "artist": "Fixture Artist", "album": "Fixture Record",
                                        "bundleIdentifier": ArtworkState.Track.netEaseSource, "processIdentifier": 111,
                                        "contentItemIdentifier": item, "playing": playing, "elapsedTimeMicros": position * 1_000_000,
                                        "timestampEpochMicros": clock.now.timeIntervalSince1970 * 1_000_000,
                                        "durationMicros": 100_000_000, "playbackRate": rate]
            if playing && position == 0 {
                precondition(NetEasePlaybackCache.Playback(metadata: media, now: clock.now.addingTimeInterval(98)) != nil)
                precondition(NetEasePlaybackCache.Playback(metadata: media, now: clock.now.addingTimeInterval(100)) == nil)
                precondition(NetEasePlaybackCache.Playback(metadata: media, now: clock.now.addingTimeInterval(-4)) == nil)
            }
            track = ArtworkState.Track(media, previous: track)
            lyrics.update(track: track, duration: 100, metadata: media)
        }

        lyrics.setPresentation(width: 180, visible: true)
        begin(20, item: "same-metadata-edition-B")
        await waitFor("first play identifies edition B without fetching its aliases") { lyrics.ready }
        precondition(transport.searches == 1 && transport.lyricIDs == ["42"])
        begin(21, item: "pause-rotated-item", position: 1, playing: false)
        begin(30, item: "resume-rotated-item", position: 1)
        precondition(lyrics.ready && transport.searches == 1, "A pause at the start must retain the verified edition")

        // ArtworkState keeps its track identity when only NetEase's raw item changes.
        // A new start still needs independent evidence even if that title had lyrics.
        begin(40, item: "same-metadata-unknown-edition")
        precondition(!lyrics.ready, "The previous edition must clear when playback restarts")
        await waitFor("the unresolved play stays on the search conflict") { !lyrics.canHint }
        precondition(transport.searches == 2 && transport.lyricIDs == ["42", "41", "42"])

        begin(60, item: "same-metadata-edition-A")
        await waitFor("a different reader resolves edition A") { lyrics.ready }
        precondition(transport.searches == 2 && transport.lyricIDs == ["42", "41", "42", "41"])
        lyrics.setPresentation(width: 0, visible: false)
        print("PASS NetEase current cache reader, stale and competing files, and per-play edition verification")
    }

    @MainActor private static func resolveAgedCacheAfterConflict() async throws {
        typealias Snapshot = NetEasePlaybackCache.Snapshot
        let start = Date().addingTimeInterval(-3.5)
        let birth = start.addingTimeInterval(-27.2)
        let first = cacheReader(44, createdAt: birth, offset: 4096)
        let advanced = cacheReader(44, createdAt: birth, offset: 8192)
        func snapshot(_ readers: [NetEasePlaybackCache.Reader], complete: Bool = true, launch: Date? = nil) -> Snapshot {
            Snapshot(launchDate: launch ?? start, readers: readers, completeForComparison: complete)
        }
        let candidates: Set<Int> = [41, 42, 43, 44]
        let prior = snapshot([first])
        func compare(_ latest: Snapshot) -> NetEasePlaybackCache.Verification {
            NetEasePlaybackCache.verify(candidates: candidates, latest: latest, previous: prior, startedAt: start)
        }
        precondition(compare(snapshot([advanced])) == .verified(44))
        precondition(compare(prior) == .waitingForMovement)
        for rejected in [snapshot([]), snapshot([advanced, first]), snapshot([advanced], complete: false),
                         snapshot([advanced], launch: start.addingTimeInterval(1)),
                         snapshot([cacheReader(44, createdAt: birth, offset: 0)]),
                         snapshot([cacheReader(44, createdAt: birth, offset: 20)]),
                         snapshot([cacheReader(44, createdAt: birth, offset: advanced.offset, descriptor: 12)]),
                         snapshot([cacheReader(44, createdAt: birth, offset: advanced.offset, inode: 102)]),
                         snapshot([cacheReader(44, createdAt: birth.addingTimeInterval(1), offset: advanced.offset)]),
                         snapshot([cacheReader(45, createdAt: birth, offset: advanced.offset)]),
                         snapshot([advanced, cacheReader(41, createdAt: birth)])] {
            precondition(compare(rejected) == .rejected)
        }

        for scenario in ["moves", "static", "new playback"] {
            let began = Date().addingTimeInterval(-3.5)
            let clock = FixtureClock(began)
            let progress = PlaybackProgress()
            let transport = NativeConflictTransport()
            transport.candidateIDs = [41, 42, 43, 44]
            let reads = CacheReadCount()
            let occurred = began.addingTimeInterval(-27.2)
            let lyrics = CompactLyrics(progress: progress, now: { clock.now }, resolveNativeID: { _ in nil },
                                       readPlaybackCache: { _ in
                let attempt = reads.next()
                let moves = attempt >= 3 && scenario != "static"
                let reader = cacheReader(44, createdAt: occurred, offset: moves ? 8192 : 4096)
                return Snapshot(launchDate: began, readers: [reader], completeForComparison: true)
            }, requestData: transport.request)
            var track: ArtworkState.Track?
            func startPlay(at time: Date, item: String) {
                clock.now = time
                progress.update(elapsed: 16, timestamp: time, rate: 1, duration: 100, playing: true, available: true)
                let media: [String: Any] = ["title": "Sample Track", "artist": "Fixture Artist", "album": "Fixture Record",
                                            "bundleIdentifier": ArtworkState.Track.netEaseSource, "processIdentifier": 111,
                                            "contentItemIdentifier": item, "playing": true, "elapsedTimeMicros": 0,
                                            "timestampEpochMicros": time.timeIntervalSince1970 * 1_000_000,
                                            "durationMicros": 100_000_000, "playbackRate": 1]
                track = ArtworkState.Track(media, previous: track)
                lyrics.update(track: track, duration: 100, metadata: media)
            }
            lyrics.setPresentation(width: 180, visible: true)
            startPlay(at: began, item: "first play")
            await waitFor("equal offsets through the 800 ms check") { reads.count == 2 && !lyrics.canHint }
            precondition(transport.searches == 1 && transport.lyricIDs.isEmpty)
            if scenario == "new playback" {
                startPlay(at: began.addingTimeInterval(6), item: "second play")
                await waitFor("replay must establish new evidence for the same metadata") { reads.count == 4 }
            } else {
                clock.now = began.addingTimeInterval(6)
                await waitFor("existing one-shot wake must check the earlier sample") { reads.count == 3 }
            }
            if scenario == "moves" {
                await waitFor("only the verified native ID supplies lyrics") { lyrics.ready && !lyrics.line.text.isEmpty }
                precondition(transport.lyricIDs == ["44"])
            } else {
                try await Task.sleep(for: .milliseconds(80))
                precondition(!lyrics.ready && transport.lyricIDs.isEmpty)
            }
            precondition(transport.searches == 1)
            lyrics.setPresentation(width: 0, visible: false)
        }
        print("PASS aged NetEase cache requires movement, keeps evidence until the one-shot wake, and resolves four ties without guessing")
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

private final class CacheReadCount: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    var count: Int { lock.withLock { calls } }
    func next() -> Int { lock.withLock { calls += 1; return calls } }
}

private final class NativeIDFixture: @unchecked Sendable {
    private let lock = NSLock()
    private var id: String?
    private var attempts = 0

    var checks: Int { lock.withLock { attempts } }
    func set(_ id: String) { lock.withLock { self.id = id } }

    func resolve(_ recording: ArtworkState.AlbumTrack) -> String? {
        lock.withLock {
            attempts += 1
            return recording.track.providerTrackID ?? id
        }
    }
}

@MainActor private final class NativeConflictTransport {
    private(set) var searches = 0
    private(set) var lyricIDs: [String] = []
    var candidateIDs = [41, 42, 43]
    var holdSearch = false
    private(set) var pendingSearch: CheckedContinuation<Void, Never>?
    var holdVerifiedResponse = false
    private(set) var pendingResponse: CheckedContinuation<Void, Never>?
    private(set) var deliveredLate = false

    func releaseSearch() {
        holdSearch = false
        let pending = pendingSearch
        pendingSearch = nil
        pending?.resume()
    }

    func releaseHeldResponse() {
        let pending = pendingResponse
        pendingResponse = nil
        pending?.resume()
    }

    func request(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        precondition(url.host == "music.163.com")
        let body: [String: Any]
        switch url.path {
        case "/api/search/get/web":
            searches += 1
            if holdSearch { await withCheckedContinuation { pendingSearch = $0 } }
            let tracks: [[String: Any]] = candidateIDs.map { id in
                ["id": id, "name": "Sample Track", "artists": [["name": "Fixture Artist"]],
                 "album": ["name": "Fixture Record"], "duration": 100_000]
            }
            body = ["code": 200, "result": ["songs": tracks]]
        case "/api/song/lyric/v1":
            let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "id" }?.value ?? ""
            precondition(["41", "42", "43", "44"].contains(id))
            lyricIDs.append(id)
            if id == "43" && holdVerifiedResponse {
                await withCheckedContinuation { pendingResponse = $0 }
                deliveredLate = true
            }
            let timestamp = id == "42" ? "00:20" : "00:18"
            let ending = id == "44" ? "Following phrase" : "Aligned phrase"
            body = ["code": 200, "lrc": ["lyric": "[00:10]Fixture begins\n[\(timestamp)]\(ending)"]]
        default:
            preconditionFailure("Unexpected native conflict request")
        }
        return (try JSONSerialization.data(withJSONObject: body),
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor private final class NativePayloadTransport {
    enum Mode { case incomplete, shortDuration, noLyric, legacyLyrics, rateLimited }
    let mode: Mode
    private(set) var attempts = 0

    init(_ mode: Mode) { self.mode = mode }

    func request(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        precondition(url.host == "music.163.com" && url.path.hasPrefix("/api/song/lyric"))
        attempts += 1
        if mode == .rateLimited && attempts == 1 {
            return (Data(), HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "12"])!)
        }
        let body: [String: Any]
        if (mode == .noLyric || mode == .legacyLyrics) && attempts == 1 { body = ["code": 200, "nolyric": true] }
        else if (mode == .incomplete && attempts <= 2) || mode == .noLyric || mode == .rateLimited { body = ["code": 200] }
        else { body = ["code": 200, "lrc": ["lyric": "[00:40]First phrase\n[00:50]Verified phrase"]] }
        return (try JSONSerialization.data(withJSONObject: body),
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor private final class HealthFixture {
    enum Mode: String { case recover, instrumental, empty, rateLimited, netEaseWiderSearch, netEaseWrongEdition }
    let mode: Mode
    private(set) var lineRequests = 0
    private(set) var wordRequests = 0
    private(set) var netEaseQueries: [String] = []
    private(set) var netEaseLyricsRequests = 0
    private(set) var netEaseLimits: [Int] = []
    var holdRecovery = false
    private(set) var pendingRecovery: CheckedContinuation<Void, Never>?

    init(mode: Mode = .recover) { self.mode = mode }

    func releaseRecovery() {
        let pending = pendingRecovery
        pendingRecovery = nil
        pending?.resume()
    }

    func request(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        let body: Any
        var status = 200
        var headers: [String: String]?
        switch (url.host, url.path) {
        case ("lrclib.net", "/api/search"):
            lineRequests += 1
            if holdRecovery && lineRequests == 2 { await withCheckedContinuation { pendingRecovery = $0 } }
            if mode == .empty || mode == .netEaseWiderSearch || mode == .netEaseWrongEdition {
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
        case ("music.163.com", "/api/search/get/web"):
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let query = items.first { $0.name == "s" }?.value ?? ""
            let limit = (items.first { $0.name == "limit" }?.value).flatMap(Int.init) ?? 0
            netEaseQueries.append(query)
            netEaseLimits.append(limit)
            if mode == .netEaseWiderSearch || mode == .netEaseWrongEdition {
                let exact = mode == .netEaseWiderSearch && query == "Synthetic Playback" && limit == 30
                var songs: [[String: Any]] = [
                    ["id": 13, "name": "Synthetic Playback", "artists": [["name": "Fixture Artist"]],
                     "album": ["name": "Fixture Album (Live)"], "duration": 100_000],
                    ["id": 14, "name": "Synthetic Playback", "artists": [["name": "Different Artist"]],
                     "album": ["name": "Fixture Album"], "duration": 100_000]
                ]
                if exact {
                    songs.append(["id": 12, "name": "Synthetic Playback", "artists": [["name": "Fixture Artist"]],
                                  "album": ["name": "Fixture Album"], "duration": 100_000])
                }
                body = ["code": 200, "result": ["songs": songs]]
            } else {
                body = ["code": 200, "result": ["songs": []]]
            }
        case ("music.163.com", "/api/song/lyric/v1"):
            precondition(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value == "12")
            netEaseLyricsRequests += 1
            body = ["code": 200, "lrc": ["lyric": "[00:04]Synthetic first\n[00:12]Synthetic second\n[00:25]Synthetic third\n[00:49]Synthetic fourth"]]
        default: preconditionFailure("Unexpected diagnostic URL")
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        return (try JSONSerialization.data(withJSONObject: body), response)
    }
}
