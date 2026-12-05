import Foundation

public struct LibrarySyncSnapshot: Codable, Sendable {
    public let schemaVersion: Int
    public let exportedAt: String
    public let deviceName: String
    public let items: [MediaItem]

    public init(
        schemaVersion: Int = 1,
        exportedAt: String = ISO8601DateFormatter().string(from: Date()),
        deviceName: String = Host.current().localizedName ?? "Mac",
        items: [MediaItem]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.deviceName = deviceName
        self.items = items
    }
}

public struct CloudSyncReport: Equatable, Sendable {
    public let exportedCount: Int
    public let mergedNewCount: Int
    public let updatedCount: Int

    public init(exportedCount: Int, mergedNewCount: Int, updatedCount: Int) {
        self.exportedCount = exportedCount
        self.mergedNewCount = mergedNewCount
        self.updatedCount = updatedCount
    }
}

/// Lightweight cross-device metadata sync (iCloud Drive / WebDAV) + Kodi/Jellyfin `.nfo` XML exporter.
/// Syncs only JSON metadata, magnet references, ratings & watch progress — never GB-scale video files.
public enum CloudSyncService {
    public static let snapshotFilename = "zreel-library-snapshot.json"

    public static func defaultICloudDriveDirectory() -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let icloudDocs = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs/ZReel", isDirectory: true)
        if FileManager.default.fileExists(atPath: home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs").path) {
            return icloudDocs
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ZReel/Sync", isDirectory: true)
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
    }

    public static func exportSnapshotData(from database: LibraryDatabase) throws -> (Data, LibrarySyncSnapshot) {
        let items = try database.fetchAllMedia()
        let snapshot = LibrarySyncSnapshot(items: items)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        return (data, snapshot)
    }

    /// Merges a remote snapshot into the local SQLite database preserving local sources while syncing activities & ratings.
    public static func mergeSnapshotData(_ data: Data, into database: LibraryDatabase) throws -> CloudSyncReport {
        let snapshot = try JSONDecoder().decode(LibrarySyncSnapshot.self, from: data)
        var created = 0
        var updated = 0

        for remote in snapshot.items {
            if var local = try database.fetchMedia(id: remote.id) {
                // Merge ratings by source
                for r in remote.ratings {
                    local.ratings.removeAll { $0.source == r.source }
                    local.ratings.append(r)
                }
                // Merge sources by URI without deleting local disk paths
                let localURIs = Set(local.sources.map(\.uri))
                for s in remote.sources where !localURIs.contains(s.uri) {
                    local.sources.append(s)
                }
                // Merge playback progress (keep furthest progress)
                if remote.activity.progressSeconds > local.activity.progressSeconds {
                    local.activity.progressSeconds = remote.activity.progressSeconds
                }
                if remote.activity.userRating > 0 && local.activity.userRating == 0 {
                    local.activity.userRating = remote.activity.userRating
                }
                if remote.activity.isFavorite { local.activity.isFavorite = true }
                if local.activity.watchStatus == .none && remote.activity.watchStatus != .none {
                    local.activity.watchStatus = remote.activity.watchStatus
                }
                if local.posterURL == nil { local.posterURL = remote.posterURL }
                if local.imdbId == nil { local.imdbId = remote.imdbId }
                if local.doubanId == nil { local.doubanId = remote.doubanId }

                try database.upsertMediaItem(local)
                updated += 1
            } else {
                try database.upsertMediaItem(remote)
                created += 1
            }
        }

        return CloudSyncReport(exportedCount: 0, mergedNewCount: created, updatedCount: updated)
    }

    // MARK: - iCloud Drive / Local Sync Folder

    public static func pushToSyncFolder(_ folderURL: URL, database: LibraryDatabase) throws -> (URL, CloudSyncReport) {
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        let (data, snapshot) = try exportSnapshotData(from: database)
        let target = folderURL.appendingPathComponent(snapshotFilename)
        try data.write(to: target, options: .atomic)
        return (target, CloudSyncReport(exportedCount: snapshot.items.count, mergedNewCount: 0, updatedCount: 0))
    }

    public static func pullFromSyncFolder(_ folderURL: URL, database: LibraryDatabase) throws -> CloudSyncReport {
        let target = folderURL.appendingPathComponent(snapshotFilename)
        guard FileManager.default.fileExists(atPath: target.path) else {
            throw ZReelError.fileNotFound("未在同步目录找到 \(snapshotFilename)")
        }
        let data = try Data(contentsOf: target)
        return try mergeSnapshotData(data, into: database)
    }

    // MARK: - WebDAV Sync (Nutstore / NAS / Nextcloud)

    public static func pushToWebDAV(
        endpointURL: String,
        username: String,
        password: String,
        database: LibraryDatabase
    ) async throws -> CloudSyncReport {
        let targetURL = try resolveWebDAVSnapshotURL(endpointURL)
        let (data, snapshot) = try exportSnapshotData(from: database)

        var req = URLRequest(url: targetURL)
        req.httpMethod = "PUT"
        req.timeoutInterval = 20.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyBasicAuth(to: &req, username: username, password: password)
        req.httpBody = data

        let (_, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("WebDAV 上传失败（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        return CloudSyncReport(exportedCount: snapshot.items.count, mergedNewCount: 0, updatedCount: 0)
    }

    public static func pullFromWebDAV(
        endpointURL: String,
        username: String,
        password: String,
        database: LibraryDatabase
    ) async throws -> CloudSyncReport {
        let targetURL = try resolveWebDAVSnapshotURL(endpointURL)
        var req = URLRequest(url: targetURL)
        req.httpMethod = "GET"
        req.timeoutInterval = 20.0
        applyBasicAuth(to: &req, username: username, password: password)

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("WebDAV 拉取失败（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        return try mergeSnapshotData(data, into: database)
    }

    public static func resolveWebDAVSnapshotURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let base = URL(string: trimmed), base.scheme?.lowercased().hasPrefix("http") == true else {
            throw ZReelError.invalidParameter("WebDAV 地址必须为有效的 http(s) URL")
        }
        if base.lastPathComponent.hasSuffix(".json") {
            return base
        }
        return base.appendingPathComponent(snapshotFilename)
    }

    private static func applyBasicAuth(to req: inout URLRequest, username: String, password: String) {
        guard !username.isEmpty || !password.isEmpty else { return }
        let token = Data("\(username):\(password)".utf8).base64EncodedString()
        req.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
    }

    // MARK: - Kodi / Jellyfin Compatible .nfo XML Generator

    public static func generateNFOXML(for item: MediaItem) -> String {
        let rootTag = item.mediaType == .tv ? "tvshow" : "movie"
        var lines: [String] = [
            "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>",
            "<\(rootTag)>",
            "  <title>\(xmlEscape(item.title))</title>",
            "  <originaltitle>\(xmlEscape(item.originalTitle))</originaltitle>",
            "  <year>\(item.releaseYear)</year>",
            "  <runtime>\(item.runtimeMinutes)</runtime>",
            "  <plot>\(xmlEscape(item.overview))</plot>"
        ]
        if !item.director.isEmpty {
            lines.append("  <director>\(xmlEscape(item.director))</director>")
        }
        if let imdb = item.imdbId, !imdb.isEmpty {
            lines.append("  <uniqueid type=\"imdb\" default=\"true\">\(xmlEscape(imdb))</uniqueid>")
        }
        if let tmdb = item.tmdbId {
            lines.append("  <uniqueid type=\"tmdb\">\(tmdb)</uniqueid>")
        }
        if let douban = item.doubanId, !douban.isEmpty {
            lines.append("  <uniqueid type=\"douban\">\(xmlEscape(douban))</uniqueid>")
        }
        if !item.ratings.isEmpty {
            lines.append("  <ratings>")
            for r in item.ratings {
                lines.append("    <rating name=\"\(r.source.rawValue)\" max=\"\(r.source == .rottenTomatoes || r.source == .metacritic ? 100 : 10)\">")
                lines.append("      <value>\(String(format: "%.1f", r.score))</value>")
                lines.append("      <votes>\(r.voteCount)</votes>")
                lines.append("    </rating>")
            }
            lines.append("  </ratings>")
        }
        if item.activity.userRating > 0 {
            lines.append("  <userrating>\(item.activity.userRating * 2)</userrating>")
        }
        if let poster = item.posterURL, !poster.isEmpty {
            lines.append("  <thumb aspect=\"poster\">\(xmlEscape(poster))</thumb>")
        }
        lines.append("</\(rootTag)>")
        return lines.joined(separator: "\n") + "\n"
    }

    @discardableResult
    public static func exportNFO(for item: MediaItem, to directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeName = item.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let outURL = directory.appendingPathComponent("\(safeName) (\(item.releaseYear)).nfo")
        let xml = generateNFOXML(for: item)
        try xml.write(to: outURL, atomically: true, encoding: .utf8)
        return outURL
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
