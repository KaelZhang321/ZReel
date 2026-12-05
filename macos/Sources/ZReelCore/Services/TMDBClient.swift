import Foundation

public struct TMDBSearchCandidate: Identifiable, Hashable, Sendable {
    public let id: Int
    public let mediaType: MediaType
    public let title: String
    public let originalTitle: String
    public let releaseYear: Int?
    public let overview: String
    public let posterURL: String?
    public let backdropURL: String?
    public let voteAverage: Double
    public let voteCount: Int
    public let confidenceScore: Int

    public init(
        id: Int,
        mediaType: MediaType,
        title: String,
        originalTitle: String,
        releaseYear: Int?,
        overview: String,
        posterURL: String?,
        backdropURL: String?,
        voteAverage: Double,
        voteCount: Int,
        confidenceScore: Int
    ) {
        self.id = id
        self.mediaType = mediaType
        self.title = title
        self.originalTitle = originalTitle
        self.releaseYear = releaseYear
        self.overview = overview
        self.posterURL = posterURL
        self.backdropURL = backdropURL
        self.voteAverage = voteAverage
        self.voteCount = voteCount
        self.confidenceScore = confidenceScore
    }
}

public struct TMDBMediaMetadata: Sendable {
    public let tmdbId: Int
    public let imdbId: String?
    public let mediaType: MediaType
    public let title: String
    public let originalTitle: String
    public let releaseYear: Int
    public let runtimeMinutes: Int
    public let director: String
    public let cast: [String]
    public let overview: String
    public let posterURL: String?
    public let backdropURL: String?
    public let tmdbScore: Double
    public let tmdbVotes: Int
    public let confidenceScore: Int
}

/// Real TMDB REST API v3 client supporting both API Key and v4 Read Access Bearer Token.
public struct TMDBClient: Sendable {
    public static let apiBase = URL(string: "https://api.themoviedb.org/3")!
    public static let imageBase = "https://image.tmdb.org/t/p"

    public let apiKey: String
    public let language: String

    public init(apiKey: String, language: String = "zh-CN") {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.language = language
    }

    public var isConfigured: Bool { !apiKey.isEmpty }

    public func searchMulti(query: String, targetYear: Int? = nil, preferredType: MediaType? = nil) async throws -> [TMDBSearchCandidate] {
        guard isConfigured else {
            throw ZReelError.invalidParameter("尚未配置 TMDB API Key（请在设置中填入免费 TMDB Key）")
        }
        var items = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "language", value: language),
            URLQueryItem(name: "include_adult", value: "false")
        ]
        let req = makeRequest(path: "search/multi", queryItems: &items)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw ZReelError.networkError("TMDB 搜索失败（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）")
        }

        let decoded = try JSONDecoder().decode(TMDBMultiSearchResponse.self, from: data)
        return Self.rankCandidates(
            decoded.results,
            query: query,
            targetYear: targetYear,
            preferredType: preferredType
        )
    }

    public func fetchDetails(tmdbId: Int, mediaType: MediaType, confidenceScore: Int = 90) async throws -> TMDBMediaMetadata {
        guard isConfigured else {
            throw ZReelError.invalidParameter("尚未配置 TMDB API Key")
        }
        let endpoint = mediaType == .tv ? "tv/\(tmdbId)" : "movie/\(tmdbId)"
        var items = [
            URLQueryItem(name: "language", value: language),
            URLQueryItem(name: "append_to_response", value: "external_ids,credits")
        ]
        let req = makeRequest(path: endpoint, queryItems: &items)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw ZReelError.networkError("获取 TMDB 详情失败")
        }

        let detail = try JSONDecoder().decode(TMDBDetailResponse.self, from: data)
        let dateStr = detail.releaseDate ?? detail.firstAirDate ?? ""
        let year = Int(dateStr.prefix(4)) ?? 2024
        let runtime = detail.runtime ?? detail.episodeRunTime?.first ?? 120
        let director = detail.credits?.crew?.first(where: { $0.job == "Director" })?.name
            ?? detail.createdBy?.first?.name
            ?? ""
        let cast = (detail.credits?.cast ?? [])
            .sorted { ($0.order ?? 999) < ($1.order ?? 999) }
            .prefix(6)
            .map { $0.name }
            .filter { !$0.isEmpty }
        let imdbId = detail.imdbId ?? detail.externalIds?.imdbId

        return TMDBMediaMetadata(
            tmdbId: detail.id,
            imdbId: (imdbId?.isEmpty == false) ? imdbId : nil,
            mediaType: mediaType,
            title: detail.title ?? detail.name ?? detail.originalTitle ?? detail.originalName ?? "Unknown",
            originalTitle: detail.originalTitle ?? detail.originalName ?? detail.title ?? detail.name ?? "",
            releaseYear: year,
            runtimeMinutes: runtime,
            director: director,
            cast: cast,
            overview: detail.overview ?? "",
            posterURL: detail.posterPath.map { "\(Self.imageBase)/w500\($0)" },
            backdropURL: detail.backdropPath.map { "\(Self.imageBase)/w1280\($0)" },
            tmdbScore: detail.voteAverage ?? 0,
            tmdbVotes: detail.voteCount ?? 0,
            confidenceScore: confidenceScore
        )
    }

    public func scrapeMetadata(for parsed: ParsedMediaFilename) async throws -> TMDBMediaMetadata? {
        let preferredType: MediaType = (parsed.season != nil || parsed.episode != nil) ? .tv : .movie
        let candidates = try await searchMulti(
            query: parsed.cleanTitle,
            targetYear: parsed.releaseYear,
            preferredType: preferredType
        )
        guard let best = candidates.first else { return nil }
        return try await fetchDetails(tmdbId: best.id, mediaType: best.mediaType, confidenceScore: best.confidenceScore)
    }

    // MARK: - Deterministic Confidence Scoring (0...100)

    public static func computeConfidence(
        query: String,
        candidateTitle: String,
        candidateOriginalTitle: String,
        targetYear: Int?,
        candidateYear: Int?,
        preferredType: MediaType?,
        candidateType: MediaType,
        voteCount: Int
    ) -> Int {
        let normQ = normalize(query)
        let normTitle = normalize(candidateTitle)
        let normOrig = normalize(candidateOriginalTitle)

        var score = 0
        if !normQ.isEmpty && (normQ == normTitle || normQ == normOrig) {
            score += 62
        } else if !normQ.isEmpty && (normTitle.contains(normQ) || normOrig.contains(normQ) || normQ.contains(normTitle) || normQ.contains(normOrig)) {
            score += 46
        } else {
            let sim = max(tokenOverlap(normQ, normTitle), tokenOverlap(normQ, normOrig))
            score += Int(sim * 45.0)
        }

        if let targetYear, let candidateYear {
            let diff = abs(targetYear - candidateYear)
            if diff == 0 { score += 26 }
            else if diff == 1 { score += 16 }
            else if diff <= 3 { score += 4 }
            else { score -= 18 }
        } else {
            score += 10
        }

        if let preferredType, preferredType == candidateType {
            score += 6
        }
        if voteCount >= 500 {
            score += 6
        } else if voteCount >= 50 {
            score += 3
        }

        return max(0, min(100, score))
    }

    static func rankCandidates(
        _ rawResults: [TMDBMultiSearchItem],
        query: String,
        targetYear: Int?,
        preferredType: MediaType?
    ) -> [TMDBSearchCandidate] {
        rawResults.compactMap { item -> TMDBSearchCandidate? in
            let type: MediaType
            switch item.mediaType {
            case "movie": type = .movie
            case "tv": type = .tv
            default: return nil
            }
            let title = item.title ?? item.name ?? item.originalTitle ?? item.originalName ?? ""
            let orig = item.originalTitle ?? item.originalName ?? title
            let dateStr = item.releaseDate ?? item.firstAirDate ?? ""
            let year = dateStr.count >= 4 ? Int(dateStr.prefix(4)) : nil
            let conf = computeConfidence(
                query: query,
                candidateTitle: title,
                candidateOriginalTitle: orig,
                targetYear: targetYear,
                candidateYear: year,
                preferredType: preferredType,
                candidateType: type,
                voteCount: item.voteCount ?? 0
            )
            return TMDBSearchCandidate(
                id: item.id,
                mediaType: type,
                title: title,
                originalTitle: orig,
                releaseYear: year,
                overview: item.overview ?? "",
                posterURL: item.posterPath.map { "\(imageBase)/w500\($0)" },
                backdropURL: item.backdropPath.map { "\(imageBase)/w1280\($0)" },
                voteAverage: item.voteAverage ?? 0,
                voteCount: item.voteCount ?? 0,
                confidenceScore: conf
            )
        }
        .sorted { $0.confidenceScore > $1.confidenceScore }
    }

    private func makeRequest(path: String, queryItems: inout [URLQueryItem]) -> URLRequest {
        let isBearer = apiKey.hasPrefix("eyJ") || apiKey.count > 45
        if !isBearer {
            queryItems.append(URLQueryItem(name: "api_key", value: apiKey))
        }
        var comp = URLComponents(url: Self.apiBase.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        comp.queryItems = queryItems
        var req = URLRequest(url: comp.url!)
        req.timeoutInterval = 12.0
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if isBearer {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private static func normalize(_ s: String) -> String {
        s.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func tokenOverlap(_ a: String, _ b: String) -> Double {
        let setA = Set(a.split(separator: " ").map(String.init))
        let setB = Set(b.split(separator: " ").map(String.init))
        guard !setA.isEmpty, !setB.isEmpty else { return 0 }
        let inter = setA.intersection(setB).count
        return Double(inter) / Double(max(setA.count, setB.count))
    }
}

struct TMDBMultiSearchResponse: Decodable {
    let results: [TMDBMultiSearchItem]
}

struct TMDBMultiSearchItem: Decodable {
    let id: Int
    let mediaType: String?
    let title: String?
    let name: String?
    let originalTitle: String?
    let originalName: String?
    let releaseDate: String?
    let firstAirDate: String?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let voteAverage: Double?
    let voteCount: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case mediaType = "media_type"
        case title
        case name
        case originalTitle = "original_title"
        case originalName = "original_name"
        case releaseDate = "release_date"
        case firstAirDate = "first_air_date"
        case overview
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case voteAverage = "vote_average"
        case voteCount = "vote_count"
    }
}

private struct TMDBDetailResponse: Decodable {
    let id: Int
    let title: String?
    let name: String?
    let originalTitle: String?
    let originalName: String?
    let releaseDate: String?
    let firstAirDate: String?
    let runtime: Int?
    let episodeRunTime: [Int]?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let voteAverage: Double?
    let voteCount: Int?
    let imdbId: String?
    let externalIds: ExternalIds?
    let credits: Credits?
    let createdBy: [Person]?

    struct ExternalIds: Decodable {
        let imdbId: String?
        enum CodingKeys: String, CodingKey {
            case imdbId = "imdb_id"
        }
    }

    struct Credits: Decodable {
        let crew: [CrewMember]?
        let cast: [CastMember]?
    }

    struct CastMember: Decodable {
        let name: String
        let order: Int?
    }

    struct CrewMember: Decodable {
        let name: String
        let job: String?
    }

    struct Person: Decodable {
        let name: String
    }

    enum CodingKeys: String, CodingKey {
        case id, title, name, runtime, overview, credits
        case originalTitle = "original_title"
        case originalName = "original_name"
        case releaseDate = "release_date"
        case firstAirDate = "first_air_date"
        case episodeRunTime = "episode_run_time"
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case voteAverage = "vote_average"
        case voteCount = "vote_count"
        case imdbId = "imdb_id"
        case externalIds = "external_ids"
        case createdBy = "created_by"
    }
}
