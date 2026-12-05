import Foundation

public enum TrendingCategory: String, CaseIterable, Identifiable, Sendable {
    case doubanMovies = "豆瓣热门电影"
    case doubanTV = "豆瓣热门剧集"
    case bangumiToday = "Bangumi 每日新番"

    public var id: String { rawValue }
    public var systemImage: String {
        switch self {
        case .doubanMovies: return "film"
        case .doubanTV: return "tv"
        case .bangumiToday: return "sparkles.tv"
        }
    }
}

/// Zero-API-key trending discovery feed (Douban Hot Movies/TV + Bangumi Daily Calendar).
/// Strictly separated from the user's personal cinema library so the default library stays 100% clean.
public actor TrendingDiscoverService {
    public static let shared = TrendingDiscoverService()

    public static let doubanMovieTags: [String] = ["热门", "最新", "豆瓣高分", "欧美", "华语", "日本", "韩国", "科幻", "动画"]
    public static let doubanTVTags: [String] = ["热门", "美剧", "英剧", "韩剧", "日剧", "国产剧", "港剧", "日本动画", "纪录片"]

    private struct CacheEntry {
        let fetchedAt: Date
        let cards: [TrendingMediaCard]
    }

    private var cache: [String: CacheEntry] = [:]
    private let ttlSeconds: TimeInterval = 15 * 60

    public init() {}

    public func fetchTrending(
        category: TrendingCategory,
        tag: String = "热门",
        forceRefresh: Bool = false
    ) async throws -> [TrendingMediaCard] {
        let effectiveTag = tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "热门" : tag
        let cacheKey = "\(category.rawValue)|\(effectiveTag)"
        if !forceRefresh,
           let cached = cache[cacheKey],
           Date().timeIntervalSince(cached.fetchedAt) < ttlSeconds,
           !cached.cards.isEmpty {
            return cached.cards
        }

        let cards: [TrendingMediaCard]
        switch category {
        case .doubanMovies:
            cards = try await fetchDoubanSubjects(type: "movie", tag: effectiveTag, mediaType: .movie)
        case .doubanTV:
            cards = try await fetchDoubanSubjects(type: "tv", tag: effectiveTag, mediaType: .tv)
        case .bangumiToday:
            cards = try await fetchBangumiCalendar()
        }

        cache[cacheKey] = CacheEntry(fetchedAt: Date(), cards: cards)
        return cards
    }

    private func fetchDoubanSubjects(type: String, tag: String, mediaType: MediaType) async throws -> [TrendingMediaCard] {
        let encodedTag = tag.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "%E7%83%AD%E9%97%A8"
        let urlStr = "https://movie.douban.com/j/search_subjects?type=\(type)&tag=\(encodedTag)&sort=recommend&page_limit=24&page_start=0"
        guard let url = URL(string: urlStr) else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        req.setValue("https://movie.douban.com/explore", forHTTPHeaderField: "Referer")

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("豆瓣热门接口暂不可用（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        return Self.parseDoubanSubjects(data: data, mediaType: mediaType)
    }

    private func fetchBangumiCalendar() async throws -> [TrendingMediaCard] {
        guard let url = URL(string: "https://api.bgm.tv/calendar") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0
        req.setValue("ZReel/1.6 (https://github.com/KaelZhang321/ZReel)", forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("Bangumi 每日放送接口暂不可用（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        // Calendar weekday: Sunday = 1 -> Bangumi 7, Monday = 2 -> Bangumi 1, ...
        let calWeekday = Calendar.current.component(.weekday, from: Date())
        let bgmWeekday = calWeekday == 1 ? 7 : (calWeekday - 1)
        return Self.parseBangumiCalendar(data: data, preferredWeekday: bgmWeekday)
    }

    // MARK: - Pure Parsers (Unit-Testable)

    public static func parseDoubanSubjects(data: Data, mediaType: MediaType) -> [TrendingMediaCard] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let subjects = obj["subjects"] as? [[String: Any]] else {
            return []
        }

        return subjects.compactMap { item -> TrendingMediaCard? in
            let title = ((item["title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            let id = (item["id"] as? String) ?? UUID().uuidString
            let rateStr = (item["rate"] as? String) ?? ""
            let score = Double(rateStr).flatMap { $0 > 0 ? $0 : nil }
            let cover = (item["cover"] as? String).flatMap { $0.hasPrefix("http") ? $0 : nil }
            let isNew = (item["is_new"] as? Bool) ?? false
            let badge = isNew ? "豆瓣新片" : (mediaType == .movie ? "豆瓣电影" : "豆瓣剧集")

            return TrendingMediaCard(
                id: "douban-\(id)",
                title: title,
                originalTitle: "",
                year: nil,
                score: score,
                posterURL: cover,
                sourceBadge: badge,
                mediaType: mediaType,
                summary: (item["episodes_info"] as? String) ?? ""
            )
        }
    }

    public static func parseBangumiCalendar(data: Data, preferredWeekday: Int? = nil) -> [TrendingMediaCard] {
        guard let days = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }

        // Put preferredWeekday (today) first, followed by remaining weekdays
        let orderedDays: [[String: Any]]
        if let target = preferredWeekday {
            let matching = days.filter { (($0["weekday"] as? [String: Any])?["id"] as? Int) == target }
            let others = days.filter { (($0["weekday"] as? [String: Any])?["id"] as? Int) != target }
            orderedDays = matching + others
        } else {
            orderedDays = days
        }

        var cards: [TrendingMediaCard] = []
        var seenIds = Set<String>()

        for day in orderedDays {
            let weekdayCN = ((day["weekday"] as? [String: Any])?["cn"] as? String) ?? "放送"
            guard let items = day["items"] as? [[String: Any]] else { continue }
            for item in items {
                let rawId = (item["id"] as? Int).map(String.init) ?? UUID().uuidString
                let cardId = "bgm-\(rawId)"
                guard seenIds.insert(cardId).inserted else { continue }

                let nameCN = ((item["name_cn"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let nameJP = ((item["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let title = nameCN.isEmpty ? nameJP : nameCN
                guard !title.isEmpty else { continue }

                let ratingDict = item["rating"] as? [String: Any]
                let score = (ratingDict?["score"] as? Double).flatMap { $0 > 0 ? $0 : nil }
                let images = item["images"] as? [String: Any]
                let poster = (images?["large"] as? String)
                    ?? (images?["common"] as? String)
                    ?? (images?["medium"] as? String)
                let airDate = (item["air_date"] as? String) ?? ""
                let year = Int(airDate.prefix(4))

                cards.append(TrendingMediaCard(
                    id: cardId,
                    title: title,
                    originalTitle: nameCN.isEmpty ? "" : nameJP,
                    year: year,
                    score: score,
                    posterURL: poster,
                    sourceBadge: "Bangumi · \(weekdayCN)",
                    mediaType: .tv,
                    summary: airDate.isEmpty ? "" : "首播 \(airDate)"
                ))
            }
        }
        return cards
    }
}
