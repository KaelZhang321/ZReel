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
}

public enum SourceType: String, Codable, CaseIterable, Sendable {
    case localFile = "local_file"
    case magnet
    case torrent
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
    public var overview: String
    public var accentHex: String
    public var tmdbId: Int?
    public var imdbId: String?
    public var doubanId: String?
    public var ratings: [ExternalRating]
    public var sources: [MediaSource]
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
        overview: String = "",
        accentHex: String = "#E8A849",
        tmdbId: Int? = nil,
        imdbId: String? = nil,
        doubanId: String? = nil,
        ratings: [ExternalRating] = [],
        sources: [MediaSource] = [],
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
        self.overview = overview
        self.accentHex = accentHex
        self.tmdbId = tmdbId
        self.imdbId = imdbId
        self.doubanId = doubanId
        self.ratings = ratings
        self.sources = sources
        self.activity = activity ?? UserActivity(mediaId: id)
    }

    public var imdbRating: ExternalRating? {
        ratings.first { $0.source == .imdb }
    }

    public var doubanRating: ExternalRating? {
        ratings.first { $0.source == .douban }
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
