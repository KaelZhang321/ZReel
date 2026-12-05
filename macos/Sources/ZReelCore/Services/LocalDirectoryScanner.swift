import Foundation

public struct LocalScanReport: Equatable, Sendable {
    public let scannedFiles: Int
    public let importedItems: Int
    public let skippedExisting: Int
    public let newlyImportedMediaIds: [String]

    public init(scannedFiles: Int, importedItems: Int, skippedExisting: Int, newlyImportedMediaIds: [String]) {
        self.scannedFiles = scannedFiles
        self.importedItems = importedItems
        self.skippedExisting = skippedExisting
        self.newlyImportedMediaIds = newlyImportedMediaIds
    }
}

/// Scans local/external/SMB media directories, filters out samples, parses filenames,
/// detects adjacent subtitles, and registers unique MediaItem + MediaSource entries in SQLite.
public enum LocalDirectoryScanner {
    public static let videoExtensions: Set<String> = [
        "mkv", "mp4", "mov", "avi", "ts", "m2ts", "webm", "wmv", "flv"
    ]

    public static func scan(
        directory: URL,
        into database: LibraryDatabase,
        minFileSizeBytes: Int64 = 10_000_000
    ) throws -> LocalScanReport {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else {
            throw ZReelError.fileNotFound(directory.path)
        }

        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            throw ZReelError.fileNotFound(directory.path)
        }

        var scannedFiles = 0
        var importedItems = 0
        var skippedExisting = 0
        var newIds: [String] = []
        var existingCount = (try? database.fetchAllMedia().count) ?? 0

        let palette = ["#E8A849", "#E06D35", "#D95328", "#7FA4D9", "#3DA86E", "#C97D63"]

        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            guard videoExtensions.contains(ext) else { continue }
            let lowerName = fileURL.lastPathComponent.lowercased()
            if lowerName.contains("sample") || lowerName.contains("trailer") { continue }

            let vals = try? fileURL.resourceValues(forKeys: Set(keys))
            guard vals?.isRegularFile == true else { continue }
            let fileSize = Int64(vals?.fileSize ?? 0)
            guard fileSize >= minFileSizeBytes else { continue }

            scannedFiles += 1
            let uri = fileURL.path

            if let _ = try database.findMediaBySourceURI(uri) {
                skippedExisting += 1
                continue
            }

            let parsed = MediaFilenameParser.parse(fileURL.lastPathComponent)
            let relPathComponents = fileURL.deletingLastPathComponent().pathComponents.filter { $0 != "/" }
            let parentFolders = Array(relPathComponents.suffix(3))
            let adjacentSubs = SubtitleParser.discoverAdjacentSubtitles(for: fileURL)
            let hasZhSub = parsed.hasZhSub || adjacentSubs.contains { sub in
                let n = sub.lastPathComponent.lowercased()
                return n.contains("chs") || n.contains("cht") || n.contains("zh") || n.contains("中")
            }

            let se = EpisodeOrderingService.extractSeasonAndEpisode(from: fileURL.lastPathComponent, folderPath: parentFolders)
            let inferred = EpisodeOrderingService.inferSeriesTitleAndYear(filename: fileURL.lastPathComponent, folderPath: parentFolders)
            let resolvedTitle = inferred.title.isEmpty ? parsed.cleanTitle : inferred.title
            let resolvedYear = inferred.releaseYear ?? parsed.releaseYear
            let mediaType: MediaType = (se != nil || parsed.season != nil || parsed.episode != nil) ? .tv : .movie
            let existingTV: MediaItem? = (mediaType == .tv)
                ? (try? database.fetchAllMedia()).flatMap { all in
                    all.first { $0.mediaType == .tv && $0.title.caseInsensitiveCompare(resolvedTitle) == .orderedSame }
                }
                : nil

            let mediaId = existingTV?.id ?? "local-\(UUID().uuidString.prefix(12))"
            if existingTV == nil {
                existingCount += 1
            }
            let frameCode = existingTV?.frameCode ?? String(format: "%02dA", existingCount)

            let source = MediaSource(
                id: "src-\(UUID().uuidString.prefix(12))",
                mediaId: mediaId,
                sourceType: .localFile,
                displayName: se.map { String(format: "本地剧集 · S%02dE%02d · %@", $0.season, $0.episode, parsed.resolution) } ?? "本地视频 · \(parsed.resolution)",
                uri: uri,
                fileSize: fileSize,
                resolution: parsed.resolution,
                dynamicRange: parsed.dynamicRange,
                videoCodec: parsed.videoCodec,
                audioCodec: parsed.audioCodec,
                hasZhSub: hasZhSub,
                isAvailable: true
            )

            var episodes = existingTV?.episodes ?? []
            if let se {
                let ep = Episode(
                    id: "\(mediaId)-s\(se.season)e\(se.episode)",
                    mediaId: mediaId,
                    seasonNumber: se.season,
                    episodeNumber: se.episode,
                    title: fileURL.deletingPathExtension().lastPathComponent,
                    sourceType: .localFile,
                    uri: uri,
                    fileSize: fileSize
                )
                episodes.removeAll { $0.id == ep.id }
                episodes.append(ep)
                episodes = EpisodeOrderingService.sortEpisodes(episodes)
            }

            if var tvItem = existingTV {
                tvItem.sources.append(source)
                tvItem.episodes = episodes
                try database.upsertMediaItem(tvItem)
                importedItems += 1
                continue
            }

            let item = MediaItem(
                id: mediaId,
                frameCode: frameCode,
                mediaType: mediaType,
                title: resolvedTitle,
                originalTitle: fileURL.deletingPathExtension().lastPathComponent,
                releaseYear: resolvedYear ?? 2024,
                runtimeMinutes: mediaType == .tv ? 50 : 120,
                director: "",
                overview: "本地目录扫描入库：\(fileURL.lastPathComponent)\(adjacentSubs.isEmpty ? "" : "（自动发现 \(adjacentSubs.count) 份外挂字幕）")",
                accentHex: palette[existingCount % palette.count],
                matchConfidence: 72,
                sources: [source],
                episodes: episodes,
                activity: UserActivity(mediaId: mediaId, isFavorite: false, watchStatus: .none)
            )

            try database.upsertMediaItem(item)
            importedItems += 1
            newIds.append(mediaId)
        }

        try database.upsertWatchedDirectory(WatchedDirectory(path: directory.path))
        return LocalScanReport(
            scannedFiles: scannedFiles,
            importedItems: importedItems,
            skippedExisting: skippedExisting,
            newlyImportedMediaIds: newIds
        )
    }
}
