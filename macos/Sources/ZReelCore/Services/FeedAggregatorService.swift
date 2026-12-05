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

    public init(
        pluginName: String,
        title: String,
        uri: String,
        sizeBytes: Int64 = 0,
        seeders: Int = 0,
        peers: Int = 0,
        publishedDate: String = ""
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
    }

    public var formattedSize: String {
        sizeBytes > 0 ? ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file) : "未知体积"
    }
}

public enum AggregatorSortOrder: String, CaseIterable, Identifiable, Sendable {
    case seeders = "按做种数"
    case resolution = "按清晰度"
    case size = "按体积"

    public var id: String { rawValue }
}

/// Copyright-neutral Torznab (Jackett / Prowlarr), RSS, and Custom JSON aggregator.
/// Ships with zero built-in piracy endpoints; users explicitly configure their own plugins.
public enum FeedAggregatorService {
    public static func search(
        query: String,
        plugins: [FeedPluginConfig],
        sortBy: AggregatorSortOrder = .seeders
    ) async -> [AggregatedSearchResult] {
        let enabled = plugins.filter(\.isEnabled)
        guard !enabled.isEmpty else { return [] }

        var allResults: [AggregatedSearchResult] = []
        await withTaskGroup(of: [AggregatedSearchResult].self) { group in
            for plugin in enabled {
                group.addTask {
                    do {
                        return try await querySinglePlugin(plugin, query: query)
                    } catch {
                        ZReelLogger.sync.warning("Feed plugin \(plugin.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                        return []
                    }
                }
            }
            for await batch in group {
                allResults.append(contentsOf: batch)
            }
        }

        return sortResults(deduplicate(allResults), by: sortBy)
    }

    public static func querySinglePlugin(_ plugin: FeedPluginConfig, query: String) async throws -> [AggregatedSearchResult] {
        let url = try buildRequestURL(for: plugin, query: query)
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        req.setValue("ZReel/1.5", forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("插件 \(plugin.name) 返回 HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)")
        }

        switch plugin.kind {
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
