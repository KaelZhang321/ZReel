import Foundation

public enum ZReelError: LocalizedError, Sendable {
    case databaseOpenFailed(String)
    case sqlExecutionFailed(String)
    case invalidParameter(String)
    case fileNotFound(String)
    case bencodeInvalid(String)
    case networkError(String)
    case sidecarUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .databaseOpenFailed(let msg): return "无法打开 ZReel 电影库：\(msg)"
        case .sqlExecutionFailed(let msg): return "数据库执行失败：\(msg)"
        case .invalidParameter(let msg): return "参数无效：\(msg)"
        case .fileNotFound(let msg): return "文件或目录不存在：\(msg)"
        case .bencodeInvalid(let msg): return "种子解析失败：\(msg)"
        case .networkError(let msg): return "网络请求失败：\(msg)"
        case .sidecarUnavailable(let msg): return "流媒体引擎不可用：\(msg)"
        }
    }
}

public enum MediaType: String, Codable, CaseIterable, Sendable {
    case movie
    case tv
    case comic

    public var displayName: String {
        switch self {
        case .movie: return "电影"
        case .tv: return "剧集"
        case .comic: return "漫画"
        }
    }
}

public enum SourceType: String, Codable, CaseIterable, Sendable {
    case localFile = "local_file"
    case magnet
    case torrent
    case cloud115 = "cloud_115"
    case hlsStream = "hls_stream"
    case zipComic = "zip_comic"
}

public enum WatchStatus: String, Codable, CaseIterable, Sendable {
    case none
    case wanted
    case watching
    case watched

    public var displayName: String {
        switch self {
        case .none: return "未标记"
        case .wanted: return "想看"
        case .watching: return "在看"
        case .watched: return "已看"
        }
    }
}

public enum RatingSource: String, Codable, CaseIterable, Sendable {
    case imdb
    case douban
    case tmdb
    case rottenTomatoes = "rt"
    case metacritic
}

public struct ExternalRating: Identifiable, Hashable, Codable, Sendable {
    public var id: String { "\(mediaId)_\(source.rawValue)" }
    public var mediaId: String
    public var source: RatingSource
    public var score: Double
    public var voteCount: Int
    public var syncedAt: String

    public init(
        mediaId: String,
        source: RatingSource,
        score: Double,
        voteCount: Int = 0,
        syncedAt: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.mediaId = mediaId
        self.source = source
        self.score = score
        self.voteCount = voteCount
        self.syncedAt = syncedAt
    }

    public var formattedVotes: String {
        if voteCount >= 1_000_000 {
            return String(format: "%.1fM", Double(voteCount) / 1_000_000.0)
        } else if voteCount >= 1_000 {
            return "\(voteCount / 1_000)k"
        }
        return "\(voteCount)"
    }
}

public struct MediaSource: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var mediaId: String
    public var sourceType: SourceType
    public var displayName: String
    public var uri: String
    public var infoHash: String?
    public var fileIndex: Int
    public var fileSize: Int64
    public var resolution: String
    public var dynamicRange: String
    public var videoCodec: String
    public var audioCodec: String
    public var hasZhSub: Bool
    public var peersCount: Int
    public var isAvailable: Bool

    public init(
        id: String = UUID().uuidString,
        mediaId: String,
        sourceType: SourceType,
        displayName: String,
        uri: String,
        infoHash: String? = nil,
        fileIndex: Int = 0,
        fileSize: Int64 = 0,
        resolution: String = "1080p",
        dynamicRange: String = "SDR",
        videoCodec: String = "HEVC",
        audioCodec: String = "AAC",
        hasZhSub: Bool = false,
        peersCount: Int = 0,
        isAvailable: Bool = true
    ) {
        self.id = id
        self.mediaId = mediaId
        self.sourceType = sourceType
        self.displayName = displayName
        self.uri = uri
        self.infoHash = infoHash
        self.fileIndex = fileIndex
        self.fileSize = fileSize
        self.resolution = resolution
        self.dynamicRange = dynamicRange
        self.videoCodec = videoCodec
        self.audioCodec = audioCodec
        self.hasZhSub = hasZhSub
        self.peersCount = peersCount
        self.isAvailable = isAvailable
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    public var technicalSummary: String {
        if sourceType == .zipComic {
            var parts = ["ZIP 漫画"]
            if !resolution.isEmpty { parts.append(resolution) }
            if fileSize > 0 { parts.append(formattedSize) }
            return parts.joined(separator: " · ")
        }
        var parts = [resolution]
        if dynamicRange != "SDR" { parts.append(dynamicRange) }
        parts.append(videoCodec)
        if !audioCodec.isEmpty { parts.append(audioCodec) }
        if fileSize > 0 { parts.append(formattedSize) }
        if sourceType == .magnet && peersCount > 0 { parts.append("\(peersCount) Peers") }
        if hasZhSub { parts.append("中字") }
        return parts.joined(separator: " · ")
    }
}

public struct UserActivity: Hashable, Codable, Sendable {
    public var mediaId: String
    public var isFavorite: Bool
    public var watchStatus: WatchStatus
    public var userRating: Int
    public var notes: String
    public var progressSeconds: Double
    public var durationSeconds: Double

    public init(
        mediaId: String,
        isFavorite: Bool = false,
        watchStatus: WatchStatus = .none,
        userRating: Int = 0,
        notes: String = "",
        progressSeconds: Double = 0,
        durationSeconds: Double = 0
    ) {
        self.mediaId = mediaId
        self.isFavorite = isFavorite
        self.watchStatus = watchStatus
        self.userRating = userRating
        self.notes = notes
        self.progressSeconds = progressSeconds
        self.durationSeconds = durationSeconds
    }

    public var formattedProgress: String? {
        guard progressSeconds > 10 else { return nil }
        let total = Int(progressSeconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }
}

public struct MediaItem: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var frameCode: String
    public var mediaType: MediaType
    public var title: String
    public var originalTitle: String
    public var releaseYear: Int
    public var runtimeMinutes: Int
    public var director: String
    public var seriesName: String
    public var pageCount: Int
    public var cast: [String]
    public var overview: String
    public var accentHex: String
    public var posterURL: String?
    public var backdropURL: String?
    public var tmdbId: Int?
    public var imdbId: String?
    public var doubanId: String?
    public var matchConfidence: Int
    public var ratings: [ExternalRating]
    public var sources: [MediaSource]
    public var episodes: [Episode]
    public var activity: UserActivity

    public init(
        id: String = UUID().uuidString,
        frameCode: String = "01A",
        mediaType: MediaType = .movie,
        title: String,
        originalTitle: String = "",
        releaseYear: Int = 2024,
        runtimeMinutes: Int = 120,
        director: String = "",
        seriesName: String = "",
        pageCount: Int = 0,
        cast: [String] = [],
        overview: String = "",
        accentHex: String = "#E8A849",
        posterURL: String? = nil,
        backdropURL: String? = nil,
        tmdbId: Int? = nil,
        imdbId: String? = nil,
        doubanId: String? = nil,
        matchConfidence: Int = 100,
        ratings: [ExternalRating] = [],
        sources: [MediaSource] = [],
        episodes: [Episode] = [],
        activity: UserActivity? = nil
    ) {
        self.id = id
        self.frameCode = frameCode
        self.mediaType = mediaType
        self.title = title
        self.originalTitle = originalTitle
        self.releaseYear = releaseYear
        self.runtimeMinutes = runtimeMinutes
        self.director = director
        self.seriesName = seriesName
        self.pageCount = pageCount
        self.cast = cast
        self.overview = overview
        self.accentHex = accentHex
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.tmdbId = tmdbId
        self.imdbId = imdbId
        self.doubanId = doubanId
        self.matchConfidence = matchConfidence
        self.ratings = ratings
        self.sources = sources
        self.episodes = episodes
        self.activity = activity ?? UserActivity(mediaId: id)
    }

    public var imdbRating: ExternalRating? {
        ratings.first { $0.source == .imdb }
    }

    public var doubanRating: ExternalRating? {
        ratings.first { $0.source == .douban }
    }

    public var rottenTomatoesRating: ExternalRating? {
        ratings.first { $0.source == .rottenTomatoes }
    }

    public var metacriticRating: ExternalRating? {
        ratings.first { $0.source == .metacritic }
    }

    public var needsManualReview: Bool {
        matchConfidence < 85
    }
}

public struct ComicImportReport: Sendable {
    public let scannedArchiveCount: Int
    public let importedItems: [MediaItem]
    public let skippedDuplicateCount: Int
    public let skippedNonComicCount: Int
    public let errors: [String]

    public init(
        scannedArchiveCount: Int,
        importedItems: [MediaItem],
        skippedDuplicateCount: Int,
        skippedNonComicCount: Int,
        errors: [String]
    ) {
        self.scannedArchiveCount = scannedArchiveCount
        self.importedItems = importedItems
        self.skippedDuplicateCount = skippedDuplicateCount
        self.skippedNonComicCount = skippedNonComicCount
        self.errors = errors
    }

    public var summaryText: String {
        var parts = ["成功导入 \(importedItems.count) 本漫画"]
        if skippedDuplicateCount > 0 { parts.append("跳过已存在 \(skippedDuplicateCount)") }
        if skippedNonComicCount > 0 { parts.append("跳过无图片包 \(skippedNonComicCount)") }
        if !errors.isEmpty { parts.append("异常 \(errors.count)") }
        return parts.joined(separator: " · ")
    }
}

public struct ParsedMediaFilename: Hashable, Sendable {
    public var cleanTitle: String
    public var releaseYear: Int?
    public var season: Int?
    public var episode: Int?
    public var resolution: String
    public var dynamicRange: String
    public var videoCodec: String
    public var audioCodec: String
    public var hasZhSub: Bool

    public init(
        cleanTitle: String,
        releaseYear: Int? = nil,
        season: Int? = nil,
        episode: Int? = nil,
        resolution: String = "1080p",
        dynamicRange: String = "SDR",
        videoCodec: String = "H264",
        audioCodec: String = "AAC",
        hasZhSub: Bool = false
    ) {
        self.cleanTitle = cleanTitle
        self.releaseYear = releaseYear
        self.season = season
        self.episode = episode
        self.resolution = resolution
        self.dynamicRange = dynamicRange
        self.videoCodec = videoCodec
        self.audioCodec = audioCodec
        self.hasZhSub = hasZhSub
    }
}

public struct SniffedMagnet: Identifiable, Hashable, Sendable {
    public var id: String { infoHash ?? uri }
    public var uri: String
    public var rawLabel: String
    public var infoHash: String?
    public var parsed: ParsedMediaFilename
    public var sourcePageURL: String

    public init(
        uri: String,
        rawLabel: String,
        infoHash: String? = nil,
        parsed: ParsedMediaFilename,
        sourcePageURL: String = ""
    ) {
        self.uri = uri
        self.rawLabel = rawLabel
        self.infoHash = infoHash
        self.parsed = parsed
        self.sourcePageURL = sourcePageURL
    }
}

public struct IMDbOfflineRating: Equatable, Hashable, Sendable {
    public let tconst: String
    public let averageRating: Double
    public let numVotes: Int

    public init(tconst: String, averageRating: Double, numVotes: Int) {
        self.tconst = tconst
        self.averageRating = averageRating
        self.numVotes = numVotes
    }
}

public struct WatchedDirectory: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var path: String
    public var label: String
    public var lastScannedAt: String

    public init(
        id: String = UUID().uuidString,
        path: String,
        label: String? = nil,
        lastScannedAt: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.id = id
        self.path = path
        self.label = label ?? URL(fileURLWithPath: path).lastPathComponent
        self.lastScannedAt = lastScannedAt
    }

    public var isMounted: Bool {
        FileManager.default.fileExists(atPath: path)
    }
}

public struct Episode: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var mediaId: String
    public var seasonNumber: Int
    public var episodeNumber: Int
    public var title: String
    public var sourceType: SourceType
    public var uri: String
    public var infoHash: String?
    public var fileIndex: Int
    public var fileSize: Int64
    public var progressSeconds: Double
    public var durationSeconds: Double

    public init(
        id: String = UUID().uuidString,
        mediaId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        title: String,
        sourceType: SourceType = .localFile,
        uri: String,
        infoHash: String? = nil,
        fileIndex: Int = 0,
        fileSize: Int64 = 0,
        progressSeconds: Double = 0,
        durationSeconds: Double = 0
    ) {
        self.id = id
        self.mediaId = mediaId
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.title = title
        self.sourceType = sourceType
        self.uri = uri
        self.infoHash = infoHash
        self.fileIndex = fileIndex
        self.fileSize = fileSize
        self.progressSeconds = progressSeconds
        self.durationSeconds = durationSeconds
    }

    public var codeLabel: String {
        String(format: "S%02dE%02d", seasonNumber, episodeNumber)
    }
}

public enum FeedPluginKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case appleCMS = "苹果CMS v10 (点播)"
    case torznab = "Torznab (Jackett/Prowlarr)"
    case rss = "RSS 订阅"
    case json = "自定义 JSON"

    public var id: String { rawValue }
}

public struct FeedPluginConfig: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    public var kind: FeedPluginKind
    public var endpointURL: String
    public var apiKey: String
    public var isEnabled: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        kind: FeedPluginKind,
        endpointURL: String,
        apiKey: String = "",
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.endpointURL = endpointURL
        self.apiKey = apiKey
        self.isEnabled = isEnabled
    }
}

public struct SmartCollectionRule: Codable, Hashable, Sendable {
    public var minDoubanScore: Double?
    public var minImdbScore: Double?
    public var resolution: String?
    public var sourceType: SourceType?
    public var watchStatus: WatchStatus?
    public var requireFavorite: Bool?
    public var mediaType: MediaType?

    public init(
        minDoubanScore: Double? = nil,
        minImdbScore: Double? = nil,
        resolution: String? = nil,
        sourceType: SourceType? = nil,
        watchStatus: WatchStatus? = nil,
        requireFavorite: Bool? = nil,
        mediaType: MediaType? = nil
    ) {
        self.minDoubanScore = minDoubanScore
        self.minImdbScore = minImdbScore
        self.resolution = resolution
        self.sourceType = sourceType
        self.watchStatus = watchStatus
        self.requireFavorite = requireFavorite
        self.mediaType = mediaType
    }

    public func matches(_ item: MediaItem) -> Bool {
        if let minDoubanScore, (item.doubanRating?.score ?? 0) < minDoubanScore {
            return false
        }
        if let minImdbScore, (item.imdbRating?.score ?? 0) < minImdbScore {
            return false
        }
        if let resolution, !resolution.isEmpty {
            let hasRes = item.sources.contains { $0.resolution.localizedCaseInsensitiveContains(resolution) }
            if !hasRes { return false }
        }
        if let sourceType {
            let hasSrc = item.sources.contains { $0.sourceType == sourceType }
            if !hasSrc { return false }
        }
        if let watchStatus, item.activity.watchStatus != watchStatus {
            return false
        }
        if let requireFavorite, requireFavorite && !item.activity.isFavorite {
            return false
        }
        if let mediaType, item.mediaType != mediaType {
            return false
        }
        return true
    }

    public func encodedJSON() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

public struct MediaCollection: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    public var description: String
    public var isSmart: Bool
    public var smartRuleJSON: String?
    public var mediaIds: [String]

    public init(
        id: String = UUID().uuidString,
        name: String,
        description: String = "",
        isSmart: Bool = false,
        smartRuleJSON: String? = nil,
        mediaIds: [String] = []
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.isSmart = isSmart
        self.smartRuleJSON = smartRuleJSON
        self.mediaIds = mediaIds
    }

    public var smartRule: SmartCollectionRule? {
        guard isSmart, let raw = smartRuleJSON, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(SmartCollectionRule.self, from: data)
    }

    public func matches(_ item: MediaItem) -> Bool {
        if isSmart, let rule = smartRule {
            return rule.matches(item)
        }
        return mediaIds.contains(item.id)
    }
}

public struct BrowserBookmark: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var title: String
    public var url: String
    public var createdAt: String

    public init(
        id: String = UUID().uuidString,
        title: String,
        url: String,
        createdAt: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.createdAt = createdAt
    }
}

public struct SourcePlaybackProgress: Hashable, Codable, Sendable {
    public var sourceId: String
    public var mediaId: String
    public var positionSeconds: Double
    public var durationSeconds: Double
    public var audioTrackId: String?
    public var subtitleTrackId: String?
    public var updatedAt: String

    public init(
        sourceId: String,
        mediaId: String,
        positionSeconds: Double = 0,
        durationSeconds: Double = 0,
        audioTrackId: String? = nil,
        subtitleTrackId: String? = nil,
        updatedAt: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.sourceId = sourceId
        self.mediaId = mediaId
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.audioTrackId = audioTrackId
        self.subtitleTrackId = subtitleTrackId
        self.updatedAt = updatedAt
    }
}

public struct BrowserHistoryEntry: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var title: String
    public var url: String
    public var visitedAt: String

    public init(
        id: String = UUID().uuidString,
        title: String,
        url: String,
        visitedAt: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.visitedAt = visitedAt
    }
}

public struct MediaChapter: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { "\(startTime)-\(title)" }
    public let title: String
    public let startTime: Double
    public let endTime: Double

    public init(title: String, startTime: Double, endTime: Double) {
        self.title = title
        self.startTime = startTime
        self.endTime = endTime
    }
}

public struct VodEpisodeLink: Identifiable, Hashable, Codable, Sendable {
    public var id: String { "\(index)-\(url)" }
    public let index: Int
    public let title: String
    public let url: String

    public init(index: Int, title: String, url: String) {
        self.index = index
        self.title = title
        self.url = url
    }
}

public struct MediaSkipPolicy: Equatable, Hashable, Codable, Sendable {
    public var mediaId: String
    public var skipIntroSeconds: Double
    public var skipOutroSeconds: Double

    public init(mediaId: String, skipIntroSeconds: Double = 0, skipOutroSeconds: Double = 0) {
        self.mediaId = mediaId
        self.skipIntroSeconds = skipIntroSeconds
        self.skipOutroSeconds = skipOutroSeconds
    }
}

public struct WatchHistoryEntry: Identifiable, Hashable, Codable, Sendable {
    public var id: String { "\(mediaId)_\(sourceId)" }
    public var mediaId: String
    public var title: String
    public var posterURL: String?
    public var sourceId: String
    public var sourceLabel: String
    public var sourceType: SourceType
    public var episodeCode: String?
    public var positionSeconds: Double
    public var durationSeconds: Double
    public var updatedAt: String

    public var progressRatio: Double {
        guard durationSeconds > 0 else { return 0 }
        return min(1.0, max(0.0, positionSeconds / durationSeconds))
    }

    public init(
        mediaId: String,
        title: String,
        posterURL: String? = nil,
        sourceId: String,
        sourceLabel: String,
        sourceType: SourceType,
        episodeCode: String? = nil,
        positionSeconds: Double,
        durationSeconds: Double,
        updatedAt: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.mediaId = mediaId
        self.title = title
        self.posterURL = posterURL
        self.sourceId = sourceId
        self.sourceLabel = sourceLabel
        self.sourceType = sourceType
        self.episodeCode = episodeCode
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
        self.updatedAt = updatedAt
    }
}

public struct TrendingMediaCard: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let title: String
    public let originalTitle: String
    public let year: Int?
    public let score: Double?
    public let posterURL: String?
    public let sourceBadge: String
    public let mediaType: MediaType
    public let summary: String

    public init(
        id: String,
        title: String,
        originalTitle: String = "",
        year: Int? = nil,
        score: Double? = nil,
        posterURL: String? = nil,
        sourceBadge: String,
        mediaType: MediaType = .movie,
        summary: String = ""
    ) {
        self.id = id
        self.title = title
        self.originalTitle = originalTitle
        self.year = year
        self.score = score
        self.posterURL = posterURL
        self.sourceBadge = sourceBadge
        self.mediaType = mediaType
        self.summary = summary
    }
}

public struct IPTVChannel: Identifiable, Hashable, Codable, Sendable {
    public var id: String { "\(tvgId.isEmpty ? name : tvgId)|\(streamURL)" }
    public let name: String
    public let groupTitle: String
    public let logoURL: String?
    public let tvgId: String
    public let streamURL: String
    public var isFavorite: Bool

    public init(
        name: String,
        groupTitle: String = "未分组",
        logoURL: String? = nil,
        tvgId: String = "",
        streamURL: String,
        isFavorite: Bool = false
    ) {
        self.name = name
        self.groupTitle = groupTitle
        self.logoURL = logoURL
        self.tvgId = tvgId
        self.streamURL = streamURL
        self.isFavorite = isFavorite
    }
}

public struct EPGProgram: Identifiable, Hashable, Codable, Sendable {
    public var id: String { "\(channelId)-\(startTimestamp)" }
    public let channelId: String
    public let title: String
    public let startTimestamp: TimeInterval
    public let endTimestamp: TimeInterval

    public init(channelId: String, title: String, startTimestamp: TimeInterval, endTimestamp: TimeInterval) {
        self.channelId = channelId
        self.title = title
        self.startTimestamp = startTimestamp
        self.endTimestamp = endTimestamp
    }
}
