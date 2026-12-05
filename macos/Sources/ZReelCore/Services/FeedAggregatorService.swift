import Foundation

public struct AggregatedSearchResult: Identifiable, Hashable, Sendable {
    public let id: String
    public let pluginName: String
    public let title: String
    public let uri: String
    public let infoHash: String?
    public let sizeBytes: Int64
    public let seeders: Int
    public let peers: Int
    public let publishedDate: String
    public let parsed: ParsedMediaFilename
    public let sourceType: SourceType
    public let posterURL: String?
    public let year: Int?
    public let remarks: String
    public let episodes: [VodEpisodeLink]
    public let latencyMs: Int?

    public init(
        pluginName: String,
        title: String,
        uri: String,
        sizeBytes: Int64 = 0,
        seeders: Int = 0,
        peers: Int = 0,
        publishedDate: String = "",
        sourceType: SourceType = .magnet,
        posterURL: String? = nil,
        year: Int? = nil,
        remarks: String = "",
        episodes: [VodEpisodeLink] = [],
        latencyMs: Int? = nil
    ) {
        let hash = MediaFilenameParser.extractInfoHash(from: uri)
        self.id = "\(pluginName)-\(hash ?? uri)"
        self.pluginName = pluginName
        self.title = title
        self.uri = uri
        self.infoHash = hash
        self.sizeBytes = sizeBytes
        self.seeders = seeders
        self.peers = peers
        self.publishedDate = publishedDate
        self.parsed = MediaFilenameParser.parse(title)
        self.sourceType = sourceType
        self.posterURL = posterURL
        self.year = year ?? self.parsed.releaseYear
        self.remarks = remarks
        self.episodes = episodes
        self.latencyMs = latencyMs
    }

    public var formattedSize: String {
        if sourceType == .hlsStream {
            return episodes.count > 1 ? "共 \(episodes.count) 集 · HLS" : (remarks.isEmpty ? "HLS 点播" : remarks)
        }
        return sizeBytes > 0 ? ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file) : "未知体积"
    }
}

public struct StreamingSearchBatch: Sendable {
    public let pluginId: String
    public let pluginName: String
    public let latencyMs: Int
    public let results: [AggregatedSearchResult]
    public let errorMessage: String?

    public init(
        pluginId: String,
        pluginName: String,
        latencyMs: Int,
        results: [AggregatedSearchResult],
        errorMessage: String? = nil
    ) {
        self.pluginId = pluginId
        self.pluginName = pluginName
        self.latencyMs = latencyMs
        self.results = results
        self.errorMessage = errorMessage
    }
}

public enum AggregatorSortOrder: String, CaseIterable, Identifiable, Sendable {
    case seeders = "按做种数"
    case resolution = "按清晰度"
    case size = "按体积"

    public var id: String { rawValue }
}

/// Copyright-neutral Apple CMS v10 (HLS VOD), Torznab (Jackett / Prowlarr), RSS, and Custom JSON aggregator.
/// Ships with zero built-in piracy endpoints; users explicitly configure or import their own plugins.
public enum FeedAggregatorService {
    /// Streams results source-by-source as each plugin responds (fast sources render immediately).
    public static func streamSearch(
        query: String,
        plugins: [FeedPluginConfig]
    ) -> AsyncStream<StreamingSearchBatch> {
        let enabled = plugins.filter(\.isEnabled)
        return AsyncStream { continuation in
            let task = Task {
                await withTaskGroup(of: StreamingSearchBatch.self) { group in
                    for plugin in enabled {
                        group.addTask {
                            let start = Date()
                            do {
                                let raw = try await querySinglePlugin(plugin, query: query)
                                let ms = max(1, Int(Date().timeIntervalSince(start) * 1000))
                                let tagged = raw.map { r in
                                    AggregatedSearchResult(
                                        pluginName: r.pluginName,
                                        title: r.title,
                                        uri: r.uri,
                                        sizeBytes: r.sizeBytes,
                                        seeders: r.seeders,
                                        peers: r.peers,
                                        publishedDate: r.publishedDate,
                                        sourceType: r.sourceType,
                                        posterURL: r.posterURL,
                                        year: r.year,
                                        remarks: r.remarks,
                                        episodes: r.episodes,
                                        latencyMs: ms
                                    )
                                }
                                return StreamingSearchBatch(
                                    pluginId: plugin.id,
                                    pluginName: plugin.name,
                                    latencyMs: ms,
                                    results: tagged
                                )
                            } catch {
                                let ms = max(1, Int(Date().timeIntervalSince(start) * 1000))
                                ZReelLogger.sync.warning("Feed plugin \(plugin.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                                return StreamingSearchBatch(
                                    pluginId: plugin.id,
                                    pluginName: plugin.name,
                                    latencyMs: ms,
                                    results: [],
                                    errorMessage: error.localizedDescription
                                )
                            }
                        }
                    }
                    for await batch in group {
                        if Task.isCancelled { break }
                        continuation.yield(batch)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public static func search(
        query: String,
        plugins: [FeedPluginConfig],
        sortBy: AggregatorSortOrder = .seeders
    ) async -> [AggregatedSearchResult] {
        var allResults: [AggregatedSearchResult] = []
        for await batch in streamSearch(query: query, plugins: plugins) {
            allResults.append(contentsOf: batch.results)
        }
        return sortResults(deduplicate(allResults), by: sortBy)
    }

    /// Probes latency (ms) of an HTTP/HTTPS stream or API endpoint for source health checks & in-theater switching.
    public static func probeLatencyMs(urlString: String, timeoutSeconds: Double = 4.0) async -> Int? {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = timeoutSeconds
        req.setValue("ZReel/1.6", forHTTPHeaderField: "User-Agent")
        let start = Date()
        if let (_, resp) = try? await URLSession.shared.data(for: req),
           let http = resp as? HTTPURLResponse,
           (200...405).contains(http.statusCode) {
            return max(1, Int(Date().timeIntervalSince(start) * 1000))
        }
        // Fallback lightweight GET Range 0-0 for servers disallowing HEAD
        req.httpMethod = "GET"
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let start2 = Date()
        if let (_, resp) = try? await URLSession.shared.data(for: req),
           let http = resp as? HTTPURLResponse,
           (200...399).contains(http.statusCode) {
            return max(1, Int(Date().timeIntervalSince(start2) * 1000))
        }
        return nil
    }

    public static func querySinglePlugin(_ plugin: FeedPluginConfig, query: String) async throws -> [AggregatedSearchResult] {
        let url = try buildRequestURL(for: plugin, query: query)
        var req = URLRequest(url: url)
        req.timeoutInterval = 10.0
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("插件 \(plugin.name) 返回 HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)")
        }

        switch plugin.kind {
        case .appleCMS:
            return try parseAppleCMSJSON(data: data, pluginName: plugin.name)
        case .torznab, .rss:
            let items = parseTorznabOrRSS(data: data, pluginName: plugin.name)
            if plugin.kind == .rss && !query.trimmingCharacters(in: .whitespaces).isEmpty {
                return items.filter { $0.title.localizedCaseInsensitiveContains(query) }
            }
            return items
        case .json:
            return try parseCustomJSON(data: data, pluginName: plugin.name, filterQuery: query)
        }
    }

    public static func buildRequestURL(for plugin: FeedPluginConfig, query: String) throws -> URL {
        let trimmed = plugin.endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed) else {
            throw ZReelError.invalidParameter("插件地址无效：\(trimmed)")
        }

        switch plugin.kind {
        case .appleCMS:
            var items = components.queryItems ?? []
            items.removeAll { $0.name == "ac" || $0.name == "wd" }
            items.append(URLQueryItem(name: "ac", value: "videolist"))
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty {
                items.append(URLQueryItem(name: "wd", value: q))
            }
            components.queryItems = items
        case .torznab:
            var items = components.queryItems ?? []
            items.append(URLQueryItem(name: "t", value: "search"))
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                items.append(URLQueryItem(name: "q", value: query))
            }
            if !plugin.apiKey.isEmpty {
                items.append(URLQueryItem(name: "apikey", value: plugin.apiKey))
            }
            components.queryItems = items
        case .rss:
            if trimmed.contains("{query}") {
                let enc = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
                guard let replaced = URL(string: trimmed.replacingOccurrences(of: "{query}", with: enc)) else {
                    throw ZReelError.invalidParameter("RSS 模板地址无效")
                }
                return replaced
            }
        case .json:
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                var items = components.queryItems ?? []
                items.append(URLQueryItem(name: "q", value: query))
                if !plugin.apiKey.isEmpty {
                    items.append(URLQueryItem(name: "apikey", value: plugin.apiKey))
                }
                components.queryItems = items
            }
        }

        guard let finalURL = components.url else {
            throw ZReelError.invalidParameter("无法构建插件请求 URL")
        }
        return finalURL
    }

    /// Parses standard Torznab (Jackett/Prowlarr) and RSS 2.0 XML feeds.
    public static func parseTorznabOrRSS(data: Data, pluginName: String) -> [AggregatedSearchResult] {
        let delegate = TorznabXMLDelegate(pluginName: pluginName)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.results
    }

    /// Parses custom JSON feeds shaped as `[...]` or `{"items": [...]}` / `{"results": [...]}`.
    public static func parseCustomJSON(
        data: Data,
        pluginName: String,
        filterQuery: String = ""
    ) throws -> [AggregatedSearchResult] {
        struct Entry: Decodable {
            let title: String
            let magnet: String?
            let uri: String?
            let link: String?
            let size: Int64?
            let seeders: Int?
            let peers: Int?
            let pubDate: String?
        }
        struct Wrapper: Decodable {
            let items: [Entry]?
            let results: [Entry]?
        }

        let entries: [Entry]
        if let array = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = array
        } else {
            let wrapped = try JSONDecoder().decode(Wrapper.self, from: data)
            entries = wrapped.items ?? wrapped.results ?? []
        }

        let trimmed = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.compactMap { e -> AggregatedSearchResult? in
            guard let uri = e.magnet ?? e.uri ?? e.link, !uri.isEmpty else { return nil }
            if !trimmed.isEmpty && !e.title.localizedCaseInsensitiveContains(trimmed) {
                return nil
            }
            return AggregatedSearchResult(
                pluginName: pluginName,
                title: e.title,
                uri: uri,
                sizeBytes: e.size ?? 0,
                seeders: e.seeders ?? 0,
                peers: e.peers ?? 0,
                publishedDate: e.pubDate ?? ""
            )
        }
    }

    /// Parses standard Apple CMS v10 JSON (`?ac=videolist&wd=...`) responses and extracts multi-episode `.m3u8` lists.
    public static func parseAppleCMSJSON(data: Data, pluginName: String) throws -> [AggregatedSearchResult] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["list"] as? [[String: Any]] else {
            return []
        }

        return list.compactMap { item -> AggregatedSearchResult? in
            let title = ((item["vod_name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }

            let playFrom = (item["vod_play_from"] as? String) ?? ""
            let playURLRaw = (item["vod_play_url"] as? String) ?? ""
            let episodes = parseAppleCMSEpisodes(playFrom: playFrom, playURL: playURLRaw)
            guard let firstEp = episodes.first else { return nil }

            let remarks = (item["vod_remarks"] as? String) ?? ""
            let poster = (item["vod_pic"] as? String).flatMap { $0.hasPrefix("http") ? $0 : nil }
            let yearStr = (item["vod_year"] as? String) ?? (item["vod_year"] as? Int).map(String.init) ?? ""
            let year = Int(yearStr.prefix(4))
            let pubDate = (item["vod_time"] as? String) ?? ""

            return AggregatedSearchResult(
                pluginName: pluginName,
                title: remarks.isEmpty ? title : "\(title) · \(remarks)",
                uri: firstEp.url,
                sizeBytes: 0,
                seeders: 999,
                peers: episodes.count,
                publishedDate: pubDate,
                sourceType: .hlsStream,
                posterURL: poster,
                year: year,
                remarks: remarks,
                episodes: episodes
            )
        }
    }

    /// Parses Apple CMS `vod_play_from` + `vod_play_url` (`$$$` separates sources, `#` separates episodes, `$` separates title/url).
    /// Prioritizes `.m3u8` HLS groups over web-player iframe groups.
    public static func parseAppleCMSEpisodes(playFrom: String, playURL: String) -> [VodEpisodeLink] {
        let fromGroups = playFrom.components(separatedBy: "$$$")
        let urlGroups = playURL.components(separatedBy: "$$$")
        var bestGroupEpisodes: [VodEpisodeLink] = []
        var bestIsM3U8 = false

        for (groupIdx, rawGroup) in urlGroups.enumerated() {
            let groupTag = groupIdx < fromGroups.count ? fromGroups[groupIdx].lowercased() : ""
            var parsedEps: [VodEpisodeLink] = []
            let entries = rawGroup.components(separatedBy: "#")
            for (epIdx, entry) in entries.enumerated() {
                let cleaned = entry.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { continue }
                let parts = cleaned.components(separatedBy: "$")
                let epTitle: String
                let epURL: String
                if parts.count >= 2 {
                    epTitle = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                    epURL = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    epTitle = "第 \(epIdx + 1) 集"
                    epURL = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard epURL.lowercased().hasPrefix("http://") || epURL.lowercased().hasPrefix("https://") else {
                    continue
                }
                parsedEps.append(VodEpisodeLink(index: parsedEps.count, title: epTitle.isEmpty ? "正片" : epTitle, url: epURL))
            }
            guard !parsedEps.isEmpty else { continue }
            let isM3U8 = groupTag.contains("m3u8") || parsedEps.contains { $0.url.lowercased().contains(".m3u8") }
            if bestGroupEpisodes.isEmpty || (isM3U8 && !bestIsM3U8) || (isM3U8 == bestIsM3U8 && parsedEps.count > bestGroupEpisodes.count) {
                bestGroupEpisodes = parsedEps
                bestIsM3U8 = isM3U8
            }
        }
        return bestGroupEpisodes
    }

    /// Parses LibreTV (`api_site`), TVBox (`sites`), or plain JSON array subscription configs into Apple CMS plugins.
    public static func parseSubscriptionJSON(_ data: Data) -> [FeedPluginConfig] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var out: [FeedPluginConfig] = []
        var seenURLs = Set<String>()

        func appendIfValid(name: String, api: String) {
            let cleanAPI = api.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (cleanAPI.hasPrefix("http://") || cleanAPI.hasPrefix("https://")),
                  !cleanName.isEmpty,
                  seenURLs.insert(cleanAPI.lowercased()).inserted else { return }
            out.append(FeedPluginConfig(name: cleanName, kind: .appleCMS, endpointURL: cleanAPI, apiKey: "", isEnabled: true))
        }

        if let dict = root as? [String: Any] {
            // Format A: LibreTV `{"api_site": {"key": {"api": "...", "name": "..."}}}`
            if let apiSite = dict["api_site"] as? [String: Any] {
                for (key, val) in apiSite {
                    if let entry = val as? [String: Any], let api = entry["api"] as? String {
                        let name = (entry["name"] as? String) ?? key
                        appendIfValid(name: name, api: api)
                    }
                }
            }
            // Format B: TVBox / LibreTV v2 `{"sites": [{"name": "...", "api": "...", "type": 1}]}`
            if let sites = dict["sites"] as? [[String: Any]] {
                for site in sites {
                    let api = (site["api"] as? String) ?? (site["url"] as? String) ?? ""
                    let name = (site["name"] as? String) ?? (site["key"] as? String) ?? ""
                    appendIfValid(name: name, api: api)
                }
            }
            // Format C: `{"sources": [...]}`
            if let sources = dict["sources"] as? [[String: Any]] {
                for src in sources {
                    let api = (src["api"] as? String) ?? (src["url"] as? String) ?? ""
                    let name = (src["name"] as? String) ?? ""
                    appendIfValid(name: name, api: api)
                }
            }
        } else if let array = root as? [[String: Any]] {
            for entry in array {
                let api = (entry["api"] as? String) ?? (entry["url"] as? String) ?? ""
                let name = (entry["name"] as? String) ?? (entry["key"] as? String) ?? ""
                appendIfValid(name: name, api: api)
            }
        }
        return out
    }

    public static func fetchSubscriptionPlugins(from urlString: String) async throws -> [FeedPluginConfig] {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw ZReelError.invalidParameter("订阅地址必须为有效的 http(s):// JSON URL")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        req.setValue("ZReel/1.6", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("拉取订阅源失败（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        let parsed = parseSubscriptionJSON(data)
        guard !parsed.isEmpty else {
            throw ZReelError.invalidParameter("订阅 JSON 中未找到有效的苹果 CMS 点播源（支持 LibreTV / TVBox 格式）")
        }
        return parsed
    }

    public static func sortResults(_ results: [AggregatedSearchResult], by order: AggregatorSortOrder) -> [AggregatedSearchResult] {
        switch order {
        case .seeders:
            return results.sorted { $0.seeders > $1.seeders }
        case .size:
            return results.sorted { $0.sizeBytes > $1.sizeBytes }
        case .resolution:
            return results.sorted { resolutionRank($0.parsed.resolution) > resolutionRank($1.parsed.resolution) }
        }
    }

    private static func resolutionRank(_ res: String) -> Int {
        if res.contains("2160") || res.uppercased().contains("4K") { return 4 }
        if res.contains("1080") { return 3 }
        if res.contains("720") { return 2 }
        return 1
    }

    private static func deduplicate(_ list: [AggregatedSearchResult]) -> [AggregatedSearchResult] {
        var seen = Set<String>()
        var out: [AggregatedSearchResult] = []
        for item in list {
            let key = item.infoHash ?? item.uri
            if seen.insert(key).inserted {
                out.append(item)
            }
        }
        return out
    }
}

private final class TorznabXMLDelegate: NSObject, XMLParserDelegate {
    let pluginName: String
    var results: [AggregatedSearchResult] = []

    private var inItem = false
    private var currentElement = ""
    private var title = ""
    private var link = ""
    private var enclosureURL = ""
    private var magnetAttr = ""
    private var sizeBytes: Int64 = 0
    private var seeders = 0
    private var peers = 0
    private var pubDate = ""

    init(pluginName: String) {
        self.pluginName = pluginName
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let lower = elementName.lowercased()
        currentElement = lower

        if lower == "item" {
            inItem = true
            title = ""
            link = ""
            enclosureURL = ""
            magnetAttr = ""
            sizeBytes = 0
            seeders = 0
            peers = 0
            pubDate = ""
            return
        }

        guard inItem else { return }

        if lower == "enclosure" {
            if let url = attributeDict["url"] { enclosureURL = url }
            if let lenStr = attributeDict["length"], let len = Int64(lenStr), len > 0 {
                sizeBytes = len
            }
        } else if lower.hasSuffix(":attr") || lower == "attr" {
            let name = (attributeDict["name"] ?? "").lowercased()
            let val = attributeDict["value"] ?? ""
            switch name {
            case "seeders": seeders = Int(val) ?? seeders
            case "peers", "leechers": peers = Int(val) ?? peers
            case "size": if let s = Int64(val), s > 0 { sizeBytes = s }
            case "magneturl": magnetAttr = val
            default: break
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inItem else { return }
        switch currentElement {
        case "title": title += string
        case "link": link += string
        case "size":
            if let s = Int64(string.trimmingCharacters(in: .whitespacesAndNewlines)), s > 0 {
                sizeBytes = s
            }
        case "pubdate": pubDate += string
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard elementName.lowercased() == "item" else { return }
        inItem = false
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidateURI = [magnetAttr, enclosureURL, link]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""

        if !cleanTitle.isEmpty && !candidateURI.isEmpty {
            results.append(AggregatedSearchResult(
                pluginName: pluginName,
                title: cleanTitle,
                uri: candidateURI,
                sizeBytes: sizeBytes,
                seeders: seeders,
                peers: peers,
                publishedDate: pubDate.trimmingCharacters(in: .whitespacesAndNewlines)
            ))
        }
    }
}
