import AppKit
import Darwin
import Foundation
import ImageIO
import SQLite3

final class HighResolutionArtwork {
    private var task: Task<Void, Never>?
    private let database: URL?
    private let session: URLSession
    init(database: URL? = nil, session: URLSession = .shared) { self.database = database; self.session = session }
    private static let cache: NSCache<NSString, NSData> = {
        let c = NSCache<NSString, NSData>(); c.countLimit = 24; c.totalCostLimit = 16 * 1024 * 1024; return c
    }()
    func cancel() { task?.cancel(); task = nil }

    func resolve(track: ArtworkState.Track, reference: Data, duration: Double, completion: @escaping (Data) -> Void) {
        cancel()
        guard track.source == "com.netease.163music", Self.pixels(reference) < 312 else { return }
        let database = self.database
        task = Task { @MainActor in
            let candidates = await Task.detached(priority: .utility) { Self.sources(track: track, duration: duration, database: database) }.value
            guard !Task.isCancelled else { return }
            for url in candidates {
                do {
                    let data: Data
                    if let cached = Self.cache.object(forKey: url.absoluteString as NSString) { data = cached as Data }
                    else {
                        var request = URLRequest(url: url); request.timeoutInterval = 8
                        let (download, response) = try await session.data(for: request)
                        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                              let final = http.url, Self.trusted(final), download.count <= 10 * 1024 * 1024 else { continue }
                        data = download
                    }
                    guard !Task.isCancelled else { return }
                    let matches = await Task.detached(priority: .utility) {
                        Self.pixels(data) >= 312 && Self.sameArtwork(data, reference)
                    }.value
                    guard !Task.isCancelled, matches else { continue }
                    Self.cache.setObject(data as NSData, forKey: url.absoluteString as NSString, cost: data.count)
                    completion(data); return
                } catch { if Task.isCancelled { return } }
            }
        }
    }
    static func pixels(_ data: Data) -> Int {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return 0 }
        return min(p[kCGImagePropertyPixelWidth] as? Int ?? 0, p[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }
    static func trusted(_ url: URL) -> Bool {
        url.scheme == "https" && (url.host?.hasSuffix(".music.126.net") == true) && url.user == nil && url.password == nil
    }
    // Compare actual image content as well as track metadata before accepting a provider URL.
    static func sameArtwork(_ a: Data, _ b: Data) -> Bool {
        func sample(_ data: Data) -> [UInt8]? {
            guard let s = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 32, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
            var bytes = [UInt8](repeating: 0, count: 16 * 16 * 4)
            let ok = bytes.withUnsafeMutableBytes { p -> Bool in
                guard let c = CGContext(data: p.baseAddress, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                c.interpolationQuality = .high; c.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16)); return true
            }
            return ok ? bytes : nil
        }
        guard let x = sample(a), let y = sample(b) else { return false }
        let error = x.indices.filter { $0 % 4 != 3 }.reduce(0.0) { $0 + abs(Double(x[$1]) - Double(y[$1])) }
        return error / Double(16 * 16 * 3 * 255) < 0.065
    }
    static func sources(track: ArtworkState.Track, duration: Double, database: URL? = nil) -> [URL] {
        let matches = matchingTracks(track: track, duration: duration, database: database, verifyIdentity: false)
        let albums = (matches ?? []).compactMap { $0["album"] as? [String: Any] }
        let urls = albums.compactMap { album -> URL? in
            guard let raw = album["picUrl"] as? String, var components = URLComponents(string: raw) else { return nil }
            components.scheme = "https"; components.query = "param=600y600"; components.fragment = nil
            guard let url = components.url, trusted(url) else { return nil }
            return url
        }
        return Set(urls).sorted { $0.absoluteString < $1.absoluteString }
    }

    enum AlbumComparison: String {
        case same, different, unverified
    }

    func compareAlbums(for handoff: ArtworkState.AlbumHandoff) async -> AlbumComparison {
        let database = self.database
        return await Task.detached(priority: .utility) {
            Self.compareAlbums(for: handoff, database: database)
        }.value
    }

    static func compareAlbums(for handoff: ArtworkState.AlbumHandoff, database: URL? = nil) -> AlbumComparison {
        func albumID(for recording: ArtworkState.AlbumTrack) -> String? {
            guard let matches = matchingTracks(track: recording.track, duration: recording.duration,
                                               database: database, verifyIdentity: true) else { return nil }
            return uniqueID(in: matches) { item in
                (item["album"] as? [String: Any])?["id"]
            }
        }
        guard let previous = albumID(for: handoff.previous), let current = albumID(for: handoff.current) else {
            return .unverified
        }
        return previous == current ? .same : .different
    }

    static func netEaseTrackID(track: ArtworkState.Track, duration: Double, database: URL? = nil) -> String? {
        guard track.source == ArtworkState.Track.netEaseSource else { return nil }
        if let id = track.providerTrackID { return id }
        guard let matches = matchingTracks(track: track, duration: duration, database: database,
                                           verifyIdentity: true, allowPrimaryArtistForLyrics: true) else { return nil }
        let exactArtist = matches.filter {
            ($0["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: "/") == track.artist
        }
        // NetEase sometimes reports just the lead artist for a collaboration. The
        // relaxed candidates already require the exact reported album and lead artist.
        if exactArtist.isEmpty { return uniqueID(in: matches) { $0["id"] } }
        guard let ids = validatedIDs(in: exactArtist, value: { $0["id"] }), let first = ids.first else { return nil }
        if Set(ids).count == 1 { return first }

        // The same recording can appear on several releases. Use an explicit album
        // only to break a tie between already verified recordings.
        guard !track.album.isEmpty else { return nil }
        let sameAlbum = exactArtist.filter { ($0["album"] as? [String: Any])?["name"] as? String == track.album }
        return uniqueID(in: sameAlbum) { $0["id"] }
    }

    private static func uniqueID(in matches: [[String: Any]], value: ([String: Any]) -> Any?) -> String? {
        guard let ids = validatedIDs(in: matches, value: value), Set(ids).count == 1 else { return nil }
        return ids.first
    }

    private static func validatedIDs(in matches: [[String: Any]], value: ([String: Any]) -> Any?) -> [String]? {
        let ids = matches.compactMap { item -> String? in
            guard let raw = value(item) else { return nil }
            let id = String(describing: raw)
            return !id.isEmpty && id != "0" && id.utf8.allSatisfy { (48...57).contains($0) } ? id : nil
        }
        return ids.count == matches.count ? ids : nil
    }

    private static func matchingTracks(track: ArtworkState.Track, duration: Double, database: URL?,
                                       verifyIdentity: Bool, allowPrimaryArtistForLyrics: Bool = false) -> [[String: Any]]? {
        let location = database ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.netease.163music/Documents/storage/sqlite_storage.sqlite3")
        var db: OpaquePointer?
        guard sqlite3_open_v2(location.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else { if db != nil { sqlite3_close(db) }; return [] }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 100)
        let deadline = UnsafeMutablePointer<TimeInterval>.allocate(capacity: 1)
        deadline.initialize(to: Date.timeIntervalSinceReferenceDate + 0.4)
        sqlite3_progress_handler(db, 1000, { pointer in
            guard let pointer else { return 1 }
            return Date.timeIntervalSinceReferenceDate > pointer.assumingMemoryBound(to: TimeInterval.self).pointee ? 1 : 0
        }, deadline)
        defer { sqlite3_progress_handler(db, 0, nil, nil); deadline.deinitialize(count: 1); deadline.deallocate() }
        var matches: [[String: Any]] = []
        let id = verifyIdentity ? track.providerTrackID : track.id
        let trackID = id.flatMap { !$0.isEmpty && $0.allSatisfy(\.isNumber) ? $0 : nil }
        guard !track.artist.isEmpty, duration > 0 || (verifyIdentity && trackID != nil) else { return nil }
        // Album identity uses each recording's exact title, artist and duration (or stable ID).
        // The reported album name can still be the previous song's, so it is not an identity filter.
        for (table, ordering, limit) in [("historyTracks", " ORDER BY playtime DESC", 16), ("dbTrack", "", 24)] {
            let query = "SELECT jsonStr FROM \(table) WHERE json_extract(jsonStr, '$.name') = ?\(ordering) LIMIT \(limit)"
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
                if verifyIdentity { return nil }
                continue
            }
            defer { sqlite3_finalize(statement) }
            _ = track.title.withCString { sqlite3_bind_text(statement, 1, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            var rows = 0
            var status = sqlite3_step(statement)
            while status == SQLITE_ROW {
                rows += 1
                defer { status = sqlite3_step(statement) }
                guard let text = sqlite3_column_text(statement, 0), let data = String(cString: text).data(using: .utf8),
                      let item = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      item["name"] as? String == track.title,
                      let album = item["album"] as? [String: Any],
                      let artists = item["artists"] as? [[String: Any]],
                      let milliseconds = item["duration"] as? NSNumber,
                      duration <= 0 || abs(milliseconds.doubleValue / 1000 - duration) < 2 else { continue }
                let names = artists.compactMap { $0["name"] as? String }
                let exactArtist = names.joined(separator: "/") == track.artist
                let primaryArtist = allowPrimaryArtistForLyrics && !track.album.isEmpty
                    && album["name"] as? String == track.album
                    && names.count == artists.count && names.count > 1 && names.first == track.artist
                guard exactArtist || primaryArtist else { continue }
                if let trackID, String(describing: item["id"] ?? "") != trackID { continue }
                if !verifyIdentity {
                    guard !track.album.isEmpty, album["name"] as? String == track.album,
                          let raw = album["picUrl"] as? String, var url = URLComponents(string: raw) else { continue }
                    url.scheme = "https"
                    guard let candidate = url.url, trusted(candidate) else { continue }
                }
                matches.append(item)
            }
            if verifyIdentity {
                // A capped or interrupted scan cannot establish that the match is unique.
                if status != SQLITE_DONE || rows == limit { return nil }
            } else if !matches.isEmpty { break }
        }
        return matches
    }
}

enum NetEasePlaybackCache {
    struct Playback: Equatable, Sendable {
        let pid: pid_t
        var item: String
        let startedAt: Date

        init?(metadata: [String: Any], now: Date) {
            guard metadata["bundleIdentifier"] as? String == ArtworkState.Track.netEaseSource,
                  metadata["playing"] as? Bool == true,
                  let pid = (metadata["processIdentifier"] as? NSNumber).flatMap({ pid_t(exactly: $0.int64Value) }), pid > 0,
                  let item = metadata["contentItemIdentifier"] as? String, !item.isEmpty,
                  let elapsed = (metadata["elapsedTimeMicros"] as? NSNumber)?.doubleValue, (0...2_000_000).contains(elapsed),
                  let timestamp = (metadata["timestampEpochMicros"] as? NSNumber)?.doubleValue, timestamp.isFinite, timestamp > 0,
                  let rate = (metadata["playbackRate"] as? NSNumber)?.doubleValue, (0.25...4).contains(rate) else { return nil }
            let reportedAt = Date(timeIntervalSince1970: timestamp / 1_000_000)
            let age = now.timeIntervalSince(reportedAt)
            guard age >= -3 else { return nil }
            if age > 3 {
                // After a listener reconnect, macOS may replay the original start frame.
                // Accept it only while its extrapolated playhead is still inside this track.
                guard let duration = (metadata["durationMicros"] as? NSNumber)?.doubleValue,
                      (1_000_000...3_600_000_000).contains(duration),
                      elapsed + age * rate * 1_000_000 < duration else { return nil }
            }
            self.pid = pid
            self.item = item
            startedAt = reportedAt.addingTimeInterval(-elapsed / (rate * 1_000_000))
        }
    }

    struct Reader: Sendable {
        let id: Int
        let descriptor: Int32
        let device: UInt32
        let inode: UInt64
        let birthSeconds: Int64
        let birthNanoseconds: Int64
        let offset: Int64

        var createdAt: Date {
            Date(timeIntervalSince1970: Double(birthSeconds) + Double(birthNanoseconds) / 1_000_000_000)
        }

        func isSameFile(as other: Reader) -> Bool {
            id == other.id && descriptor == other.descriptor && device == other.device && inode == other.inode
                && birthSeconds == other.birthSeconds && birthNanoseconds == other.birthNanoseconds
        }
    }

    struct Snapshot: Sendable {
        let launchDate: Date?
        let readers: [Reader]
        let completeForComparison: Bool
    }

    enum Verification: Equatable {
        case verified(Int)
        case waitingForMovement
        case rejected
    }

    static func verify(candidates: Set<Int>, latest: Snapshot, previous: Snapshot?, startedAt: Date) -> Verification {
        guard (2...30).contains(candidates.count), let current = latest.readers.first,
              candidates.contains(current.id), latest.readers.allSatisfy({ $0.id == current.id }) else { return .rejected }
        if latest.readers.contains(where: { $0.offset > 0 && (-1.25...2).contains($0.createdAt.timeIntervalSince(startedAt)) }) {
            return .verified(current.id)
        }
        guard latest.completeForComparison, latest.readers.count == 1, let launchedAt = latest.launchDate,
              current.device != 0, current.inode != 0, current.birthSeconds > 0, current.offset > 0,
              current.createdAt.timeIntervalSince(startedAt) < -1.25 else { return .rejected }
        guard let previous else { return .waitingForMovement }
        guard previous.launchDate == launchedAt, previous.completeForComparison, previous.readers.count == 1,
              let prior = previous.readers.first, prior.offset > 0, current.isSameFile(as: prior),
              current.offset >= prior.offset else { return .rejected }
        return current.offset > prior.offset ? .verified(current.id) : .waitingForMovement
    }

    static func snapshot(playback: Playback) -> Snapshot? {
        guard let app = NSRunningApplication(processIdentifier: playback.pid), !app.isTerminated,
              app.bundleIdentifier == ArtworkState.Track.netEaseSource else { return nil }
        let pid = playback.pid
        let reportedSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        let stride = MemoryLayout<proc_fdinfo>.stride
        guard reportedSize > 0, Int(reportedSize) < 4096 * stride else { return nil }
        var descriptors = Array(repeating: proc_fdinfo(), count: min(4096, Int(reportedSize) / stride + 32))
        let bytes = descriptors.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard bytes > 0, Int(bytes) < descriptors.count * stride, Int(bytes) % stride == 0 else { return nil }

        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.netease.163music/Caches/online_play_cache").path + "/"
        var readers: [Reader] = []
        var completeForComparison = true
        for descriptor in descriptors.prefix(Int(bytes) / stride) where descriptor.proc_fdtype == PROX_FDTYPE_VNODE {
            var file = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDVNODEPATHINFO, &file, size) == size else {
                completeForComparison = false
                continue
            }
            // Inspect descriptor metadata only. A write-only prefetch cannot prove playback.
            let flags = file.pfi.fi_openflags
            guard flags & UInt32(FREAD) != 0 else { continue }
            let path = withUnsafeBytes(of: &file.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard path.hasPrefix(directory), path.hasSuffix(".uc!") || path.hasSuffix(".uc") else { continue }
            guard flags & UInt32(FWRITE) == 0 else {
                completeForComparison = false
                continue
            }
            let name = path.dropFirst(directory.count)
            guard !name.contains("/"), let separator = name.range(of: "-_-_"),
                  let id = Int(name[..<separator.lowerBound]), id > 0 else { return nil }
            let stats = file.pvip.vip_vi.vi_stat
            readers.append(Reader(id: id, descriptor: descriptor.proc_fd, device: stats.vst_dev, inode: stats.vst_ino,
                                  birthSeconds: stats.vst_birthtime, birthNanoseconds: stats.vst_birthtimensec,
                                  offset: file.pfi.fi_offset))
        }
        guard !app.isTerminated else { return nil }
        return Snapshot(launchDate: app.launchDate, readers: readers, completeForComparison: completeForComparison)
    }
}
