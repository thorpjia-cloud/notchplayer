import Foundation

final class LyricHealthMonitor {
    enum Lookup: String, Encodable {
        case waiting, requesting, retrying, noMatch, unverifiedEmpty, filteredCandidates, loaded
    }

    enum Source: String, Encodable { case appleMusic, spotify, netEase, unknown }
    enum Provider: String, Encodable { case lrclib, netEase, appleCatalog }
    enum Stage: String, Encodable {
        case timeout, temporarilyUnavailable, rateLimited, invalidResponse, unavailable
        case noCandidate, rejectedCandidate, noTimedLyrics, missingNativeID, incompleteMetadata
    }

    enum Reason: String, Encodable {
        case slowLookup, filteredCandidates, lostTimeline, staleTrack, stalledLine
    }

    enum Recovery: String, Encodable {
        case retryLookup, restoreTimeline, discardStale, refreshLine
    }

    struct Sample {
        let track: UUID?
        let eligible: Bool
        let position: TimeInterval
        let lookup: Lookup
        let ready: Bool
        let showingText: Bool
        let expectsText: Bool
        let hasReference: Bool
        let matchesTimeline: Bool
        let stale: Bool
        let nextCueCheck: Date?
        let recoveryAllowedAt: Date
        var source: Source = .unknown
        var provider: Provider?
        var stage: Stage?
    }

    struct Decision {
        var wake: Date?
        var recovery: Recovery?
    }

    private struct Episode {
        let id = UUID()
        let reason: Reason
        let detected: Date
        var source: Source = .unknown
        var provider: Provider?
        var stage: Stage?
        var attempted: Date?
    }

    private let journal: LyricHealthJournal?
    private var currentTrack: UUID?
    private var start: (time: Date, position: TimeInterval)?
    private var lastEligible: Date?
    private var shown = false
    private var mismatchSince: Date?
    private var lostSince: Date?
    private var episode: Episode?
    private var reported = Set<Reason>()
    private var attempts = 0
    private var countedUnknown = false
    private let lookupGrace: TimeInterval
    private let lineGrace: TimeInterval

    static func preview(bundle: Bundle = .main) -> LyricHealthMonitor? {
        guard bundle.object(forInfoDictionaryKey: "NotchplayerLyricMonitorPreview") as? Bool == true else { return nil }
        let iso = ISO8601DateFormatter()
        // The Shanghai trial window is [2026-12-28 00:00, 2027-01-11 16:30).
        let trial = DateInterval(start: iso.date(from: "2026-12-27T16:00:00Z")!,
                                 end: iso.date(from: "2027-01-11T08:30:00Z")!)
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/notchplayer", isDirectory: true)
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        return LyricHealthMonitor(journal: LyricHealthJournal(directory: directory, version: version, trial: trial))
    }

    init(journal: LyricHealthJournal? = nil, lookupGrace: TimeInterval = 30, lineGrace: TimeInterval = 0.45) {
        self.journal = journal
        self.lookupGrace = lookupGrace
        self.lineGrace = lineGrace
    }

    func evaluate(_ sample: Sample, at now: Date) -> Decision {
        let recorder = journal.flatMap { $0.active(at: now) ? $0 : nil }
        if let recorder {
            if sample.eligible { lastEligible = now }
            recorder.status(at: now, eligible: sample.eligible, lastEligible: lastEligible)
        }

        if currentTrack != sample.track || !sample.eligible {
            if let episode {
                record("interrupted", episode, sample, now, track: currentTrack)
                // A pause or a hidden panel can interrupt the wait before a native
                // timeout recovery is dispatched. Keep the unused attempt available.
                if currentTrack == sample.track, episode.reason == .slowLookup, episode.source == .netEase,
                   episode.stage == .timeout, episode.attempted == nil {
                    reported.remove(.slowLookup)
                }
            }
            episode = nil
            start = nil
            mismatchSince = nil
            lostSince = nil
            if currentTrack != sample.track {
                currentTrack = sample.track
                shown = false
                reported.removeAll()
                attempts = 0
                countedUnknown = false
            }
        }
        guard sample.eligible, sample.track != nil else { return Decision() }
        if start.map({ sample.position + 0.5 < $0.position }) ?? true { start = (now, sample.position) }
        if sample.ready && sample.showingText && sample.matchesTimeline && !sample.stale { shown = true }

        let lost = shown && !sample.ready && sample.hasReference && sample.expectsText
        lostSince = lost ? lostSince ?? now : nil
        let mismatch = sample.ready && !sample.matchesTimeline
        mismatchSince = mismatch ? mismatchSince ?? now : nil
        let lineDeadline = mismatchSince?.addingTimeInterval(lineGrace)
        let lookupDeadline = start?.time.addingTimeInterval(lookupGrace)
        let lossDeadline = lostSince?.addingTimeInterval(1)

        var wake = recorder?.nextActivityCheck(after: now)
        if let nextCueCheck = sample.nextCueCheck { wake = min(wake ?? nextCueCheck, nextCueCheck) }
        if let lineDeadline, lineDeadline > now { wake = min(wake ?? lineDeadline, lineDeadline) }
        if let lossDeadline, lossDeadline > now { wake = min(wake ?? lossDeadline, lossDeadline) }
        let unknownEmpty = recorder != nil && sample.lookup == .unverifiedEmpty && !countedUnknown
        let needsLookup = !sample.ready && !sample.hasReference
            && sample.lookup != .noMatch && sample.lookup != .unverifiedEmpty
        if needsLookup || unknownEmpty, let lookupDeadline, lookupDeadline > now {
            wake = min(wake ?? lookupDeadline, lookupDeadline)
        }
        if unknownEmpty, let start, let lookupDeadline, lookupDeadline <= now, sample.position > start.position + 0.25 {
            countedUnknown = true
            recorder?.status(at: now, eligible: true, lastEligible: lastEligible, countUnknownEmpty: true)
        }

        if let pending = episode {
            let verifiedTimeline = sample.ready && sample.hasReference && sample.matchesTimeline && !sample.stale
            if verifiedTimeline {
                if sample.expectsText && sample.showingText {
                    record("recovered", pending, sample, now)
                    episode = nil
                } else {
                    let expires = (pending.attempted ?? pending.detected).addingTimeInterval(45)
                    if now < expires { return Decision(wake: min(wake ?? expires, expires)) }
                    record("timelineReadyInGap", pending, sample, now)
                    episode = nil
                }
            } else if (sample.lookup == .noMatch || sample.lookup == .unverifiedEmpty) && !sample.hasReference {
                record("noVerifiedLyrics", pending, sample, now)
                episode = nil
            } else if let attempted = pending.attempted {
                let expires = attempted.addingTimeInterval(45)
                if now >= expires {
                    record("unresolved", pending, sample, now)
                    episode = nil
                } else {
                    return Decision(wake: min(wake ?? expires, expires))
                }
            }
        }

        if episode == nil {
            let issue: Reason?
            if sample.stale { issue = .staleTrack }
            else if let lossDeadline, lossDeadline <= now { issue = .lostTimeline }
            else if let lineDeadline, lineDeadline <= now { issue = .stalledLine }
            else if needsLookup, let start, let lookupDeadline, lookupDeadline <= now, sample.position > start.position + 0.25 {
                issue = sample.lookup == .filteredCandidates ? .filteredCandidates : .slowLookup
            } else { issue = nil }
            if let issue, reported.insert(issue).inserted {
                let event = Episode(reason: issue, detected: now, source: sample.source, provider: sample.provider, stage: sample.stage)
                episode = event
                record("anomaly", event, sample, now)
            }
        }

        guard var pending = episode, pending.attempted == nil else { return Decision(wake: wake) }
        let recovery: Recovery
        switch pending.reason {
        case .slowLookup, .filteredCandidates: recovery = .retryLookup
        case .lostTimeline: recovery = .restoreTimeline
        case .staleTrack: recovery = .discardStale
        case .stalledLine: recovery = .refreshLine
        }
        let allowedAt = recovery == .retryLookup ? sample.recoveryAllowedAt : now
        let expires = pending.detected.addingTimeInterval(90)
        if attempts >= 2 || now >= expires {
            record("unresolved", pending, sample, now)
            episode = nil
            return Decision(wake: wake)
        }
        if allowedAt > now {
            let checkAt = min(allowedAt, expires)
            return Decision(wake: min(wake ?? checkAt, checkAt))
        }
        attempts += 1
        pending.attempted = now
        episode = pending
        record("recoveryAttempt", pending, sample, now, action: recovery)
        return Decision(wake: now.addingTimeInterval(45), recovery: recovery)
    }

    private func record(_ event: String, _ episode: Episode, _ sample: Sample, _ date: Date, track: UUID? = nil,
                        action: Recovery? = nil) {
        guard let journal, journal.active(at: date) else { return }
        journal.event(.init(time: date, version: journal.version, event: event, trackID: track ?? sample.track,
                            episodeID: episode.id, reason: episode.reason, lookup: sample.lookup, ready: sample.ready,
                            expectsText: sample.expectsText, showingText: sample.showingText, action: action,
                            source: episode.source, provider: episode.provider, stage: episode.stage))
    }
}

final class LyricHealthJournal {
    struct Event: Encodable {
        let time: Date
        let version: String
        let event: String
        let trackID: UUID?
        let episodeID: UUID
        let reason: LyricHealthMonitor.Reason
        let lookup: LyricHealthMonitor.Lookup
        let ready: Bool
        let expectsText: Bool
        let showingText: Bool
        let action: LyricHealthMonitor.Recovery?
        var source: LyricHealthMonitor.Source = .unknown
        var provider: LyricHealthMonitor.Provider?
        var stage: LyricHealthMonitor.Stage?
    }

    private struct Status: Encodable {
        let enabled: Bool = true
        let version: String
        let trialStart: Date
        let trialEnd: Date
        let lastObservedAt: Date
        let lastEligibleAt: Date?
        let eligible: Bool
        let activityDays: [String]
        let unknownEmptyByDay: [String: Int]
    }

    private struct PreviousStatus: Decodable {
        let lastEligibleAt: Date?
        let activityDays: [String]?
        let unknownEmptyByDay: [String: Int]?
    }

    let version: String
    private let directory: URL
    private let trial: DateInterval
    private let limit: Int
    private let queue = DispatchQueue(label: "notchplayer.lyric-health-journal", qos: .utility)
    private let now: () -> Date
    private var lastStatus: (date: Date, eligible: Bool)?
    private static let shanghai: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return calendar
    }()

    func active(at date: Date) -> Bool { date >= trial.start && date < trial.end }

    func nextActivityCheck(after date: Date) -> Date? {
        guard let midnight = Self.shanghai.dateInterval(of: .day, for: date)?.end, active(at: midnight) else { return nil }
        return midnight
    }

    init(directory: URL, version: String, trial: DateInterval, limit: Int = 64 * 1024, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.version = version
        self.trial = trial
        self.limit = limit
        self.now = now
    }

    func status(at date: Date, eligible: Bool, lastEligible: Date?, countUnknownEmpty: Bool = false) {
        guard active(at: date) else { return }
        if !countUnknownEmpty, let lastStatus, lastStatus.eligible == eligible, date.timeIntervalSince(lastStatus.date) < 15 * 60,
           Self.shanghai.isDate(date, inSameDayAs: lastStatus.date) { return }
        lastStatus = (date, eligible)
        enqueue(date) { [self] encoder in
            let destination = directory.appendingPathComponent("lyrics-monitor-status.json")
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let previous = (try? Data(contentsOf: destination)).flatMap { try? decoder.decode(PreviousStatus.self, from: $0) }
            let latestUse = [lastEligible, previous?.lastEligibleAt].compactMap { $0 }.max()
            var days = Set(previous?.activityDays ?? [])
            var unknownEmpty = previous?.unknownEmptyByDay ?? [:]
            if let lastEligible {
                let parts = Self.shanghai.dateComponents([.year, .month, .day], from: lastEligible)
                if let year = parts.year, let month = parts.month, let day = parts.day {
                    let key = String(format: "%04d-%02d-%02d", year, month, day)
                    days.insert(key)
                    if countUnknownEmpty { unknownEmpty[key, default: 0] += 1 }
                }
            }
            let activityDays = Array(days.sorted().suffix(16))
            let status = Status(version: version, trialStart: trial.start, trialEnd: trial.end,
                                lastObservedAt: date, lastEligibleAt: latestUse, eligible: eligible,
                                activityDays: activityDays, unknownEmptyByDay: unknownEmpty.filter { activityDays.contains($0.key) })
            let data = try encoder.encode(status)
            try data.write(to: destination, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
        }
    }

    func event(_ event: Event) {
        enqueue(event.time) { [self] encoder in
            var line = try encoder.encode(event)
            line.append(10)
            try append(line)
        }
    }

    private func enqueue(_ date: Date, write: @escaping (JSONEncoder) throws -> Void) {
        guard active(at: date) else { return }
        queue.async { [self] in
            guard active(at: now()) else { return }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try write(encoder)
            } catch {
                // Diagnostic I/O must never affect the lyric player.
            }
        }
    }

    private func append(_ data: Data) throws {
        guard data.count <= limit else { return }
        let fm = FileManager.default
        func file(_ index: Int) -> URL {
            directory.appendingPathComponent(index == 0 ? "lyrics-monitor.jsonl" : "lyrics-monitor.\(index).jsonl")
        }
        let first = file(0)
        let size = (try? fm.attributesOfItem(atPath: first.path)[.size] as? NSNumber)?.intValue ?? 0
        if size + data.count > limit {
            if fm.fileExists(atPath: file(3).path) { try fm.removeItem(at: file(3)) }
            for index in (0...2).reversed() where fm.fileExists(atPath: file(index).path) {
                try fm.moveItem(at: file(index), to: file(index + 1))
            }
        }
        if !fm.fileExists(atPath: first.path) {
            guard fm.createFile(atPath: first.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return }
        }
        let handle = try FileHandle(forWritingTo: first)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    func flush() { queue.sync {} }
}
