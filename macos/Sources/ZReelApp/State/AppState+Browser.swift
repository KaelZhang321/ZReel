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
        guard !feedPlugins.filter(\.isEnabled).isEmpty else {
            showToast("请先添加并启用至少一个 Torznab / RSS / JSON 聚合源插件")
            return
        }
        isSearchingAggregator = true
        defer { isSearchingAggregator = false }
        let results = await FeedAggregatorService.search(
            query: aggregatorQuery,
            plugins: feedPlugins,
            sortBy: aggregatorSort
        )
        self.aggregatorResults = results
        showToast(results.isEmpty ? "聚合源未返回匹配结果" : "跨源聚合命中 \(results.count) 条资源")
    }

    func collectAggregatedResult(_ item: AggregatedSearchResult) {
        let sniffed = SniffedMagnet(
            uri: item.uri,
            rawLabel: item.title,
            infoHash: item.infoHash,
            parsed: item.parsed,
            sourcePageURL: item.pluginName
        )
        collectSniffedMagnet(sniffed)
    }
}
