import Foundation

public struct IMDbSearchCandidate: Identifiable, Hashable, Sendable {
    public let id: String // e.g. "tt15239678"
    public let title: String
    public let mediaType: MediaType
    public let releaseYear: Int?
    public let starring: [String]
    public let posterURL: String?
    public let confidenceScore: Int

    public init(
        id: String,
        title: String,
        mediaType: MediaType,
        releaseYear: Int?,
        starring: [String],
        posterURL: String?,
        confidenceScore: Int
    ) {
        self.id = id
        self.title = title
        self.mediaType = mediaType
        self.releaseYear = releaseYear
        self.starring = starring
        self.posterURL = posterURL
        self.confidenceScore = confidenceScore
    }
}

public struct IMDbEnrichedMetadata: Equatable, Sendable {
    public let imdbId: String
    public let title: String
    public let originalTitle: String
    public let mediaType: MediaType
    public let releaseYear: Int
    public let runtimeMinutes: Int
    public let director: String
    public let cast: [String]
    public let overview: String
    public let posterURL: String?
    public let ratingScore: Double?
    public let ratingVotes: Int
    public let confidenceScore: Int

    public init(
        imdbId: String,
        title: String,
        originalTitle: String,
        mediaType: MediaType,
        releaseYear: Int,
        runtimeMinutes: Int,
        director: String,
        cast: [String],
        overview: String,
        posterURL: String?,
        ratingScore: Double?,
        ratingVotes: Int,
        confidenceScore: Int
    ) {
        self.imdbId = imdbId
        self.title = title
        self.originalTitle = originalTitle
        self.mediaType = mediaType
        self.releaseYear = releaseYear
        self.runtimeMinutes = runtimeMinutes
        self.director = director
        self.cast = cast
        self.overview = overview
        self.posterURL = posterURL
        self.ratingScore = ratingScore
        self.ratingVotes = ratingVotes
        self.confidenceScore = confidenceScore
    }
}

/// Zero-API-key IMDb search & metadata enrichment service.
/// Queries IMDb's official public suggestion endpoint (`v3.sg.media-imdb.com/suggestion/x/<q>.json`)
/// and enriches details from IMDb's Schema.org JSON-LD metadata block with offline SQLite fallback.
public enum IMDbLookupService {
    public static func searchTitles(
        query: String,
        targetYear: Int? = nil,
        preferredType: MediaType? = nil
    ) async throws -> [IMDbSearchCandidate] {
        let cleaned = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: " ")
        guard !cleaned.isEmpty else { return [] }

        let encoded = cleaned.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleaned
        guard let url = URL(string: "https://v3.sg.media-imdb.com/suggestion/x/\(encoded).json") else {
            throw ZReelError.invalidParameter("无法构建 IMDb 查询地址")
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("IMDb 搜索接口暂时不可用（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）")
        }

        return try parseSuggestionResponse(
            data: data,
            query: cleaned,
            targetYear: targetYear,
            preferredType: preferredType
        )
    }

    /// Deterministic parser for IMDb suggestion JSON (`v3.sg.media-imdb.com`).
    public static func parseSuggestionResponse(
        data: Data,
        query: String,
        targetYear: Int? = nil,
        preferredType: MediaType? = nil
    ) throws -> [IMDbSearchCandidate] {
        let decoded = try JSONDecoder().decode(IMDbSuggestionPayload.self, from: data)
        let items = decoded.d ?? []
        return items.compactMap { entry -> IMDbSearchCandidate? in
            guard entry.id.hasPrefix("tt") else { return nil }
            let qid = (entry.qid ?? entry.q ?? "").lowercased()
            let mediaType: MediaType
            if qid.contains("tv") || qid.contains("series") || qid.contains("mini") {
                mediaType = .tv
            } else if qid.contains("movie") || qid.contains("film") || qid.contains("feature") || qid.contains("video") || qid.isEmpty {
                mediaType = .movie
            } else {
                return nil
            }
            let title = entry.l.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            let stars = (entry.s ?? "")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let conf = TMDBClient.computeConfidence(
                query: query,
                candidateTitle: title,
                candidateOriginalTitle: title,
                targetYear: targetYear,
                candidateYear: entry.y,
                preferredType: preferredType,
                candidateType: mediaType,
                voteCount: entry.rank.map { $0 < 2000 ? 1000 : 100 } ?? 100
            )
            return IMDbSearchCandidate(
                id: entry.id,
                title: title,
                mediaType: mediaType,
                releaseYear: entry.y,
                starring: stars,
                posterURL: entry.i?.imageUrl,
                confidenceScore: conf
            )
        }
        .sorted { $0.confidenceScore > $1.confidenceScore }
    }

    /// Fetches full IMDb metadata for a candidate by inspecting the IMDb title page's Schema.org JSON-LD.
    /// Always falls back gracefully to suggestion fields if the HTML page is rate-limited or unavailable.
    public static func fetchDetails(for candidate: IMDbSearchCandidate) async -> IMDbEnrichedMetadata {
        let fallback = IMDbEnrichedMetadata(
            imdbId: candidate.id,
            title: candidate.title,
            originalTitle: candidate.title,
            mediaType: candidate.mediaType,
            releaseYear: candidate.releaseYear ?? 2024,
            runtimeMinutes: candidate.mediaType == .tv ? 45 : 120,
            director: "",
            cast: candidate.starring,
            overview: "",
            posterURL: candidate.posterURL,
            ratingScore: nil,
            ratingVotes: 0,
            confidenceScore: candidate.confidenceScore
        )

        guard let url = URL(string: "https://www.imdb.com/title/\(candidate.id)/") else {
            return fallback
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0
        req.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15", forHTTPHeaderField: "User-Agent")

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8),
              let parsed = parseTitlePageJSONLD(html: html, fallback: fallback) else {
            return fallback
        }

        return parsed
    }

    /// Directly fetches IMDb metadata/poster/rating for a known `tt...` IMDb ID (e.g. discovered from Douban).
    public static func fetchDetailsById(
        _ imdbId: String,
        fallbackTitle: String = "",
        preferredType: MediaType = .movie
    ) async -> IMDbEnrichedMetadata? {
        let cleaned = imdbId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.hasPrefix("tt") else { return nil }
        let candidate = IMDbSearchCandidate(
            id: cleaned,
            title: fallbackTitle,
            mediaType: preferredType,
            releaseYear: nil,
            starring: [],
            posterURL: nil,
            confidenceScore: 95
        )
        let details = await fetchDetails(for: candidate)
        if details.posterURL == nil && details.ratingScore == nil && details.overview.isEmpty {
            return nil
        }
        return details
    }

    /// Convenience one-shot lookup from a parsed magnet/video filename directly to enriched IMDb metadata.
    /// Rejects low-confidence noise matches (e.g. matching `"01"` or `"H265"` to unrelated titles).
    public static func resolveFromParsedFilename(
        _ parsed: ParsedMediaFilename,
        minConfidence: Int = 55
    ) async throws -> IMDbEnrichedMetadata? {
        let preferredType: MediaType = (parsed.season != nil || parsed.episode != nil) ? .tv : .movie
        var candidates = try await searchTitles(
            query: parsed.cleanTitle,
            targetYear: parsed.releaseYear,
            preferredType: preferredType
        )
        // If Chinese+English hybrid title returned nothing, retry with meaningful ASCII English portion only
        if candidates.isEmpty {
            let fallbackQuery = extractMeaningfulEnglishQuery(from: parsed.cleanTitle)
            if !fallbackQuery.isEmpty && fallbackQuery != parsed.cleanTitle {
                candidates = try await searchTitles(
                    query: fallbackQuery,
                    targetYear: parsed.releaseYear,
                    preferredType: preferredType
                )
            }
        }
        guard let best = candidates.first, best.confidenceScore >= minConfidence else { return nil }
        return await fetchDetails(for: best)
    }

    /// Extracts meaningful English title words from a hybrid string while rejecting pure numbers,
    /// site domains (`dygod`, `org`, `www`), and codec/resolution tokens (`h265`, `hd1280`, `bd`).
    public static func extractMeaningfulEnglishQuery(from raw: String) -> String {
        let noiseTokens: Set<String> = [
            "www", "com", "net", "org", "cn", "me", "cc", "co", "tv", "dygod", "ygdy8", "dy2018",
            "dytt89", "dygang", "dygangs", "dyg7", "66ys", "66e", "bd", "hd", "bdrip", "bdremux",
            "bluray", "web", "dl", "webrip", "dvdrip", "remux", "h265", "h264", "x265", "x264",
            "hevc", "avc", "aac", "ac3", "dts", "flac", "ddp", "atmos", "hdr", "hdr10", "dv",
            "10bit", "8bit", "chs", "cht", "chi", "eng", "english", "mandarin", "season", "episode",
            "raws", "dbd", "subhd", "frds", "parktv", "ffans", "adans"
        ]
        let ascii = String(raw.unicodeScalars.map { ($0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == " " || $0 == "'")) ? Character($0) : " " })
        let words = ascii
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { w in
                let lower = w.lowercased()
                if noiseTokens.contains(lower) { return false }
                if lower.allSatisfy(\.isNumber) { return false }
                if lower.hasPrefix("hd") && lower.dropFirst(2).allSatisfy(\.isNumber) { return false }
                if lower.hasPrefix("bd") && lower.dropFirst(2).allSatisfy(\.isNumber) { return false }
                if lower.hasSuffix("p") && lower.dropLast().allSatisfy(\.isNumber) { return false }
                if lower.range(of: #"^(s\d{1,2}e\d{1,3}|se\d{1,2}|ep?\d{1,3})$"#, options: .regularExpression) != nil { return false }
                return true
            }
        let joined = words.joined(separator: " ")
        let letterCount = joined.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        return letterCount >= 3 ? joined : ""
    }

    /// Extracts Schema.org JSON-LD (`<script type="application/ld+json">`) embedded in IMDb title HTML.
    public static func parseTitlePageJSONLD(
        html: String,
        fallback: IMDbEnrichedMetadata
    ) -> IMDbEnrichedMetadata? {
        let pattern = #"<script\s+type="application/ld\+json"[^>]*>([\s\S]*?)</script>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else {
            return nil
        }

        let jsonText = String(html[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = jsonText.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let name = decodeHTMLEntities((raw["name"] as? String) ?? fallback.title)
        let altName = (raw["alternateName"] as? String).map(decodeHTMLEntities)
        let displayTitle = (altName?.isEmpty == false) ? altName! : name
        let originalTitle = name

        let rawType = (raw["@type"] as? String ?? "").lowercased()
        let mediaType: MediaType = rawType.contains("tv") ? .tv : fallback.mediaType

        let overview = decodeHTMLEntities((raw["description"] as? String) ?? fallback.overview)
        let posterURL = (raw["image"] as? String) ?? fallback.posterURL

        let year: Int = {
            if let pub = raw["datePublished"] as? String, pub.count >= 4, let y = Int(pub.prefix(4)) {
                return y
            }
            return fallback.releaseYear
        }()

        let runtimeMinutes: Int = {
            if let dur = raw["duration"] as? String, let mins = parseISO8601DurationMinutes(dur) {
                return mins
            }
            return fallback.runtimeMinutes
        }()

        let director = extractPersonNames(from: raw["director"]).first ?? fallback.director
        let castFromLD = extractPersonNames(from: raw["actor"])
        let cast = castFromLD.isEmpty ? fallback.cast : Array(castFromLD.prefix(6))

        var score = fallback.ratingScore
        var votes = fallback.ratingVotes
        if let agg = raw["aggregateRating"] as? [String: Any] {
            if let v = agg["ratingValue"] as? Double {
                score = v
            } else if let s = agg["ratingValue"] as? String, let v = Double(s) {
                score = v
            }
            if let c = agg["ratingCount"] as? Int {
                votes = c
            } else if let c = agg["ratingCount"] as? Double {
                votes = Int(c)
            }
        }

        return IMDbEnrichedMetadata(
            imdbId: fallback.imdbId,
            title: displayTitle,
            originalTitle: originalTitle,
            mediaType: mediaType,
            releaseYear: year,
            runtimeMinutes: runtimeMinutes,
            director: director,
            cast: cast,
            overview: overview,
            posterURL: posterURL,
            ratingScore: score,
            ratingVotes: votes,
            confidenceScore: fallback.confidenceScore
        )
    }

    public static func parseISO8601DurationMinutes(_ iso: String) -> Int? {
        let upper = iso.uppercased()
        guard upper.hasPrefix("PT") else { return nil }
        var hours = 0
        var minutes = 0
        if let hMatch = try? NSRegularExpression(pattern: #"(\d+)H"#).firstMatch(in: upper, range: NSRange(upper.startIndex..., in: upper)),
           let r = Range(hMatch.range(at: 1), in: upper) {
            hours = Int(upper[r]) ?? 0
        }
        if let mMatch = try? NSRegularExpression(pattern: #"(\d+)M"#).firstMatch(in: upper, range: NSRange(upper.startIndex..., in: upper)),
           let r = Range(mMatch.range(at: 1), in: upper) {
            minutes = Int(upper[r]) ?? 0
        }
        let total = hours * 60 + minutes
        return total > 0 ? total : nil
    }

    private static func extractPersonNames(from value: Any?) -> [String] {
        if let dict = value as? [String: Any], let name = dict["name"] as? String {
            return [decodeHTMLEntities(name)]
        }
        if let arr = value as? [[String: Any]] {
            return arr.compactMap { ($0["name"] as? String).map(decodeHTMLEntities) }
        }
        return []
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}

private struct IMDbSuggestionPayload: Decodable {
    let d: [IMDbSuggestionItem]?
}

private struct IMDbSuggestionItem: Decodable {
    let id: String
    let l: String
    let q: String?
    let qid: String?
    let rank: Int?
    let s: String?
    let y: Int?
    let i: IMDbSuggestionImage?
}

private struct IMDbSuggestionImage: Decodable {
    let imageUrl: String?
}
