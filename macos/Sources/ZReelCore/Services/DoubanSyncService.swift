import Foundation

public struct DoubanBrowserSyncItem: Codable, Equatable, Sendable {
    public let doubanId: String
    public let title: String
    public let score: Double?
    public let voteCount: Int?
    public let imdbId: String?
    public let watchStatus: String?
    public let userRating: Int?
    public let releaseYear: Int?

    public init(
        doubanId: String,
        title: String,
        score: Double? = nil,
        voteCount: Int? = nil,
        imdbId: String? = nil,
        watchStatus: String? = nil,
        userRating: Int? = nil,
        releaseYear: Int? = nil
    ) {
        self.doubanId = doubanId
        self.title = title
        self.score = score
        self.voteCount = voteCount
        self.imdbId = imdbId
        self.watchStatus = watchStatus
        self.userRating = userRating
        self.releaseYear = releaseYear
    }
}

public struct DoubanSyncSummary: Equatable, Sendable {
    public let matchedExisting: Int
    public let createdNew: Int
    public let updatedRatings: Int

    public init(matchedExisting: Int, createdNew: Int, updatedRatings: Int) {
        self.matchedExisting = matchedExisting
        self.createdNew = createdNew
        self.updatedRatings = updatedRatings
    }
}

public struct DoubanEnrichedMetadata: Identifiable, Equatable, Sendable {
    public var id: String { doubanId }
    public let doubanId: String
    public let title: String
    public let subTitle: String
    public let releaseYear: Int?
    public let mediaType: MediaType
    public let posterURL: String?
    public let score: Double?
    public let voteCount: Int
    public let imdbId: String?
    public let director: String
    public let cast: [String]
    public let overview: String

    public init(
        doubanId: String,
        title: String,
        subTitle: String = "",
        releaseYear: Int? = nil,
        mediaType: MediaType = .movie,
        posterURL: String? = nil,
        score: Double? = nil,
        voteCount: Int = 0,
        imdbId: String? = nil,
        director: String = "",
        cast: [String] = [],
        overview: String = ""
    ) {
        self.doubanId = doubanId
        self.title = title
        self.subTitle = subTitle
        self.releaseYear = releaseYear
        self.mediaType = mediaType
        self.posterURL = posterURL
        self.score = score
        self.voteCount = voteCount
        self.imdbId = imdbId
        self.director = director
        self.cast = cast
        self.overview = overview
    }
}

/// Dual-channel Douban rating & watchlist synchronization service:
/// - Channel A: Rate-limited no-login public lookup (<= 1 req / 3s)
/// - Channel B: Built-in WKWebView DOM cooperative sync (reuses user's real browser session, zero server proxy)
/// - Channel C: Offline Douban / IMDb CSV export importer
public actor DoubanSyncService {
    public static let shared = DoubanSyncService()

    private var lastRequestDate: Date = .distantPast
    private let minimumIntervalSeconds: TimeInterval = 3.0

    /// JS script injected into `movie.douban.com` pages inside ZReel's built-in WKWebView.
    /// Extracts either the current subject page (`movie.douban.com/subject/<id>/`)
    /// OR user's collect/wish/do list pages (`movie.douban.com/people/<uid>/(collect|wish|do)`).
    public static let browserSyncScript: String = """
    (function() {
        const items = [];
        const href = window.location.href;

        // Case 1: Single subject detail page
        const subjectMatch = href.match(/movie\\.douban\\.com\\/subject\\/(\\d+)/);
        if (subjectMatch) {
            const doubanId = subjectMatch[1];
            const titleEl = document.querySelector('h1 span[property="v:itemreviewed"]') || document.querySelector('h1');
            const scoreEl = document.querySelector('strong.ll.rating_num');
            const votesEl = document.querySelector('span[property="v:votes"]');
            const yearEl = document.querySelector('h1 .year');
            const infoText = (document.querySelector('#info') || {}).innerText || '';
            const imdbMatch = infoText.match(/tt\\d{7,9}/);
            const ratingInput = document.querySelector('#n_rating');
            const statusText = (document.querySelector('#interest_sect_level') || {}).innerText || '';
            let watchStatus = null;
            if (statusText.includes('我看过这部电影')) watchStatus = 'watched';
            else if (statusText.includes('我想看这部电影')) watchStatus = 'wanted';
            else if (statusText.includes('我在看')) watchStatus = 'watching';

            items.push({
                doubanId: doubanId,
                title: titleEl ? titleEl.innerText.trim() : document.title.replace('(豆瓣)', '').trim(),
                score: scoreEl ? parseFloat(scoreEl.innerText.trim()) : null,
                voteCount: votesEl ? parseInt(votesEl.innerText.trim(), 10) : null,
                imdbId: imdbMatch ? imdbMatch[0] : null,
                watchStatus: watchStatus,
                userRating: ratingInput && ratingInput.value ? parseInt(ratingInput.value, 10) : null,
                releaseYear: yearEl ? parseInt(yearEl.innerText.replace(/[^0-9]/g, ''), 10) : null
            });
        }

        // Case 2: User collect / wish / do list pages
        let listStatus = 'watched';
        if (href.includes('/wish')) listStatus = 'wanted';
        else if (href.includes('/do')) listStatus = 'watching';

        document.querySelectorAll('.grid-view .item').forEach(node => {
            const link = node.querySelector('.title a');
            if (!link) return;
            const m = (link.getAttribute('href') || '').match(/subject\\/(\\d+)/);
            if (!m) return;
            const rawTitle = (link.innerText || '').split('/')[0].trim();
            const ratingSpan = node.querySelector('[class^="rating"][class$="-t"]');
            let userRating = null;
            if (ratingSpan) {
                const rm = ratingSpan.className.match(/rating(\\d)-t/);
                if (rm) userRating = parseInt(rm[1], 10);
            }
            const intro = (node.querySelector('.intro') || {}).innerText || '';
            const ym = intro.match(/(19|20)\\d{2}/);
            items.push({
                doubanId: m[1],
                title: rawTitle,
                score: null,
                voteCount: null,
                imdbId: null,
                watchStatus: listStatus,
                userRating: userRating,
                releaseYear: ym ? parseInt(ym[0], 10) : null
            });
        });

        return JSON.stringify(items);
    })();
    """

    /// Channel A: Rate-limited public search lookup via Douban suggest endpoint.
    public func lookupPublicSummary(query: String) async throws -> DoubanBrowserSyncItem? {
        let elapsed = Date().timeIntervalSince(lastRequestDate)
        if elapsed < minimumIntervalSeconds {
            let waitNs = UInt64((minimumIntervalSeconds - elapsed) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: waitNs)
        }
        lastRequestDate = Date()

        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://movie.douban.com/j/subject_suggest?q=\(encoded)") else {
            return nil
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 8.0
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("https://movie.douban.com/", forHTTPHeaderField: "Referer")

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw ZReelError.networkError("豆瓣公开通道触发风控或限流，请在「磁力猎手」打开豆瓣页执行协同同步")
        }

        struct SuggestItem: Decodable {
            let id: String
            let title: String
            let year: String?
            let type: String?
        }

        let decoded = try JSONDecoder().decode([SuggestItem].self, from: data)
        guard let first = decoded.first(where: { $0.type == "movie" || $0.type == nil }) ?? decoded.first else {
            return nil
        }
        return DoubanBrowserSyncItem(
            doubanId: first.id,
            title: first.title,
            releaseYear: first.year.flatMap(Int.init)
        )
    }

    /// Zero-API-key candidate search via Douban public suggest endpoint (supports Chinese & English titles).
    public func searchCandidates(
        query: String,
        targetYear: Int? = nil,
        preferredType: MediaType? = nil
    ) async -> [DoubanEnrichedMetadata] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let elapsed = Date().timeIntervalSince(lastRequestDate)
        if elapsed < 0.8 {
            try? await Task.sleep(nanoseconds: UInt64((0.8 - elapsed) * 1_000_000_000))
        }
        lastRequestDate = Date()

        guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let suggestURL = URL(string: "https://movie.douban.com/j/subject_suggest?q=\(encoded)") else {
            return []
        }

        var req = URLRequest(url: suggestURL)
        req.timeoutInterval = 8.0
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        req.setValue("https://movie.douban.com/", forHTTPHeaderField: "Referer")

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            return []
        }
        return Self.parseSuggestCandidates(data: data, targetYear: targetYear, preferredType: preferredType)
    }

    /// Enriches a chosen Douban candidate by fetching its subject detail page for score, votes, director, cast, overview & IMDb ID.
    public func fetchSubjectDetails(for base: DoubanEnrichedMetadata) async -> DoubanEnrichedMetadata {
        guard let pageURL = URL(string: "https://movie.douban.com/subject/\(base.doubanId)/") else {
            return base
        }
        var pageReq = URLRequest(url: pageURL)
        pageReq.timeoutInterval = 8.0
        pageReq.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        pageReq.setValue("https://movie.douban.com/", forHTTPHeaderField: "Referer")

        if let (pageData, pageResp) = try? await URLSession.shared.data(for: pageReq),
           let pageHTTP = pageResp as? HTTPURLResponse, pageHTTP.statusCode == 200,
           let html = String(data: pageData, encoding: .utf8) {
            return Self.parseSubjectPageMetadata(html: html, fallback: base)
        }
        return base
    }

    /// Zero-API-key rich metadata lookup via Douban public suggest + subject JSON-LD.
    /// Ideal for Chinese/CJK titles (returns Chinese title, English `sub_title`, poster, Douban score & IMDb ID).
    public func lookupPublicEnrichment(
        query: String,
        targetYear: Int? = nil,
        preferredType: MediaType? = nil
    ) async -> DoubanEnrichedMetadata? {
        let candidates = await searchCandidates(query: query, targetYear: targetYear, preferredType: preferredType)
        guard let base = candidates.first else { return nil }
        return await fetchSubjectDetails(for: base)
    }

    public static func parseSuggestCandidates(
        data: Data,
        targetYear: Int? = nil,
        preferredType: MediaType? = nil
    ) -> [DoubanEnrichedMetadata] {
        struct SuggestItem: Decodable {
            let id: String
            let title: String
            let sub_title: String?
            let year: String?
            let img: String?
            let type: String?
            let episode: String?
        }

        guard let list = try? JSONDecoder().decode([SuggestItem].self, from: data), !list.isEmpty else {
            return []
        }
        let mediaOnly = list.filter { $0.type == "movie" || $0.type == nil }
        let pool = mediaOnly.isEmpty ? list : mediaOnly

        let ranked = pool.sorted { a, b in
            let scoreA = Self.scoreSuggest(yearStr: a.year, episode: a.episode, targetYear: targetYear, preferredType: preferredType)
            let scoreB = Self.scoreSuggest(yearStr: b.year, episode: b.episode, targetYear: targetYear, preferredType: preferredType)
            return scoreA > scoreB
        }

        return ranked.map { item in
            let isTV = !(item.episode ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let poster = item.img.flatMap { $0.hasPrefix("http") ? $0.replacingOccurrences(of: "/s_ratio_poster/", with: "/l_ratio_poster/") : nil }
            return DoubanEnrichedMetadata(
                doubanId: item.id,
                title: item.title.trimmingCharacters(in: .whitespacesAndNewlines),
                subTitle: (item.sub_title ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                releaseYear: item.year.flatMap { Int($0.prefix(4)) },
                mediaType: isTV ? .tv : (preferredType ?? .movie),
                posterURL: poster
            )
        }
    }

    public static func parseSuggestResponse(
        data: Data,
        targetYear: Int? = nil,
        preferredType: MediaType? = nil
    ) -> DoubanEnrichedMetadata? {
        parseSuggestCandidates(data: data, targetYear: targetYear, preferredType: preferredType).first
    }

    private static func scoreSuggest(
        yearStr: String?,
        episode: String?,
        targetYear: Int?,
        preferredType: MediaType?
    ) -> Int {
        var score = 0
        let hasEp = !(episode ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if let preferredType {
            if (preferredType == .tv && hasEp) || (preferredType == .movie && !hasEp) {
                score += 20
            }
        }
        if let targetYear, let yStr = yearStr, let y = Int(yStr.prefix(4)) {
            if y == targetYear { score += 30 }
            else if abs(y - targetYear) <= 1 { score += 15 }
        }
        return score
    }

    public static func parseSubjectPageMetadata(
        html: String,
        fallback: DoubanEnrichedMetadata
    ) -> DoubanEnrichedMetadata {
        var poster = fallback.posterURL
        var score = fallback.score
        var votes = fallback.voteCount
        var director = fallback.director
        var cast = fallback.cast
        var overview = fallback.overview
        var imdbId = fallback.imdbId
        var mediaType = fallback.mediaType
        var year = fallback.releaseYear

        // Extract IMDb ID (`tt1234567`) from Douban #info block
        if let regex = try? NSRegularExpression(pattern: #"\b(tt\d{7,9})\b"#),
           let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
           let r = Range(match.range(at: 1), in: html) {
            imdbId = String(html[r])
        }

        // Extract Schema.org JSON-LD block
        let ldPattern = #"<script\s+type="application/ld\+json"[^>]*>([\s\S]*?)</script>"#
        if let regex = try? NSRegularExpression(pattern: ldPattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
           let r = Range(match.range(at: 1), in: html) {
            let rawJSON = String(html[r])
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: " ")
            if let data = rawJSON.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let typeStr = obj["@type"] as? String, typeStr.lowercased().contains("tv") {
                    mediaType = .tv
                }
                if let img = obj["image"] as? String, img.hasPrefix("http") {
                    poster = img.replacingOccurrences(of: "/s_ratio_poster/", with: "/l_ratio_poster/")
                }
                if let desc = obj["description"] as? String, !desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    overview = desc.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if let pub = obj["datePublished"] as? String, pub.count >= 4, let y = Int(pub.prefix(4)) {
                    year = y
                }
                if let agg = obj["aggregateRating"] as? [String: Any] {
                    if let rv = agg["ratingValue"] as? String, let d = Double(rv), d > 0 {
                        score = d
                    } else if let d = agg["ratingValue"] as? Double, d > 0 {
                        score = d
                    }
                    if let rc = agg["ratingCount"] as? String, let v = Int(rc) {
                        votes = v
                    } else if let v = agg["ratingCount"] as? Int {
                        votes = v
                    }
                }
                if let dirs = obj["director"] as? [[String: Any]],
                   let firstDir = dirs.first?["name"] as? String {
                    director = firstDir.split(separator: " ").first.map(String.init) ?? firstDir
                }
                if let actors = obj["actor"] as? [[String: Any]] {
                    let names = actors.prefix(6).compactMap { a -> String? in
                        guard let n = a["name"] as? String else { return nil }
                        return n.split(separator: " ").first.map(String.init) ?? n
                    }
                    if !names.isEmpty { cast = names }
                }
            }
        }

        return DoubanEnrichedMetadata(
            doubanId: fallback.doubanId,
            title: fallback.title,
            subTitle: fallback.subTitle,
            releaseYear: year,
            mediaType: mediaType,
            posterURL: poster,
            score: score,
            voteCount: votes,
            imdbId: imdbId,
            director: director,
            cast: cast,
            overview: overview
        )
    }

    /// Merges browser-extracted Douban items (Channel B) into local SQLite library.
    public static func mergeSyncedItems(_ items: [DoubanBrowserSyncItem], into database: LibraryDatabase) throws -> DoubanSyncSummary {
        var matched = 0
        var created = 0
        var updatedRatings = 0
        let allExisting = try database.fetchAllMedia()

        for entry in items {
            let existing = allExisting.first { item in
                if let dId = item.doubanId, dId == entry.doubanId { return true }
                if let iId = entry.imdbId, !iId.isEmpty, item.imdbId == iId { return true }
                return item.title.caseInsensitiveCompare(entry.title) == .orderedSame
            }

            if var target = existing {
                matched += 1
                target.doubanId = entry.doubanId
                if let imdb = entry.imdbId, target.imdbId == nil { target.imdbId = imdb }
                if let statusRaw = entry.watchStatus, let ws = WatchStatus(rawValue: statusRaw) {
                    target.activity.watchStatus = ws
                }
                if let ur = entry.userRating, ur > 0 {
                    target.activity.userRating = min(5, max(1, ur))
                }
                if let score = entry.score, score > 0 {
                    target.ratings.removeAll { $0.source == .douban }
                    target.ratings.append(ExternalRating(
                        mediaId: target.id,
                        source: .douban,
                        score: score,
                        voteCount: entry.voteCount ?? 0
                    ))
                    updatedRatings += 1
                }
                try database.upsertMediaItem(target)
            } else {
                let id = "douban-\(entry.doubanId)"
                var ratings: [ExternalRating] = []
                if let score = entry.score, score > 0 {
                    ratings.append(ExternalRating(
                        mediaId: id,
                        source: .douban,
                        score: score,
                        voteCount: entry.voteCount ?? 0
                    ))
                    updatedRatings += 1
                }
                let ws = entry.watchStatus.flatMap(WatchStatus.init(rawValue:)) ?? .wanted
                let newItem = MediaItem(
                    id: id,
                    frameCode: String(format: "%02dD", allExisting.count + created + 1),
                    title: entry.title,
                    originalTitle: entry.title,
                    releaseYear: entry.releaseYear ?? 2024,
                    overview: "通过 ZReel 豆瓣浏览器协同通道同步入库。",
                    imdbId: entry.imdbId,
                    doubanId: entry.doubanId,
                    matchConfidence: 95,
                    ratings: ratings,
                    activity: UserActivity(
                        mediaId: id,
                        isFavorite: (entry.userRating ?? 0) >= 4,
                        watchStatus: ws,
                        userRating: entry.userRating ?? 0
                    )
                )
                try database.upsertMediaItem(newItem)
                created += 1
            }
        }

        return DoubanSyncSummary(matchedExisting: matched, createdNew: created, updatedRatings: updatedRatings)
    }

    /// Channel C: Imports IMDb Export CSV (`Const,Your Rating,Title,Year,IMDb Rating,Num Votes,...`)
    /// or Douban Backup CSV (`标题,豆瓣ID,评分,我的评分,状态,年份`).
    public static func importRatingsCSV(_ csvText: String, into database: LibraryDatabase) throws -> DoubanSyncSummary {
        let lines = csvText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
        guard lines.count >= 2 else {
            return DoubanSyncSummary(matchedExisting: 0, createdNew: 0, updatedRatings: 0)
        }

        let headers = parseCSVRow(lines[0]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let isIMDbExport = headers.contains("const") && headers.contains("title")

        var syncedItems: [DoubanBrowserSyncItem] = []
        var matched = 0
        var created = 0
        var updatedRatings = 0
        let allExisting = try database.fetchAllMedia()

        if isIMDbExport {
            let constIdx = headers.firstIndex(of: "const") ?? 0
            let titleIdx = headers.firstIndex(of: "title") ?? 5
            let yearIdx = headers.firstIndex(of: "year")
            let imdbScoreIdx = headers.firstIndex(of: "imdb rating")
            let votesIdx = headers.firstIndex(of: "num votes")
            let userRatingIdx = headers.firstIndex(of: "your rating")

            for line in lines.dropFirst() {
                let cols = parseCSVRow(line)
                guard cols.count > max(constIdx, titleIdx) else { continue }
                let imdbId = cols[constIdx].trimmingCharacters(in: .whitespaces)
                let title = cols[titleIdx].trimmingCharacters(in: .whitespaces)
                guard !title.isEmpty else { continue }
                let year = yearIdx.flatMap { cols.indices.contains($0) ? Int(cols[$0]) : nil } ?? 2024
                let score = imdbScoreIdx.flatMap { cols.indices.contains($0) ? Double(cols[$0]) : nil }
                let votes = votesIdx.flatMap { cols.indices.contains($0) ? Int(cols[$0]) : nil } ?? 0
                let userRating10 = userRatingIdx.flatMap { cols.indices.contains($0) ? Int(cols[$0]) : nil } ?? 0
                let userStars = userRating10 > 0 ? max(1, min(5, Int((Double(userRating10) / 2.0).rounded()))) : 0

                if var existing = allExisting.first(where: { $0.imdbId == imdbId || $0.title.caseInsensitiveCompare(title) == .orderedSame }) {
                    matched += 1
                    existing.imdbId = imdbId
                    if userStars > 0 { existing.activity.userRating = userStars }
                    if let score, score > 0 {
                        existing.ratings.removeAll { $0.source == .imdb }
                        existing.ratings.append(ExternalRating(mediaId: existing.id, source: .imdb, score: score, voteCount: votes))
                        updatedRatings += 1
                    }
                    try database.upsertMediaItem(existing)
                } else {
                    let id = "imdb-\(imdbId)"
                    var ratings: [ExternalRating] = []
                    if let score, score > 0 {
                        ratings.append(ExternalRating(mediaId: id, source: .imdb, score: score, voteCount: votes))
                        updatedRatings += 1
                    }
                    let item = MediaItem(
                        id: id,
                        frameCode: String(format: "%02dI", allExisting.count + created + 1),
                        title: title,
                        originalTitle: title,
                        releaseYear: year,
                        overview: "通过 IMDb CSV 导出文件导入片库。",
                        imdbId: imdbId,
                        matchConfidence: 96,
                        ratings: ratings,
                        activity: UserActivity(mediaId: id, isFavorite: userStars >= 4, watchStatus: userStars > 0 ? .watched : .wanted, userRating: userStars)
                    )
                    try database.upsertMediaItem(item)
                    created += 1
                }
            }
            return DoubanSyncSummary(matchedExisting: matched, createdNew: created, updatedRatings: updatedRatings)
        } else {
            // Douban CSV
            let titleIdx = headers.firstIndex(where: { $0.contains("标题") || $0 == "title" }) ?? 0
            let idIdx = headers.firstIndex(where: { $0.contains("id") || $0.contains("链接") || $0.contains("url") })
            let scoreIdx = headers.firstIndex(where: { $0 == "评分" || $0 == "豆瓣评分" || $0 == "score" })
            let myScoreIdx = headers.firstIndex(where: { $0.contains("我的评分") || $0.contains("个人评分") || $0 == "rating" })
            let statusIdx = headers.firstIndex(where: { $0.contains("状态") || $0 == "status" })
            let yearIdx = headers.firstIndex(where: { $0.contains("年份") || $0 == "year" })

            for (rowNum, line) in lines.dropFirst().enumerated() {
                let cols = parseCSVRow(line)
                guard cols.indices.contains(titleIdx) else { continue }
                let title = cols[titleIdx].trimmingCharacters(in: .whitespaces)
                guard !title.isEmpty else { continue }
                let rawId = idIdx.flatMap { cols.indices.contains($0) ? cols[$0] : nil } ?? "csv-\(rowNum)"
                let doubanId = extractDoubanId(from: rawId) ?? rawId
                let score = scoreIdx.flatMap { cols.indices.contains($0) ? Double(cols[$0]) : nil }
                let myRating = myScoreIdx.flatMap { cols.indices.contains($0) ? Int(cols[$0]) : nil }
                let year = yearIdx.flatMap { cols.indices.contains($0) ? Int(cols[$0]) : nil }
                let rawStatus = statusIdx.flatMap { cols.indices.contains($0) ? cols[$0] : nil } ?? ""
                let status: String
                if rawStatus.contains("想看") || rawStatus.lowercased() == "wanted" { status = "wanted" }
                else if rawStatus.contains("在看") || rawStatus.lowercased() == "watching" { status = "watching" }
                else { status = "watched" }

                syncedItems.append(DoubanBrowserSyncItem(
                    doubanId: doubanId,
                    title: title,
                    score: score,
                    watchStatus: status,
                    userRating: myRating,
                    releaseYear: year
                ))
            }
            return try mergeSyncedItems(syncedItems, into: database)
        }
    }

    public static func extractDoubanId(from input: String) -> String? {
        if let regex = try? NSRegularExpression(pattern: #"subject/(\d+)"#),
           let match = regex.firstMatch(in: input, range: NSRange(input.startIndex..., in: input)),
           let range = Range(match.range(at: 1), in: input) {
            return String(input[range])
        }
        let digits = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !digits.isEmpty && digits.allSatisfy(\.isNumber) {
            return digits
        }
        return nil
    }

    private static func parseCSVRow(_ line: String) -> [String] {
        var fields: [String] = []
        var current = ""
        var inQuotes = false
        for ch in line {
            if ch == "\"" {
                inQuotes.toggle()
            } else if ch == "," && !inQuotes {
                fields.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        fields.append(current)
        return fields
    }
}
