import AppKit
import AVFoundation
import Foundation
import Observation
import SwiftUI
import ZReelCore

enum SpatialMode: String, CaseIterable, Identifiable {
    case library = "放映室"
    case discover = "热播发现"
    case browser = "磁力聚合"
    case iptv = "IPTV 直播"
    case theater = "影院剧场"

    var id: String { rawValue }
    var systemImage: String {
        switch self {
        case .library: return "film.stack"
        case .discover: return "flame.fill"
        case .browser: return "safari"
        case .iptv: return "tv"
        case .theater: return "play.rectangle.fill"
        }
    }
}

enum LibraryViewStyle: String, CaseIterable {
    case lightTable = "灯箱胶片"
    case grid = "藏书网格"
    case timeline = "影史时间轴"
}

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case movies = "电影"
    case tv = "剧集"
    case comics = "漫画"
    case favorites = "收藏"
    case wanted = "想看"
    case watching = "在看"
    case watched = "已看"
    case uhd4k = "4K"
    case needsReview = "待确认"

    var id: String { rawValue }
}

enum BrowserSubMode: String, CaseIterable, Identifiable {
    case webBrowser = "轻浏览器嗅探"
    case aggregator = "聚合源搜索"
    case discover = "热播发现"
    case iptv = "IPTV 直播"

    var id: String { rawValue }
}

enum LibrarySortOrder: String, CaseIterable, Identifiable {
    case recent = "最近入库"
    case imdbScore = "IMDb 评分"
    case doubanScore = "豆瓣评分"
    case releaseYear = "上映年份"
    case title = "片名 A-Z"

    var id: String { rawValue }
}

struct WatchedCloud115Folder: Identifiable, Codable, Hashable, Sendable {
    var id: String { cid }
    let cid: String
    let name: String
    var lastScannedAt: String

    init(cid: String, name: String, lastScannedAt: String = ISO8601DateFormatter().string(from: Date())) {
        self.cid = cid
        self.name = name
        self.lastScannedAt = lastScannedAt
    }
}

struct PendingMagnetIMDbConfirmation: Identifiable {
    let id = UUID()
    let magnetURI: String
    let infoHash: String?
    let rawLabel: String
    let parsed: ParsedMediaFilename
    let candidates: [IMDbSearchCandidate]
    let autoPlay: Bool
    let fileSize: Int64
    let fileIndex: Int
}

/// Core observable application state. Domain operations are cleanly split across:
/// - `AppState+Playback.swift` (Playback, Episodes, VLC controls, Subtitles, DLNA Cast, Cache)
/// - `AppState+Library.swift` (TMDB/IMDb/Douban/OMDb, Scanner, Rematch, Cloud Sync, NFO)
/// - `AppState+Browser.swift` (Multi-Tab Browser, X-Ray Sniffer, Torznab/RSS Aggregator)
@MainActor
@Observable
final class AppState {
    // Navigation & Modals
    var activeSpace: SpatialMode = .library
    var libraryViewStyle: LibraryViewStyle = .lightTable
    var libraryFilter: LibraryFilter = .all
    var librarySortOrder: LibrarySortOrder = .recent
    var browserSubMode: BrowserSubMode = .webBrowser
    var showingOmniCommand: Bool = false
    var omniQuery: String = ""
    var showingSettings: Bool = false
    var showingAddMagnetSheet: Bool = false
    var showingCloud115Sheet: Bool = false
    var showingTransfersSheet: Bool = false
    var showingWatchHistorySheet: Bool = false
    var rematchTargetMedia: MediaItem?
    var pendingIMDbConfirmation: PendingMagnetIMDbConfirmation?
    var isIngestingMagnet: Bool = false
    var ingestStatusMessage: String = ""

    // Touch ID / System Password Privacy Lock & Legal Compliance
    var appLockEnabled: Bool = UserDefaults.standard.bool(forKey: "zreel.appLockEnabled") {
        didSet { UserDefaults.standard.set(appLockEnabled, forKey: "zreel.appLockEnabled") }
    }
    var isAppLocked: Bool = false
    var hasAcceptedCompliance: Bool = UserDefaults.standard.bool(forKey: "zreel.hasAcceptedCompliance") {
        didSet { UserDefaults.standard.set(hasAcceptedCompliance, forKey: "zreel.hasAcceptedCompliance") }
    }

    // Library Data, Collections & Async Disk Availability
    var mediaItems: [MediaItem] = []
    var selectedMediaId: String?
    var librarySearchQuery: String = ""
    var watchedDirectories: [WatchedDirectory] = []
    var collections: [MediaCollection] = []
    var selectedCollectionId: String?
    var activeDirectorFilter: String?
    var sourceAvailabilityMap: [String: Bool] = [:]
    var editingNotesMedia: MediaItem?
    var omniTMDBResults: [TMDBSearchCandidate] = []

    // Multi-Tab Browser, Bookmarks/History, Adblock, X-Ray Sniffer & Torznab/RSS Aggregator
    var browserTabs: [BrowserTab] = []
    var activeBrowserTabId: UUID
    var browserBookmarks: [BrowserBookmark] = []
    var browserHistory: [BrowserHistoryEntry] = []
    var customAdblockDomains: [String] = []
    var adblockRulesVersion: UUID = UUID()
    var sniffedMagnets: [SniffedMagnet] = []
    var blockedAdsCount: Int = 0
    var doubanSyncTriggerToken: UUID?
    var feedPlugins: [FeedPluginConfig] = []
    var aggregatorQuery: String = ""
    var aggregatorSort: AggregatorSortOrder = .seeders
    var aggregatorResults: [AggregatedSearchResult] = []
    var isSearchingAggregator: Bool = false
    var aggregatorSearchStatus: String = ""
    var pluginLatencyMap: [String: Int] = [:]
    var isProbingPlugins: Bool = false
    var aggregatorSearchTask: Task<Void, Never>?

    // P2: Zero-Key Trending Discover & IPTV Live + XMLTV EPG
    var trendingCategory: TrendingCategory = .doubanMovies
    var trendingDoubanTag: String = "热门"
    var trendingCards: [TrendingMediaCard] = []
    var isLoadingTrending: Bool = false
    var trendingErrorMessage: String?
    var iptvChannels: [IPTVChannel] = []
    var iptvEPGMap: [String: [EPGProgram]] = [:]
    var iptvEPGURL: String = UserDefaults.standard.string(forKey: "zreel.iptvEPGURL") ?? "" {
        didSet { UserDefaults.standard.set(iptvEPGURL, forKey: "zreel.iptvEPGURL") }
    }
    var isLoadingIPTV: Bool = false
    var isLoadingEPG: Bool = false

    // Theater & VLC-Level Player State
    var activePlayingMedia: MediaItem?
    var activePlayingSource: MediaSource?
    var activeEpisode: Episode?
    var activeEpisodeList: [Episode] = []
    var autoPlayNextEpisode: Bool = true
    var playerSnapshot: PlayerStatusSnapshot = PlayerStatusSnapshot()
    var videoTransform = VideoTransformState()
    var audioEQ = AudioEqualizerState()
    var isPlaying: Bool = false
    var playbackProgressRatio: Double = 0.0
    var volumePercent: Double = 100
    var lastNonZeroVolumePercent: Double = 100
    var playbackRate: Double = 1.0
    var dualSubtitlesEnabled: Bool = true
    var subtitleFontSize: Double = 18
    var subtitleOffsetSeconds: Double = 0
    var showingInspector: Bool = false
    var isAlwaysOnTop: Bool = false

    // ZIP/CBZ Comic Batch Import & Built-in Darkroom Reader
    var isImportingComics: Bool = false
    var lastComicImportReport: ComicImportReport?
    var activeReadingComic: MediaItem?
    var activeComicArchive: ZipComicArchive?
    var currentComicPageIndex: Int = 0

    // Online Subtitles & DLNA Casting
    var onlineSubtitles: [OnlineSubtitleResult] = []
    var isSearchingSubtitles: Bool = false
    var discoveredDLNADevices: [DLNADevice] = []
    var isDiscoveringDLNA: Bool = false
    var activeCastingDevice: DLNADevice?

    // Rust Sidecar (librqbit) & Cache Governance State
    var engineConnected: Bool = false
    var engineVersionText: String = "未启动"
    var enginePort: Int = 19527
    var engineSpeedText: String = "空闲"
    var activeTorrentInfoHash: String?
    var activeTorrentStats: EngineTorrentResponse?
    var activeTorrents: [EngineTorrentResponse] = []
    var cacheStats: CacheStatsResponse?
    var isSavingStreamToDisk: Bool = false
    var isDownloadingEpisode: Bool = false
    var episodeDownloadStatusText: String = ""
    var deadTorrentStallSeconds: Int = 0
    var deadTorrentWarningMessage: String?
    var isPreparingStream: Bool = false
    var streamLoadingStageText: String = ""
    var streamLoadErrorMessage: String?

    // P0/P1: HLS Ad-Filter Proxy, Seamless Source Switch, Skip Intro/Outro & Watch History
    var hlsAdFilterEnabled: Bool = (UserDefaults.standard.object(forKey: "zreel.hlsAdFilterEnabled") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(hlsAdFilterEnabled, forKey: "zreel.hlsAdFilterEnabled") }
    }
    var pendingSeekAfterLoadSeconds: Double?
    var activeSourceLatencies: [String: Int] = [:]
    var isProbingSourceLatencies: Bool = false
    var activeSkipPolicy: MediaSkipPolicy?
    var hasAppliedIntroSkipForCurrentItem: Bool = false
    var hasTriggeredOutroSkipForCurrentItem: Bool = false
    var watchHistory: [WatchHistoryEntry] = []

    // 115 Cloud Drive State (Keychain Cookie + Offline Sync + Direct Stream)
    var cloud115Cookie: String = KeychainStore.get("cloud115Cookie") {
        didSet { KeychainStore.set(cloud115Cookie, for: "cloud115Cookie") }
    }
    var cloud115TargetCID: String = UserDefaults.standard.string(forKey: "zreel.cloud115TargetCID") ?? "" {
        didSet { UserDefaults.standard.set(cloud115TargetCID, forKey: "zreel.cloud115TargetCID") }
    }
    var cloud115UserAgent: String = UserDefaults.standard.string(forKey: "zreel.cloud115UserAgent") ?? Cloud115Service.defaultUserAgent {
        didSet { UserDefaults.standard.set(cloud115UserAgent, forKey: "zreel.cloud115UserAgent") }
    }
    var cloud115Account: Cloud115AccountInfo?
    var isSyncingTo115: Bool = false
    var cloud115OfflineTasks: [Cloud115OfflineTask] = []
    var isLoading115Tasks: Bool = false
    var cloud115BrowserFiles: [Cloud115FileItem] = []
    var cloud115FolderStack: [(cid: String, name: String)] = [("0", "根目录")]
    var isLoading115Files: Bool = false
    var isScanning115Folder: Bool = false
    var cloud115ScanStatusText: String = ""
    var cloud115ScanTask: Task<Void, Never>?
    var watchedCloud115Folders: [WatchedCloud115Folder] = {
        guard let data = UserDefaults.standard.data(forKey: "zreel.watchedCloud115Folders"),
              let list = try? JSONDecoder().decode([WatchedCloud115Folder].self, from: data) else {
            return []
        }
        return list
    }() {
        didSet {
            if let data = try? JSONEncoder().encode(watchedCloud115Folders) {
                UserDefaults.standard.set(data, forKey: "zreel.watchedCloud115Folders")
            }
        }
    }
    var activeCloud115StreamURL: URL?

    // Secure Keychain-Backed Secrets & Preferences
    var tmdbAPIKey: String = KeychainStore.get("tmdbApiKey", legacyUserDefaultsKey: "zreel.tmdbApiKey") {
        didSet { KeychainStore.set(tmdbAPIKey, for: "tmdbApiKey") }
    }
    var omdbAPIKey: String = KeychainStore.get("omdbApiKey", legacyUserDefaultsKey: "zreel.omdbApiKey") {
        didSet { KeychainStore.set(omdbAPIKey, for: "omdbApiKey") }
    }
    var openSubtitlesAPIKey: String = KeychainStore.get("openSubtitlesApiKey", legacyUserDefaultsKey: "zreel.openSubtitlesApiKey") {
        didSet { KeychainStore.set(openSubtitlesAPIKey, for: "openSubtitlesApiKey") }
    }
    var webdavURL: String = UserDefaults.standard.string(forKey: "zreel.webdavURL") ?? "" {
        didSet { UserDefaults.standard.set(webdavURL, forKey: "zreel.webdavURL") }
    }
    var webdavUsername: String = UserDefaults.standard.string(forKey: "zreel.webdavUsername") ?? "" {
        didSet { UserDefaults.standard.set(webdavUsername, forKey: "zreel.webdavUsername") }
    }
    var webdavPassword: String = KeychainStore.get("webdavPassword") {
        didSet { KeychainStore.set(webdavPassword, for: "webdavPassword") }
    }
    var keybindingPreset: KeybindingPreset = KeybindingPreset(rawValue: UserDefaults.standard.string(forKey: "zreel.keybindingPreset") ?? "IINA") ?? .iina {
        didSet { UserDefaults.standard.set(keybindingPreset.rawValue, forKey: "zreel.keybindingPreset") }
    }
    var cacheLimitGB: Double = {
        let saved = UserDefaults.standard.double(forKey: "zreel.cacheLimitGB")
        return saved > 0 ? saved : 20.0
    }() {
        didSet { UserDefaults.standard.set(cacheLimitGB, forKey: "zreel.cacheLimitGB") }
    }
    var permanentSaveDir: String = UserDefaults.standard.string(forKey: "zreel.permanentSaveDir")
        ?? (FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first?.appendingPathComponent("ZReel").path ?? NSTemporaryDirectory()) {
        didSet { UserDefaults.standard.set(permanentSaveDir, forKey: "zreel.permanentSaveDir") }
    }
    var p2pSocksProxy: String = UserDefaults.standard.string(forKey: "zreel.p2pSocksProxy") ?? "" {
        didSet { UserDefaults.standard.set(p2pSocksProxy, forKey: "zreel.p2pSocksProxy") }
    }
    var p2pBindDevice: String = UserDefaults.standard.string(forKey: "zreel.p2pBindDevice") ?? "" {
        didSet { UserDefaults.standard.set(p2pBindDevice, forKey: "zreel.p2pBindDevice") }
    }
    var p2pAnonymousMode: Bool = UserDefaults.standard.bool(forKey: "zreel.p2pAnonymousMode") {
        didSet { UserDefaults.standard.set(p2pAnonymousMode, forKey: "zreel.p2pAnonymousMode") }
    }
    var p2pDownloadLimitMBps: Double = UserDefaults.standard.double(forKey: "zreel.p2pDownloadLimitMBps") {
        didSet { UserDefaults.standard.set(p2pDownloadLimitMBps, forKey: "zreel.p2pDownloadLimitMBps") }
    }
    var p2pUploadLimitMBps: Double = UserDefaults.standard.double(forKey: "zreel.p2pUploadLimitMBps") {
        didSet { UserDefaults.standard.set(p2pUploadLimitMBps, forKey: "zreel.p2pUploadLimitMBps") }
    }

    // Sync & Scrape Status
    var imdbOfflineCount: Int = 0
    var isSyncingIMDb: Bool = false
    var imdbSyncProgressRows: Int = 0
    var isScrapingTMDB: Bool = false
    var isCloudSyncing: Bool = false

    // Toast
    var toastMessage: String?

    // Internal Infrastructure (accessible to domain extensions)
    let playerEngine: PlayerEngine = KSPlayerEngineAdapter()
    var database: LibraryDatabase?
    let sidecarManager = SidecarProcessManager()
    var sidecarClient = SidecarClient()
    var fsWatcher: FSEventsDirectoryWatcher?
    var sseTask: Task<Void, Never>?
    var pollingTask: Task<Void, Never>?
    var toastTask: Task<Void, Never>?
    var playbackLaunchTask: Task<Void, Never>?
    var sidecarBootTask: Task<Void, Never>?
    var lastSavedProgressTime: Double = 0

    init() {
        let firstTab = BrowserTab(title: "豆瓣电影", urlString: "https://movie.douban.com/explore")
        self.browserTabs = [firstTab]
        self.activeBrowserTabId = firstTab.id
        self.isAppLocked = UserDefaults.standard.bool(forKey: "zreel.appLockEnabled")

        setupDatabase()
        setupFSEventsWatcher()
        bindPlayerCallbacks()
        Task { await bootSidecarAndStartPolling() }
    }

    // MARK: - Derived Projections

    var activeBrowserTab: BrowserTab? {
        browserTabs.first { $0.id == activeBrowserTabId } ?? browserTabs.first
    }

    var browserURLString: String {
        get { activeBrowserTab?.urlString ?? "https://movie.douban.com/explore" }
        set { navigateActiveTab(to: newValue) }
    }

    var lowConfidenceCount: Int {
        mediaItems.filter(\.needsManualReview).count
    }

    var filteredMediaItems: [MediaItem] {
        var base: [MediaItem]
        switch libraryFilter {
        case .all: base = mediaItems
        case .movies: base = mediaItems.filter { $0.mediaType == .movie }
        case .tv: base = mediaItems.filter { $0.mediaType == .tv }
        case .comics: base = mediaItems.filter { $0.mediaType == .comic }
        case .favorites: base = mediaItems.filter { $0.activity.isFavorite }
        case .wanted: base = mediaItems.filter { $0.activity.watchStatus == .wanted }
        case .watching: base = mediaItems.filter { $0.activity.watchStatus == .watching }
        case .watched: base = mediaItems.filter { $0.activity.watchStatus == .watched }
        case .uhd4k: base = mediaItems.filter { item in
            item.sources.contains { $0.resolution.contains("2160") || $0.resolution.uppercased().contains("4K") }
        }
        case .needsReview: base = mediaItems.filter(\.needsManualReview)
        }

        if let colId = selectedCollectionId,
           let col = collections.first(where: { $0.id == colId }) {
            base = base.filter { col.matches($0) }
        }
        if let person = activeDirectorFilter, !person.isEmpty {
            base = base.filter {
                $0.director.localizedCaseInsensitiveContains(person)
                    || $0.cast.contains(where: { $0.localizedCaseInsensitiveContains(person) })
            }
        }
        let searchNeedle = librarySearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !searchNeedle.isEmpty {
            base = base.filter {
                $0.title.localizedCaseInsensitiveContains(searchNeedle)
                    || $0.originalTitle.localizedCaseInsensitiveContains(searchNeedle)
                    || $0.director.localizedCaseInsensitiveContains(searchNeedle)
                    || $0.seriesName.localizedCaseInsensitiveContains(searchNeedle)
                    || $0.cast.contains(where: { $0.localizedCaseInsensitiveContains(searchNeedle) })
                    || String($0.releaseYear).contains(searchNeedle)
            }
        }
        switch librarySortOrder {
        case .recent:
            break
        case .imdbScore:
            base.sort { ($0.imdbRating?.score ?? 0) > ($1.imdbRating?.score ?? 0) }
        case .doubanScore:
            base.sort { ($0.doubanRating?.score ?? 0) > ($1.doubanRating?.score ?? 0) }
        case .releaseYear:
            base.sort { $0.releaseYear > $1.releaseYear }
        case .title:
            base.sort { $0.title.localizedCompare($1.title) == .orderedAscending }
        }
        return base
    }

    var selectedMedia: MediaItem? {
        let pool = filteredMediaItems.isEmpty ? mediaItems : filteredMediaItems
        return pool.first { $0.id == selectedMediaId } ?? pool.first
    }

    var showMiniStage: Bool {
        activePlayingMedia != nil && activeReadingComic == nil && activeSpace != .theater
    }

    var effectiveBufferedRanges: [[Double]] {
        if let torrent = activeTorrentStats, !torrent.bufferedRanges.isEmpty {
            return torrent.bufferedRanges
        }
        return playerSnapshot.bufferedRanges
    }

    var activePlaybackURL: URL? {
        if let cloudURL = activeCloud115StreamURL {
            return cloudURL
        }
        if let torrent = activeTorrentStats, let url = URL(string: torrent.streamURL) {
            return url
        }
        if let src = activePlayingSource, src.sourceType == .localFile {
            return URL(fileURLWithPath: src.uri)
        }
        if let src = activePlayingSource, src.sourceType == .cloud115,
           let direct = URL(string: src.uri),
           direct.scheme?.lowercased().hasPrefix("http") == true {
            return direct
        }
        if let src = activePlayingSource, src.sourceType == .hlsStream,
           let hlsURL = URL(string: src.uri) {
            if engineConnected && hlsAdFilterEnabled {
                return sidecarClient.hlsProxyURL(for: hlsURL, adFilter: true)
            }
            return hlsURL
        }
        return nil
    }

    // MARK: - Bootstrap, Lifecycle & Privacy Lock

    private func setupDatabase() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dbPath = appSupport.appendingPathComponent("ZReel/library.sqlite").path
        do {
            let db = try LibraryDatabase(path: dbPath)
            self.database = db
            reloadLibrary()
            self.imdbOfflineCount = (try? db.imdbOfflineRatingsCount()) ?? 0
        } catch {
            ZReelLogger.database.error("Database init failed: \(error.localizedDescription, privacy: .public)")
            showToast("初始化本地电影库失败：\(error.localizedDescription)")
        }
    }

    func reloadLibrary() {
        guard let database else { return }
        do {
            let items = try database.fetchAllMedia()
            self.mediaItems = items
            if selectedMediaId == nil || !items.contains(where: { $0.id == selectedMediaId }) {
                self.selectedMediaId = items.first?.id
            }
            self.watchedDirectories = try database.fetchWatchedDirectories()
            self.feedPlugins = try database.fetchFeedPlugins()
            try? database.seedDefaultSmartCollectionsIfNeeded()
            self.collections = try database.fetchCollections()
            self.browserBookmarks = (try? database.fetchBookmarks()) ?? []
            self.browserHistory = (try? database.fetchBrowserHistory(limit: 60)) ?? []
            self.customAdblockDomains = (try? database.fetchAdblockDomains()) ?? []
            self.watchHistory = (try? database.fetchWatchHistory(limit: 40)) ?? []
            self.iptvChannels = (try? database.fetchIPTVChannels()) ?? []
            fsWatcher?.watch(paths: watchedDirectories.map(\.path))
            Task { await refreshSourceAvailabilityAsync() }
        } catch {
            ZReelLogger.database.error("reloadLibrary failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func setupFSEventsWatcher() {
        let watcher = FSEventsDirectoryWatcher { [weak self] paths in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.refreshSourceAvailabilityAsync()
                for path in paths where FileManager.default.fileExists(atPath: path) {
                    if let db = self.database,
                       let report = try? LocalDirectoryScanner.scan(directory: URL(fileURLWithPath: path), into: db),
                       report.importedItems > 0 {
                        self.reloadLibrary()
                        self.showToast("FSEvents 自动感应新增 \(report.importedItems) 部本地影片")
                    }
                }
            }
        }
        watcher.watch(paths: watchedDirectories.map(\.path))
        self.fsWatcher = watcher
    }

    func refreshSourceAvailabilityAsync() async {
        let localPaths = mediaItems
            .flatMap(\.sources)
            .filter { $0.sourceType == .localFile }
            .map(\.uri)
        guard !localPaths.isEmpty else { return }
        let probed = await SourceAvailabilityService.shared.probe(paths: localPaths)
        self.sourceAvailabilityMap = probed
    }

    func unlockWithBiometrics() async {
        let ok = await AppLockService.authenticate()
        if ok {
            isAppLocked = false
            showToast("已通过 \(AppLockService.biometryLabel()) 解锁 ZReel")
        } else {
            showToast("身份验证未通过")
        }
    }

    func lockNow() {
        isAppLocked = true
        playerEngine.pause()
    }

    func bootSidecarAndStartPolling() async {
        if let existing = sidecarBootTask {
            await existing.value
            return
        }
        let task = Task { @MainActor in
            await self.performBootSidecarAndStartPolling()
        }
        sidecarBootTask = task
        await task.value
        sidecarBootTask = nil
    }

    private func performBootSidecarAndStartPolling() async {
        do {
            let dlLimit = p2pDownloadLimitMBps > 0 ? Int(p2pDownloadLimitMBps * 1_048_576) : 0
            let ulLimit = p2pUploadLimitMBps > 0 ? Int(p2pUploadLimitMBps * 1_048_576) : 0
            let client = try await sidecarManager.start(
                socksProxyURL: p2pSocksProxy,
                bindDeviceName: p2pBindDevice,
                anonymousMode: p2pAnonymousMode,
                downloadLimitBps: dlLimit,
                uploadLimitBps: ulLimit
            )
            self.sidecarClient = client
            self.enginePort = client.port
            if let health = try? await client.checkHealth() {
                self.engineConnected = health.status == "ok"
                let rqbitVer = health.librqbitVersion.map { "librqbit \($0)" } ?? health.version
                self.engineVersionText = "Rust \(rqbitVer) · :\(client.port)"
                self.engineSpeedText = "librqbit 就绪"
            }
            await refreshCacheStats()
            startSidecarSSEStream()
        } catch {
            ZReelLogger.sidecar.warning("Sidecar start failed: \(error.localizedDescription, privacy: .public)")
            self.engineConnected = false
            self.engineVersionText = "离线（点击重试）"
            self.engineSpeedText = "Engine 离线"
        }

        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                let interval: Duration = (self?.activeTorrentInfoHash != nil) ? .seconds(5.0) : .seconds(15.0)
                try? await Task.sleep(for: interval)
                guard let self else { return }
                await self.pollSidecarStats()
            }
        }
    }

    func restartSidecar() async {
        sidecarManager.stop()
        engineConnected = false
        showToast("正在重启 Rust librqbit 流媒体引擎...")
        await bootSidecarAndStartPolling()
        if engineConnected {
            showToast("Rust librqbit 引擎已就绪（127.0.0.1:\(enginePort)）")
        } else {
            showToast("未能启动 zreel-engine，请确认已编译 engine/")
        }
    }

    func shutdown() {
        persistPlaybackProgress(currentTime: playerSnapshot.currentTime, duration: playerSnapshot.duration)
        sseTask?.cancel()
        pollingTask?.cancel()
        playerEngine.pause()
        sidecarManager.stop()
    }

    func showToast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.8))
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }
}
