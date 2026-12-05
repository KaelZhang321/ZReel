import AppKit
import Foundation
import WebKit
import ZReelCore

@MainActor
extension AppState {
    // MARK: - Multi-Tab Browser Helpers

    func triggerDoubanBrowserSync() {
        doubanSyncTriggerToken = UUID()
    }

    func addBrowserTab(urlString: String = "https://movie.douban.com/explore", incognito: Bool = false) {
        let tab = BrowserTab(title: incognito ? "无痕标签" : "新标签页", urlString: urlString, isIncognito: incognito)
        browserTabs.append(tab)
        activeBrowserTabId = tab.id
    }

    func clearBrowserPrivacyData() async {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        await WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast)
        try? database?.clearBrowserHistory()
        browserHistory = []
        showToast("已一键清除内置浏览器全部 Cookie、缓存与浏览历史")
    }

    // MARK: - Bookmarks, History & Custom Ad-Block Rules

    var isActiveTabBookmarked: Bool {
        guard let url = activeBrowserTab?.urlString else { return false }
        return browserBookmarks.contains { $0.url == url }
    }

    func toggleBookmarkForActiveTab() {
        guard let tab = activeBrowserTab, let database else { return }
        if let existing = browserBookmarks.first(where: { $0.url == tab.urlString }) {
            try? database.deleteBookmark(id: existing.id)
            browserBookmarks.removeAll { $0.id == existing.id }
            showToast("已移除书签：\(existing.title)")
        } else {
            let bm = BrowserBookmark(title: tab.title.isEmpty ? tab.urlString : tab.title, url: tab.urlString)
            try? database.upsertBookmark(bm)
            browserBookmarks = (try? database.fetchBookmarks()) ?? browserBookmarks
            showToast("已收藏书签：\(bm.title)")
        }
    }

    func deleteBookmark(_ bm: BrowserBookmark) {
        try? database?.deleteBookmark(id: bm.id)
        browserBookmarks.removeAll { $0.id == bm.id }
    }

    func recordHistoryIfNotIncognito(tabId: UUID, title: String, url: String) {
        guard let tab = browserTabs.first(where: { $0.id == tabId }), !tab.isIncognito else { return }
        try? database?.recordBrowserHistory(title: title, url: url)
        browserHistory = (try? database?.fetchBrowserHistory(limit: 60)) ?? browserHistory
    }

    func saveCustomAdblockDomains(rawText: String) {
        let lines = rawText
            .components(separatedBy: CharacterSet.newlines)
            .flatMap { $0.components(separatedBy: ",") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        do {
            try database?.replaceAdblockDomains(lines)
            customAdblockDomains = try database?.fetchAdblockDomains() ?? []
            adblockRulesVersion = UUID()
            showToast("已更新并热编译 \(customAdblockDomains.count) 条自定义域名拦截规则")
        } catch {
            showToast("保存广告拦截规则失败：\(error.localizedDescription)")
        }
    }

    /// Cross-checks a sniffed magnet against the local cinema library (by InfoHash or title+year) for instant X-Ray dedup.
    func existingLibraryMatch(for sniffed: SniffedMagnet) -> (media: MediaItem, hasLocal: Bool, highestRes: String)? {
        let needleTitle = sniffed.parsed.cleanTitle.lowercased()
        for item in mediaItems {
            if let hash = sniffed.infoHash?.lowercased(),
               item.sources.contains(where: { $0.infoHash?.lowercased() == hash }) {
                let hasLocal = item.sources.contains { $0.sourceType == .localFile }
                let bestRes = item.sources.first?.resolution ?? "已入库"
                return (item, hasLocal, bestRes)
            }
            let titleMatches = (!needleTitle.isEmpty && (item.title.lowercased() == needleTitle || item.originalTitle.lowercased() == needleTitle))
            if titleMatches {
                if let y = sniffed.parsed.releaseYear, abs(y - item.releaseYear) > 1 {
                    continue
                }
                let hasLocal = item.sources.contains { $0.sourceType == .localFile }
                let bestRes = item.sources.first(where: { $0.sourceType == .localFile })?.resolution
                    ?? item.sources.first?.resolution ?? "已入库"
                return (item, hasLocal, bestRes)
            }
        }
        return nil
    }

    func inspectClipboardForMagnet() {
        guard let raw = NSPasteboard.general.string(forType: .string) else {
            showToast("剪贴板中未检测到文本")
            return
        }
        if let expanded = MediaFilenameParser.expandBareInfoHashIfNeeded(raw) {
            playMagnetURI(expanded)
        } else if raw.lowercased().hasPrefix("ed2k://") {
            recordSniffedLinks([raw], from: "clipboard")
            showToast("已识别剪贴板 ed2k 链接并加入嗅探雷达")
        } else {
            showToast("剪贴板未包含磁力链接或 40 位 InfoHash")
        }
    }

    func closeBrowserTab(_ id: UUID) {
        guard browserTabs.count > 1, let idx = browserTabs.firstIndex(where: { $0.id == id }) else { return }
        browserTabs.remove(at: idx)
        if activeBrowserTabId == id {
            activeBrowserTabId = browserTabs[max(0, idx - 1)].id
        }
    }

    func navigateActiveTab(to urlString: String) {
        guard let idx = browserTabs.firstIndex(where: { $0.id == activeBrowserTabId }) else { return }
        browserTabs[idx].urlString = urlString
        browserTabs[idx].reloadToken = UUID()
    }

    func reloadActiveTab() {
        guard let idx = browserTabs.firstIndex(where: { $0.id == activeBrowserTabId }) else { return }
        browserTabs[idx].reloadToken = UUID()
    }

    func updateBrowserTabTitle(tabId: UUID, title: String) {
        guard let idx = browserTabs.firstIndex(where: { $0.id == tabId }) else { return }
        browserTabs[idx].title = title
    }

    func updateBrowserTabURL(tabId: UUID, urlString: String, triggerReload: Bool) {
        guard let idx = browserTabs.firstIndex(where: { $0.id == tabId }) else { return }
        browserTabs[idx].urlString = urlString
        if triggerReload {
            browserTabs[idx].reloadToken = UUID()
        } else {
            recordHistoryIfNotIncognito(tabId: tabId, title: browserTabs[idx].title, url: urlString)
        }
    }

    // MARK: - X-Ray Sniffer

    func recordSniffedLinks(_ links: [String], from pageURL: String) {
        var existing = Set(sniffedMagnets.map(\.id))
        var added = 0
        for raw in links {
            let hash = MediaFilenameParser.extractInfoHash(from: raw)
            let key = hash ?? raw
            guard existing.insert(key).inserted else { continue }
            let label = URLComponents(string: raw)?.queryItems?.first(where: { $0.name == "dn" })?.value
                ?? URL(string: raw)?.lastPathComponent
                ?? raw
            let sniffed = SniffedMagnet(
                uri: raw,
                rawLabel: label,
                infoHash: hash,
                parsed: MediaFilenameParser.parse(label),
                sourcePageURL: pageURL
            )
            sniffedMagnets.insert(sniffed, at: 0)
            added += 1
        }
        if added > 0 {
            showToast("X 光雷达嗅探到 \(added) 条新磁力/种子链接")
        }
    }

    func collectSniffedMagnet(_ sniffed: SniffedMagnet) {
        if sniffed.uri.lowercased().hasPrefix("magnet:?") {
            Task {
                await ingestMagnetToLibrary(sniffed.uri, overrideDisplayName: sniffed.rawLabel, autoPlay: false)
            }
            return
        }
        let id = "collected-\(sniffed.infoHash ?? UUID().uuidString)"
        let src = MediaSource(
            mediaId: id,
            sourceType: .torrent,
            displayName: "嗅探片源 · \(sniffed.parsed.resolution)",
            uri: sniffed.uri,
            infoHash: sniffed.infoHash,
            resolution: sniffed.parsed.resolution,
            dynamicRange: sniffed.parsed.dynamicRange,
            videoCodec: sniffed.parsed.videoCodec,
            audioCodec: sniffed.parsed.audioCodec,
            hasZhSub: sniffed.parsed.hasZhSub,
            peersCount: 0
        )
        let item = MediaItem(
            id: id,
            frameCode: String(format: "%02dA", mediaItems.count + 1),
            mediaType: (sniffed.parsed.season != nil || sniffed.parsed.episode != nil) ? .tv : .movie,
            title: sniffed.parsed.cleanTitle,
            originalTitle: sniffed.rawLabel,
            releaseYear: sniffed.parsed.releaseYear ?? 2024,
            overview: "",
            matchConfidence: 70,
            sources: [src],
            activity: UserActivity(mediaId: id, isFavorite: false, watchStatus: .wanted)
        )
        do {
            try database?.upsertMediaItem(item)
            reloadLibrary()
            selectedMediaId = item.id
            Task { await enrichWithIMDb(for: item) }
        } catch {
            showToast("入库失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Phase 3: Torznab / RSS / JSON Aggregator Plugins

    func addFeedPlugin(name: String, kind: FeedPluginKind, endpointURL: String, apiKey: String) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanURL = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanURL.isEmpty else {
            showToast("请填写插件名称与有效地址")
            return
        }
        let plugin = FeedPluginConfig(name: cleanName, kind: kind, endpointURL: cleanURL, apiKey: apiKey.trimmingCharacters(in: .whitespaces))
        do {
            try database?.upsertFeedPlugin(plugin)
            reloadLibrary()
            showToast("已添加聚合源插件：\(cleanName)")
        } catch {
            showToast("保存插件失败：\(error.localizedDescription)")
        }
    }

    func toggleFeedPlugin(_ plugin: FeedPluginConfig) {
        var copy = plugin
        copy.isEnabled.toggle()
        do {
            try database?.upsertFeedPlugin(copy)
            reloadLibrary()
        } catch {
            ZReelLogger.database.error("toggleFeedPlugin failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func deleteFeedPlugin(_ plugin: FeedPluginConfig) {
        do {
            try database?.deleteFeedPlugin(id: plugin.id)
            reloadLibrary()
            showToast("已移除插件：\(plugin.name)")
        } catch {
            showToast("移除插件失败：\(error.localizedDescription)")
        }
    }

    func runAggregatorSearch() async {
        let enabled = feedPlugins.filter(\.isEnabled)
        guard !enabled.isEmpty else {
            showToast("请先添加并启用至少一个苹果CMS / Torznab / RSS / JSON 聚合源插件")
            return
        }
        aggregatorSearchTask?.cancel()
        isSearchingAggregator = true
        aggregatorResults = []
        aggregatorSearchStatus = "正在并发检索 \(enabled.count) 个源站..."

        var collected: [AggregatedSearchResult] = []
        var seenKeys = Set<String>()
        var completedCount = 0

        for await batch in FeedAggregatorService.streamSearch(query: aggregatorQuery, plugins: enabled) {
            completedCount += 1
            pluginLatencyMap[batch.pluginId] = batch.errorMessage == nil ? batch.latencyMs : -1
            for item in batch.results {
                let key = item.infoHash ?? item.uri
                if seenKeys.insert(key).inserted {
                    collected.append(item)
                }
            }
            self.aggregatorResults = FeedAggregatorService.sortResults(collected, by: aggregatorSort)
            self.aggregatorSearchStatus = "已完成 \(completedCount)/\(enabled.count) 源 · 命中 \(collected.count) 条（最新：\(batch.pluginName) \(batch.latencyMs)ms）"
        }

        isSearchingAggregator = false
        if collected.isEmpty {
            aggregatorSearchStatus = "检索完成（\(enabled.count) 源均无匹配结果）"
            showToast("聚合源未返回匹配结果")
        } else {
            aggregatorSearchStatus = "跨 \(enabled.count) 源共命中 \(collected.count) 条资源"
            showToast("跨源聚合命中 \(collected.count) 条资源")
        }
    }

    func importFeedSubscription(from input: String) async {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showToast("请输入订阅 JSON 链接或粘贴 LibreTV / TVBox JSON 配置")
            return
        }
        do {
            let parsed: [FeedPluginConfig]
            if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
                parsed = FeedAggregatorService.parseSubscriptionJSON(Data(trimmed.utf8))
                guard !parsed.isEmpty else {
                    showToast("JSON 文本中未解析到有效点播源（支持 LibreTV api_site / TVBox sites 格式）")
                    return
                }
            } else {
                parsed = try await FeedAggregatorService.fetchSubscriptionPlugins(from: trimmed)
            }
            let existingURLs = Set(feedPlugins.map { $0.endpointURL.lowercased() })
            var added = 0
            for plugin in parsed {
                if !existingURLs.contains(plugin.endpointURL.lowercased()) {
                    try database?.upsertFeedPlugin(plugin)
                    added += 1
                }
            }
            reloadLibrary()
            showToast(added > 0 ? "已导入 \(added) 个点播源（共解析 \(parsed.count) 个）" : "订阅源已全部存在，无需重复导入")
        } catch {
            showToast("导入订阅失败：\(error.localizedDescription)")
        }
    }

    func testAllFeedPluginsLatency() async {
        guard !feedPlugins.isEmpty else {
            showToast("暂无已配置的聚合源插件")
            return
        }
        isProbingPlugins = true
        defer { isProbingPlugins = false }
        let plugins = feedPlugins
        await withTaskGroup(of: (String, Int?).self) { group in
            for p in plugins {
                group.addTask {
                    let ms = await FeedAggregatorService.probeLatencyMs(urlString: p.endpointURL, timeoutSeconds: 4.5)
                    return (p.id, ms)
                }
            }
            for await (id, ms) in group {
                pluginLatencyMap[id] = ms ?? -1
            }
        }
        let alive = pluginLatencyMap.values.filter { $0 > 0 }.count
        showToast("测活完成：\(alive)/\(plugins.count) 个源站在线")
    }

    func playAggregatedResult(_ item: AggregatedSearchResult) {
        if item.sourceType == .hlsStream {
            let mediaId = "vod-\(abs(item.uri.hashValue))"
            let episodes: [Episode] = item.episodes.enumerated().map { idx, ep in
                Episode(
                    id: "\(mediaId)-ep-\(idx + 1)",
                    mediaId: mediaId,
                    seasonNumber: 1,
                    episodeNumber: idx + 1,
                    title: ep.title,
                    sourceType: .hlsStream,
                    uri: ep.url,
                    fileIndex: idx
                )
            }
            let src = MediaSource(
                id: "src-hls-\(abs(item.uri.hashValue))",
                mediaId: mediaId,
                sourceType: .hlsStream,
                displayName: "\(item.pluginName) · \(item.remarks.isEmpty ? "HLS 点播" : item.remarks)",
                uri: item.uri,
                resolution: item.parsed.resolution,
                dynamicRange: item.parsed.dynamicRange,
                videoCodec: "HLS",
                audioCodec: "AAC",
                hasZhSub: true,
                peersCount: episodes.count
            )
            let media = MediaItem(
                id: mediaId,
                frameCode: "VOD",
                mediaType: episodes.count > 1 ? .tv : .movie,
                title: item.parsed.cleanTitle,
                originalTitle: item.title,
                releaseYear: item.year ?? 2025,
                overview: item.remarks.isEmpty ? "来自聚合源：\(item.pluginName)" : "\(item.pluginName) · \(item.remarks)",
                posterURL: item.posterURL,
                sources: [src],
                episodes: episodes
            )
            play(media: media, source: src)
            return
        }

        if item.uri.lowercased().hasPrefix("magnet:?") {
            playMagnetURI(item.uri)
        } else if let url = URL(string: item.uri) {
            playRemoteTorrentURL(url)
        }
    }

    func collectAggregatedResult(_ item: AggregatedSearchResult) {
        if item.sourceType == .hlsStream {
            let mediaId = "vod-\(abs(item.uri.hashValue))"
            let episodes: [Episode] = item.episodes.enumerated().map { idx, ep in
                Episode(
                    id: "\(mediaId)-ep-\(idx + 1)",
                    mediaId: mediaId,
                    seasonNumber: 1,
                    episodeNumber: idx + 1,
                    title: ep.title,
                    sourceType: .hlsStream,
                    uri: ep.url,
                    fileIndex: idx
                )
            }
            let src = MediaSource(
                id: "src-hls-\(abs(item.uri.hashValue))",
                mediaId: mediaId,
                sourceType: .hlsStream,
                displayName: "\(item.pluginName) · \(item.remarks.isEmpty ? "HLS 点播" : item.remarks)",
                uri: item.uri,
                resolution: item.parsed.resolution,
                dynamicRange: item.parsed.dynamicRange,
                videoCodec: "HLS",
                audioCodec: "AAC",
                hasZhSub: true,
                peersCount: episodes.count
            )
            // If an existing media item has the same title, attach as an additional playable source for seamless switching!
            if var existing = mediaItems.first(where: {
                $0.title.caseInsensitiveCompare(item.parsed.cleanTitle) == .orderedSame
            }) {
                var attached = src
                attached.mediaId = existing.id
                existing.sources.removeAll { $0.uri == attached.uri }
                existing.sources.append(attached)
                if existing.episodes.isEmpty && !episodes.isEmpty {
                    existing.episodes = episodes.map { ep in
                        Episode(
                            id: "\(existing.id)-ep-\(ep.episodeNumber)",
                            mediaId: existing.id,
                            seasonNumber: ep.seasonNumber,
                            episodeNumber: ep.episodeNumber,
                            title: ep.title,
                            sourceType: .hlsStream,
                            uri: ep.uri,
                            fileIndex: ep.fileIndex
                        )
                    }
                }
                do {
                    try database?.upsertMediaItem(existing)
                    reloadLibrary()
                    selectedMediaId = existing.id
                    showToast("已将「\(item.pluginName)」HLS 源附加至片库影片《\(existing.title)》（支持剧场内秒切源）")
                } catch {
                    showToast("附加片源失败：\(error.localizedDescription)")
                }
                return
            }

            let media = MediaItem(
                id: mediaId,
                frameCode: String(format: "%02dA", mediaItems.count + 1),
                mediaType: episodes.count > 1 ? .tv : .movie,
                title: item.parsed.cleanTitle,
                originalTitle: item.title,
                releaseYear: item.year ?? 2025,
                overview: item.remarks.isEmpty ? "来自聚合源：\(item.pluginName)" : "\(item.pluginName) · \(item.remarks)",
                posterURL: item.posterURL,
                matchConfidence: 78,
                sources: [src],
                episodes: episodes,
                activity: UserActivity(mediaId: mediaId, isFavorite: false, watchStatus: .wanted)
            )
            do {
                try database?.upsertMediaItem(media)
                reloadLibrary()
                selectedMediaId = media.id
                showToast("已入库《\(media.title)》\(episodes.count > 1 ? "（共 \(episodes.count) 集 HLS）" : "")")
                Task { await enrichWithIMDb(for: media) }
            } catch {
                showToast("入库失败：\(error.localizedDescription)")
            }
            return
        }

        let sniffed = SniffedMagnet(
            uri: item.uri,
            rawLabel: item.title,
            infoHash: item.infoHash,
            parsed: item.parsed,
            sourcePageURL: item.pluginName
        )
        collectSniffedMagnet(sniffed)
    }

    // MARK: - P2: Zero-Key Trending Discover (Douban + Bangumi)

    func loadTrending(category: TrendingCategory? = nil, tag: String? = nil, forceRefresh: Bool = false) async {
        let target = category ?? trendingCategory
        if category != nil && category != trendingCategory && tag == nil {
            trendingDoubanTag = "热门"
        }
        let targetTag = tag ?? trendingDoubanTag
        trendingCategory = target
        trendingDoubanTag = targetTag
        isLoadingTrending = true
        trendingErrorMessage = nil
        defer { isLoadingTrending = false }
        do {
            let cards = try await TrendingDiscoverService.shared.fetchTrending(
                category: target,
                tag: targetTag,
                forceRefresh: forceRefresh
            )
            self.trendingCards = cards
        } catch {
            self.trendingErrorMessage = error.localizedDescription
            showToast("加载热播榜单失败：\(error.localizedDescription)")
        }
    }

    func addTrendingCardToWanted(_ card: TrendingMediaCard) async {
        guard let database else { return }
        if let existing = mediaItems.first(where: { $0.title.caseInsensitiveCompare(card.title) == .orderedSame }) {
            selectedMediaId = existing.id
            setWatchStatus(.wanted, for: existing)
            showToast("《\(existing.title)》已在片库中，已标记为「想看」")
            return
        }
        let doubanId = card.id.hasPrefix("douban-") ? String(card.id.dropFirst("douban-".count)) : nil
        let mediaId = card.id
        var ratings: [ExternalRating] = []
        if let score = card.score, score > 0, card.id.hasPrefix("douban-") {
            ratings.append(ExternalRating(mediaId: mediaId, source: .douban, score: score, voteCount: 0))
        }
        let item = MediaItem(
            id: mediaId,
            frameCode: String(format: "%02dW", mediaItems.count + 1),
            mediaType: card.mediaType,
            title: card.title,
            originalTitle: card.originalTitle,
            releaseYear: card.year ?? Calendar.current.component(.year, from: Date()),
            runtimeMinutes: card.mediaType == .tv ? 50 : 120,
            overview: card.summary,
            posterURL: card.posterURL,
            doubanId: doubanId,
            matchConfidence: 90,
            ratings: ratings,
            activity: UserActivity(mediaId: mediaId, isFavorite: false, watchStatus: .wanted)
        )
        do {
            try database.upsertMediaItem(item)
            reloadLibrary()
            selectedMediaId = item.id
            showToast("已加入放映室「想看」：《\(item.title)》")
            Task { _ = await enrichMetadataMultiEngine(for: item, silent: true) }
        } catch {
            showToast("加入想看失败：\(error.localizedDescription)")
        }
    }

    func searchTrendingInAggregator(_ card: TrendingMediaCard) {
        aggregatorQuery = card.title
        browserSubMode = .aggregator
        activeSpace = .browser
        Task { await runAggregatorSearch() }
    }

    // MARK: - P2: IPTV Live TV + XMLTV EPG

    func importIPTV(from input: String) async {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showToast("请输入 M3U 订阅链接或粘贴 #EXTM3U 文本")
            return
        }
        isLoadingIPTV = true
        defer { isLoadingIPTV = false }
        do {
            let channels: [IPTVChannel]
            if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
                channels = try await IPTVService.fetchM3UChannels(from: trimmed)
            } else {
                channels = IPTVService.parseM3U(trimmed)
                guard !channels.isEmpty else {
                    showToast("文本中未解析到有效直播频道（需包含 #EXTINF 与流地址）")
                    return
                }
            }
            try database?.upsertIPTVChannels(channels)
            self.iptvChannels = (try? database?.fetchIPTVChannels()) ?? channels
            showToast("已导入 \(channels.count) 个 IPTV 直播频道")
        } catch {
            showToast("导入 IPTV 失败：\(error.localizedDescription)")
        }
    }

    func loadIPTVEPG(from urlString: String? = nil) async {
        let target = (urlString ?? iptvEPGURL).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else {
            showToast("请先填写 XMLTV EPG 节目单链接")
            return
        }
        iptvEPGURL = target
        isLoadingEPG = true
        defer { isLoadingEPG = false }
        do {
            let map = try await IPTVService.fetchXMLTV(from: target)
            self.iptvEPGMap = map
            showToast("EPG 节目单已同步（覆盖 \(map.count) 个频道键）")
        } catch {
            showToast("加载 EPG 失败：\(error.localizedDescription)")
        }
    }

    func toggleIPTVFavorite(_ channel: IPTVChannel) {
        let next = !channel.isFavorite
        try? database?.setIPTVChannelFavorite(id: channel.id, isFavorite: next)
        self.iptvChannels = (try? database?.fetchIPTVChannels()) ?? iptvChannels
    }

    func clearAllIPTVChannels() {
        try? database?.clearIPTVChannels()
        self.iptvChannels = []
        showToast("已清空全部 IPTV 频道")
    }

    func playIPTVChannel(_ channel: IPTVChannel) {
        let mediaId = "iptv-\(abs(channel.streamURL.hashValue))"
        let src = MediaSource(
            id: "src-iptv-\(abs(channel.streamURL.hashValue))",
            mediaId: mediaId,
            sourceType: .hlsStream,
            displayName: "IPTV 直播 · \(channel.groupTitle)",
            uri: channel.streamURL,
            resolution: "LIVE",
            dynamicRange: "SDR",
            videoCodec: "HLS",
            audioCodec: "AAC",
            hasZhSub: false
        )
        let epg = IPTVService.currentAndNextProgram(for: channel, in: iptvEPGMap)
        let overview = epg.current.map { "正在播出：\($0.title)" } ?? "IPTV 实时直播频道 · \(channel.groupTitle)"
        let media = MediaItem(
            id: mediaId,
            frameCode: "TV",
            mediaType: .tv,
            title: channel.name,
            originalTitle: channel.groupTitle,
            releaseYear: Calendar.current.component(.year, from: Date()),
            overview: overview,
            posterURL: channel.logoURL,
            sources: [src]
        )
        play(media: media, source: src)
    }
}
