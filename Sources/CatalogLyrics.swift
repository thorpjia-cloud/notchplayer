import Foundation

struct CatalogLyrics: Hashable {
    let title: String
    let artist: String
    let album: String
    let duration: TimeInterval
    let appleCatalogID: Int64?

    init?(track: ArtworkState.Track, duration: TimeInterval, metadata: [String: Any],
          knownAppleCatalogID: Int64? = nil) {
        guard let reportedTitle = metadata["title"] as? String, !reportedTitle.isEmpty,
              Self.supports(track: track, metadata: metadata) else { return nil }
        title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Self.normalized(title).isEmpty, !Self.normalized(artist).isEmpty,
              title.count <= 250, artist.count <= 250, (1...3600).contains(duration) else { return nil }
        self.duration = (duration * 10).rounded() / 10
        if track.source == "com.apple.Music" {
            let rawID = metadata["uniqueIdentifier"] as? String ?? (metadata["uniqueIdentifier"] as? NSNumber)?.stringValue
            appleCatalogID = rawID.flatMap(Int64.init).flatMap { $0 > 0 ? $0 : nil } ?? knownAppleCatalogID
        } else {
            appleCatalogID = nil
        }
    }

    struct AppleLookup: Decodable {
        let results: [AppleTrack]

        func song(id: Int64) -> AppleTrack? {
            let matches = results.filter { $0.kind == "song" && $0.trackId == id }
            return matches.count == 1 ? matches.first : nil
        }
    }

    struct AppleTrack: Decodable {
        let kind: String?
        let trackId: Int64?
        let trackName: String?
        let artistName: String?
        let collectionName: String?
        let trackTimeMillis: Int?
    }

    func confirmsAppleTrack(_ track: AppleTrack) -> Bool {
        guard let title = track.trackName, let artist = track.artistName, let album = track.collectionName,
              let milliseconds = track.trackTimeMillis, !self.album.isEmpty,
              abs(Double(milliseconds) / 1000 - duration) <= 0.15 else { return false }
        return Self.normalized(title) == Self.normalized(self.title)
            && Self.normalized(artist) == Self.normalized(self.artist)
            && Self.normalized(album) == Self.normalized(self.album)
    }

    func localized(using track: AppleTrack) -> CatalogLyrics? {
        guard let title = track.trackName, let artist = track.artistName, let album = track.collectionName,
              let milliseconds = track.trackTimeMillis, abs(Double(milliseconds) / 1000 - duration) <= 0.15,
              title.count <= 250, artist.count <= 250, album.count <= 250,
              !Self.normalized(title).isEmpty, !Self.normalized(artist).isEmpty,
              !Self.normalized(album).isEmpty else { return nil }
        let fields = [(self.title, title), (self.artist, artist), (self.album, album)]
        // A storefront can use the same song title but a localized artist or album name.
        guard fields.contains(where: { Self.normalized($0.0) != Self.normalized($0.1) }) else { return nil }
        return CatalogLyrics(title: title, artist: artist, album: album, duration: duration)
    }

    private init(title: String, artist: String, album: String, duration: TimeInterval) {
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        self.album = album.trimmingCharacters(in: .whitespacesAndNewlines)
        self.duration = duration
        appleCatalogID = nil
    }

    init?(nativeNetEase recording: ArtworkState.AlbumTrack) {
        let track = recording.track
        guard track.source == ArtworkState.Track.netEaseSource, (1...3600).contains(recording.duration),
              [track.title, track.artist, track.album].allSatisfy({ $0.count <= 250 && !Self.normalized($0).isEmpty })
        else { return nil }
        self.init(title: track.title, artist: track.artist, album: track.album, duration: recording.duration)
    }

    static func supports(track: ArtworkState.Track, metadata: [String: Any], continuing: Bool = false) -> Bool {
        let source = metadata["parentApplicationBundleIdentifier"] as? String
            ?? metadata["bundleIdentifier"] as? String
            ?? (continuing ? track.source : nil)
        guard source == track.source else { return false }
        let mediaType = metadata["mediaType"] as? String
        let isMusic = mediaType == "MRMediaRemoteMediaTypeMusic"
        switch source {
        case "com.apple.Music":
            guard isMusic || (continuing && mediaType == nil) else { return false }
        case "com.spotify.client":
            let identifiers = ["contentItemIdentifier", "uniqueIdentifier"].compactMap { metadata[$0] as? String }
            let spotifyItems = identifiers.filter { $0.hasPrefix("spotify:") || $0.hasPrefix("https://open.spotify.com/") }
            if spotifyItems.isEmpty {
                guard isMusic || (continuing && mediaType == nil) else { return false }
            } else {
                guard spotifyItems.allSatisfy({ $0.hasPrefix("spotify:track:") || $0.hasPrefix("https://open.spotify.com/track/") }) else { return false }
                guard isMusic || mediaType == "kMRMediaRemoteNowPlayingInfoTypeAudio" || mediaType == nil else { return false }
            }
        default:
            return false
        }
        return true
    }

    static func canContinue(track: ArtworkState.Track, metadata: [String: Any]) -> Bool {
        if (metadata["title"] as? String)?.isEmpty != false,
           let reportedID = metadata["contentItemIdentifier"] as? String ?? metadata["uniqueIdentifier"] as? String,
           !reportedID.isEmpty, reportedID != track.id {
            return false
        }
        return supports(track: track, metadata: metadata, continuing: true)
    }

    var searchURL: URL? {
        var url = URLComponents(string: "https://lrclib.net/api/search")
        url?.queryItems = [
            URLQueryItem(name: "track_name", value: Self.credits(in: Self.remasterLabel(in: title)?.name ?? title).name),
            URLQueryItem(name: "artist_name", value: Self.credits(in: artist).name)
        ]
        return url?.url
    }

    var wordSearchURL: URL? {
        guard !album.isEmpty, let searchURL,
              var url = URLComponents(url: searchURL, resolvingAgainstBaseURL: false) else { return nil }
        url.path = "/api/v2/search"
        url.queryItems?.append(URLQueryItem(name: "album_name", value: album))
        return url.url
    }

    func netEaseSearchURL(includeArtist: Bool, limit: Int = 15) -> URL? {
        var url = URLComponents(string: "https://music.163.com/api/search/get/web")
        let searchTitle = Self.credits(in: Self.remasterLabel(in: title)?.name ?? title).name
        let query = includeArtist ? searchTitle + " " + Self.credits(in: artist).name : searchTitle
        url?.queryItems = [URLQueryItem(name: "s", value: query),
                          URLQueryItem(name: "type", value: "1"),
                          URLQueryItem(name: "limit", value: String(limit))]
        return url?.url
    }

    struct NetEaseSearch: Decodable {
        struct Results: Decodable {
            struct Song: Decodable {
                struct Name: Decodable { let name: String }
                let id: Int
                let name: String
                let artists: [Name]
                let album: Name
                let duration: Int
            }
            let songs: [Song]?
        }
        let code: Int
        let result: Results?
    }

    func bestNetEaseIDs(in songs: [NetEaseSearch.Results.Song], nativeFallback: Bool = false) -> [Int] {
        var bestRank = -1
        var ids: [Int] = []
        for song in songs {
            if nativeFallback {
                // No verified provider ID. Require the same edition and a close
                // recording length before the normal title and credit checks.
                guard Self.normalized(song.album.name) == Self.normalized(album),
                      abs(Double(song.duration) / 1000 - duration) <= 0.15 else { continue }
            }
            guard song.id > 0, let rank = matchRank(title: song.name, artist: song.artists.map(\.name).joined(separator: ", "),
                                                    album: song.album.name, duration: Double(song.duration) / 1000) else { continue }
            if rank > bestRank {
                ids = [song.id]
                bestRank = rank
            } else if rank == bestRank && !ids.contains(song.id) {
                ids.append(song.id)
            }
        }
        return ids
    }

    private func plausibleForDiagnostics(title: String, duration: TimeInterval) -> Bool {
        let expected = Self.credits(in: Self.remasterLabel(in: self.title)?.name ?? self.title).name
        let reported = Self.credits(in: Self.remasterLabel(in: title)?.name ?? title).name
        return abs(duration - self.duration) <= 0.15 && Self.normalized(reported) == Self.normalized(expected)
    }

    func hasPlausibleNetEaseCandidate(_ songs: [NetEaseSearch.Results.Song]) -> Bool {
        songs.contains { plausibleForDiagnostics(title: $0.name, duration: Double($0.duration) / 1000) }
    }

    func diagnosticCandidates(_ records: [Record], summaryOnly: Bool = false) -> (filtered: Bool, explicitlyUntimed: Bool) {
        var filtered = false
        var explicitlyUntimed = false
        for record in records {
            guard let title = record.trackName, let duration = record.duration,
                  plausibleForDiagnostics(title: title, duration: duration) else { continue }
            if record.instrumental == true
                || (!summaryOnly && record.syncedLyrics?.isEmpty != false && record.hasWordSync != true) {
                if let artist = record.artistName,
                   matchRank(title: title, artist: artist, album: record.albumName ?? "", duration: duration) != nil {
                    explicitlyUntimed = true
                }
            } else if record.syncedLyrics?.isEmpty == false || record.hasWordSync == true {
                filtered = true
            }
        }
        return (filtered, explicitlyUntimed)
    }

    struct Record: Decodable {
        let id: Int?
        let trackName: String?
        let artistName: String?
        let albumName: String?
        let duration: Double?
        let instrumental: Bool?
        let syncedLyrics: String?
        let hasWordSync: Bool?
        let lyricsfile: String?
    }

    private func rank(for record: Record) -> Int? {
        guard record.instrumental != true, let title = record.trackName, let artist = record.artistName,
              let duration = record.duration else { return nil }
        return matchRank(title: title, artist: artist, album: record.albumName ?? "", duration: duration)
    }

    func bestWordID(in records: [Record]) -> Int? {
        let candidates = records.compactMap { record -> (id: Int, albumMatches: Bool, delta: Double, rank: Int)? in
            guard record.hasWordSync == true, let id = record.id, id > 0,
                  let rank = rank(for: record), let seconds = record.duration else { return nil }
            let sameAlbum = Self.normalized(record.albumName ?? "") == Self.normalized(album)
            return (id, sameAlbum, abs(seconds - duration), rank)
        }.sorted { lhs, rhs in
            if lhs.albumMatches != rhs.albumMatches { return lhs.albumMatches }
            if lhs.delta != rhs.delta { return lhs.delta < rhs.delta }
            return lhs.rank > rhs.rank
        }
        guard let best = candidates.first else { return nil }
        // Do not pick between tracks that convey the same edition and duration evidence.
        if candidates.dropFirst().contains(where: {
            $0.id != best.id && $0.albumMatches == best.albumMatches && abs($0.delta - best.delta) < 0.005 && $0.rank == best.rank
        }) { return nil }
        return best.id
    }

    func verifiedCues(in record: Record) -> [LyricCue] {
        guard rank(for: record) != nil else { return [] }
        let parsed = record.syncedLyrics.map(LyricCue.parse) ?? []
        let lineCues = LyricCue.validatedTimeline(parsed, duration: duration)
        let timed = record.lyricsfile.map { LyricWordTiming.lyricsfile($0, duration: duration) } ?? []
        return LyricWordTiming.overlay(timed, on: lineCues)
    }

    func syncedCues(in records: [Record]) -> [LyricCue] {
        var bestRank = -1
        var bestCues: [LyricCue]?
        for record in records {
            guard let rank = rank(for: record), rank >= bestRank else { continue }
            let cues = verifiedCues(in: record)
            guard !cues.isEmpty else { continue }
            if rank > bestRank {
                bestRank = rank
                bestCues = cues
            } else if bestCues != cues {
                // Equally plausible recordings with different timed lyrics are ambiguous.
                bestCues = nil
            }
        }
        return bestCues ?? []
    }

    func netEaseCues(_ cues: [LyricCue]) -> [LyricCue] {
        let filtered = cues.filter { cue in
            cue.text.range(of: #"(?i)^(作词|作曲|编曲|混音|录音|母带|制作(?:人)?|词|曲|演唱|歌手|翻译|译者|字幕|歌词制作|produced by|written by|lyrics by|composer|songwriter|producer|arranger|lyricist|mixed by|engineered by|translation|transcribed by|synced by|artist|title)\s*[:：]"#,
                           options: .regularExpression) == nil
        }
        return LyricCue.validatedTimeline(filtered, duration: duration, minimumLines: 2)
    }

    private func matchRank(title: String, artist: String, album: String, duration: TimeInterval) -> Int? {
        let expectedTitleLabel = Self.remasterLabel(in: self.title)
        let expectedAlbumLabel = Self.remasterLabel(in: self.album)
        let foundTitleLabel = Self.remasterLabel(in: title)
        let foundAlbumLabel = Self.remasterLabel(in: album)
        let expectedLabels = [expectedTitleLabel, expectedAlbumLabel].compactMap { $0 }
        let foundLabels = [foundTitleLabel, foundAlbumLabel].compactMap { $0 }
        let expectedYears = Set(expectedLabels.flatMap(\.years))
        let foundYears = Set(foundLabels.flatMap(\.years))
        // A release may put the remaster label on the album or song. Preserve the
        // anniversary text and reject conflicting years across either field.
        guard expectedLabels.isEmpty == foundLabels.isEmpty,
              expectedYears.count <= 1, foundYears.count <= 1,
              expectedYears.isEmpty || foundYears.isEmpty || expectedYears == foundYears else { return nil }

        let expectedTitle = Self.credits(in: Self.withoutReleaseLabel(expectedTitleLabel?.name ?? self.title))
        let expectedArtist = Self.credits(in: self.artist)
        let foundTitle = Self.credits(in: Self.withoutReleaseLabel(foundTitleLabel?.name ?? title))
        let foundArtist = Self.credits(in: artist)
        guard abs(duration - self.duration) <= 2,
              Self.normalized(foundTitle.name) == Self.normalized(expectedTitle.name),
              Self.normalized(foundArtist.name) == Self.normalized(expectedArtist.name) else { return nil }

        // Storefronts can include a featured artist in the album suffix as well as
        // in the song title. That credit is separate from the album's edition name.
        let expectedAlbumCredits = Self.albumCredits(expectedAlbumLabel?.name ?? self.album)
        let foundAlbumCredits = Self.albumCredits(foundAlbumLabel?.name ?? album)
        let expectedGuests = expectedTitle.guests.union(expectedArtist.guests).union(expectedAlbumCredits.guests)
        let foundGuests = foundTitle.guests.union(foundArtist.guests).union(foundAlbumCredits.guests)
        guard expectedGuests.isEmpty || foundGuests.isEmpty || expectedGuests == foundGuests else { return nil }
        let expectedAlbum = Self.normalized(self.album)
        var albumRank = 0
        if !expectedAlbum.isEmpty {
            if Self.normalized(album) == expectedAlbum {
                albumRank = 2
            } else {
                let base = Self.normalized(expectedAlbumCredits.name)
                let candidate = Self.normalized(foundAlbumCredits.name)
                guard !base.isEmpty, candidate == base else { return nil }
                albumRank = 1
            }
        }
        let metadataRank = 3 * albumRank
            + (foundGuests == expectedGuests ? 1 : 0)
            + (Self.normalized(title) == Self.normalized(self.title) ? 1 : 0)
        // Normalization admits variants of punctuation for matching. Prefer a literal
        // title match when the stronger edition and credit evidence is otherwise tied.
        let literalTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping.lowercased()
        let expectedLiteralTitle = self.title.precomposedStringWithCanonicalMapping.lowercased()
        return 2 * metadataRank + (literalTitle == expectedLiteralTitle ? 1 : 0)
    }

    private struct RemasterLabel {
        let name: String
        let years: [String]
    }

    private static let remasterSuffix = try! NSRegularExpression(
        pattern: #"(?i)\s*[\(\[](?:(\d{4})\s*(?:[-–—]\s*)?)?remaster(?:ed)?(?:\s+(\d{4}))?[\)\]]\s*$"#
    )

    private static func remasterLabel(in text: String) -> RemasterLabel? {
        let source = text as NSString
        guard let match = remasterSuffix.firstMatch(in: text, range: NSRange(location: 0, length: source.length)) else {
            return nil
        }
        let years = (1...2).compactMap { index -> String? in
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : source.substring(with: range)
        }
        return RemasterLabel(name: source.substring(to: match.range.location), years: years)
    }

    private static func withoutReleaseLabel(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)\s*[\(\[]explicit[\)\]]\s*$"#,
                                  with: "", options: .regularExpression)
    }

    private static func credits(in text: String, albumSuffix: Bool = false) -> (name: String, guests: Set<String>) {
        let guest = #"(?:feat(?:uring)?|ft)\.?\s+[^\[\]\(\)]+"#
        let pattern = albumSuffix
            ? #"(?i)\s*[\(\[]"# + guest + #"[\)\]]\s*$"#
            : #"(?i)(?:\s*[\(\[]|\s+(?:[-–—]\s+)?)"# + guest + #"(?:[\)\]]|$)"#
        let range = text.range(of: pattern, options: .regularExpression)
        guard let range else { return (text, []) }
        let credit = text[range].replacingOccurrences(of: #"(?i)^\s*[\(\[\-–—]?\s*(?:feat(?:uring)?|ft)\.?\s+"#,
                                                       with: "", options: .regularExpression)
        let guests = credit.components(separatedBy: CharacterSet(charactersIn: ",;"))
            .map(normalized).filter { !$0.isEmpty }
        return (text.replacingCharacters(in: range, with: "").trimmingCharacters(in: .whitespaces), Set(guests))
    }

    private static func albumCredits(_ album: String) -> (name: String, guests: Set<String>) {
        let withoutEdition = withoutReleaseLabel(album).replacingOccurrences(
            of: #"(?i)\s*(?:[\(\[](?:exclusive edition|deluxe(?: edition)?|expanded edition|bonus tracks?|single|ep)[\)\]]|\s[-–—]\s*(?:single|ep))\s*$"#,
            with: "", options: .regularExpression
        )
        return credits(in: withoutEdition, albumSuffix: true)
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: #"['’‘ʼ]"#, with: "", options: .regularExpression)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
