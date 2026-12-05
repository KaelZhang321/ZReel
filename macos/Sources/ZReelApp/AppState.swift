import Foundation
import Observation
import SwiftUI
import ZReelCore

enum SpatialMode: String, CaseIterable, Identifiable {
    case library = "放映室"
    case browser = "磁力猎手"
    case theater = "影院剧场"

    var id: String { rawValue }
    var systemImage: String {
        switch self {
        case .library: return "film.stack"
        case .browser: return "safari"
        case .theater: return "play.rectangle.fill"
        }
    }
}

enum LibraryViewStyle: String, CaseIterable {
    case lightTable = "灯箱胶片"
    case timeline = "影史时间轴"
}

@MainActor
@Observable
final class AppState {
    var activeSpace: SpatialMode = .library
    var libraryViewStyle: LibraryViewStyle = .lightTable

    var mediaItems: [MediaItem] = []
    var selectedMediaId: String?

    // Omni-Magnet Command Pill (Cmd+K)
    var showingOmniCommand: Bool = false
    var omniQuery: String = ""

    // Browser & X-Ray Sniffer
    var browserURLString: String = "https://movie.douban.com/explore"
    var sniffedMagnets: [SniffedMagnet] = []
    var blockedAdsCount: Int = 14

    // Theater & Persistent Mini-Stage
    var activePlayingMedia: MediaItem?
    var activePlayingSource: MediaSource?
    var isPlaying: Bool = false
    var playbackProgressRatio: Double = 0.44
    var volumePercent: Double = 100
    var playbackRate: Double = 1.0
    var dualSubtitlesEnabled: Bool = true
    var subtitleFontSize: Double = 17
    var showingInspector: Bool = true

    // Sidecar status
    var engineSpeedText: String = "18.6 MB/s"
    var engineConnected: Bool = false

    // Toast
    var toastMessage: String?

    private var database: LibraryDatabase?
    private let playerEngine: PlayerEngine = KSPlayerEngineAdapter()
    private let sidecarClient = SidecarClient()
    private var toastTask: Task<Void, Never>?

    init() {
        setupDatabase()
        loadInitialSniffedSamples()
        Task { await probeSidecarHealth() }
    }

    var selectedMedia: MediaItem? {
        mediaItems.first { $0.id == selectedMediaId } ?? mediaItems.first
    }

    var showMiniStage: Bool {
        activePlayingMedia != nil && activeSpace != .theater
    }

    private func setupDatabase() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dbPath = appSupport.appendingPathComponent("ZReel/library.sqlite").path
        do {
            let db = try LibraryDatabase(path: dbPath)
            try db.seedDemoLibraryIfEmpty()
            self.database = db
            self.mediaItems = try db.fetchAllMedia()
            self.selectedMediaId = mediaItems.first?.id
        } catch {
            showToast("初始化本地电影库失败：\(error.localizedDescription)")
        }
    }

    private func loadInitialSniffedSamples() {
        let samples = [
            "magnet:?xt=urn:btih:8a7f2c91e34a8a7f2c91e34a8a7f2c91e34a0001&dn=Dune.Part.Two.2024.2160p.UHD.BluRay.REMUX.DV.Atmos.CHS.mkv",
            "magnet:?xt=urn:btih:3e91b4423e91b4423e91b4423e91b4423e910002&dn=Blade.Runner.2049.2017.2160p.HDR10.HEVC.CHS.mkv"
        ]
        sniffedMagnets = samples.map { uri in
            let label = URLComponents(string: uri)?.queryItems?.first(where: { $0.name == "dn" })?.value ?? uri
            return SniffedMagnet(
                uri: uri,
                rawLabel: label,
                infoHash: MediaFilenameParser.extractInfoHash(from: uri),
                parsed: MediaFilenameParser.parse(label),
                sourcePageURL: browserURLString
            )
        }
    }

    func probeSidecarHealth() async {
        if let health = try? await sidecarClient.checkHealth(), health.status == "ok" {
            engineConnected = true
        } else {
            engineConnected = false
        }
    }

    func toggleFavorite(for item: MediaItem) {
        guard let idx = mediaItems.firstIndex(where: { $0.id == item.id }) else { return }
        mediaItems[idx].activity.isFavorite.toggle()
        try? database?.updateActivity(mediaItems[idx].activity)
        showToast(mediaItems[idx].activity.isFavorite ? "已收藏《\(item.title)》" : "已取消收藏")
    }

    func setRating(_ rating: Int, for item: MediaItem) {
        guard let idx = mediaItems.firstIndex(where: { $0.id == item.id }) else { return }
        mediaItems[idx].activity.userRating = rating
        try? database?.updateActivity(mediaItems[idx].activity)
        showToast("已为《\(item.title)》评为 \(rating) 星")
    }

    func play(media: MediaItem, source: MediaSource? = nil) {
        let targetSource = source ?? media.sources.first
        activePlayingMedia = media
        activePlayingSource = targetSource
        isPlaying = true
        activeSpace = .theater

        if let targetSource {
            if targetSource.sourceType == .localFile {
                playerEngine.load(url: URL(fileURLWithPath: targetSource.uri))
            } else if let hash = targetSource.infoHash {
                playerEngine.load(url: sidecarClient.streamURL(infoHash: hash, fileIndex: targetSource.fileIndex))
            }
            showToast("KSPlayer 已起播：\(media.title)（\(targetSource.displayName)）")
        }
    }

    func playMagnetURI(_ uri: String) {
        let label = URLComponents(string: uri)?.queryItems?.first(where: { $0.name == "dn" })?.value ?? uri
        let parsed = MediaFilenameParser.parse(label)
        let hash = MediaFilenameParser.extractInfoHash(from: uri)
        let mediaId = "magnet-\(hash ?? UUID().uuidString)"
        let source = MediaSource(
            mediaId: mediaId,
            sourceType: .magnet,
            displayName: "磁力边下边播 · \(parsed.resolution)",
            uri: uri,
            infoHash: hash,
            resolution: parsed.resolution,
            dynamicRange: parsed.dynamicRange,
            videoCodec: parsed.videoCodec,
            audioCodec: parsed.audioCodec,
            hasZhSub: parsed.hasZhSub,
            peersCount: 48
        )
        let tempMedia = MediaItem(
            id: mediaId,
            frameCode: "NEW",
            title: parsed.cleanTitle,
            originalTitle: label,
            releaseYear: parsed.releaseYear ?? 2024,
            sources: [source]
        )
        play(media: tempMedia, source: source)
    }

    func recordSniffedLinks(_ links: [String], from pageURL: String) {
        var existing = Set(sniffedMagnets.map(\.id))
        var added = 0
        for raw in links {
            let hash = MediaFilenameParser.extractInfoHash(from: raw)
            let key = hash ?? raw
            guard existing.insert(key).inserted else { continue }
            let label = URLComponents(string: raw)?.queryItems?.first(where: { $0.name == "dn" })?.value ?? raw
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
            showToast("X 光雷达嗅探到 \(added) 条新磁力链接")
        }
    }

    func collectSniffedMagnet(_ sniffed: SniffedMagnet) {
        let id = "collected-\(sniffed.infoHash ?? UUID().uuidString)"
        let src = MediaSource(
            mediaId: id,
            sourceType: .magnet,
            displayName: "嗅探磁力 · \(sniffed.parsed.resolution)",
            uri: sniffed.uri,
            infoHash: sniffed.infoHash,
            resolution: sniffed.parsed.resolution,
            dynamicRange: sniffed.parsed.dynamicRange,
            videoCodec: sniffed.parsed.videoCodec,
            audioCodec: sniffed.parsed.audioCodec,
            hasZhSub: sniffed.parsed.hasZhSub,
            peersCount: 62
        )
        let item = MediaItem(
            id: id,
            frameCode: String(format: "%02dA", mediaItems.count + 1),
            title: sniffed.parsed.cleanTitle,
            originalTitle: sniffed.rawLabel,
            releaseYear: sniffed.parsed.releaseYear ?? 2024,
            overview: "通过 ZReel X 光磁力雷达嗅探入库，待同步 TMDB / IMDb / 豆瓣完整元数据。",
            sources: [src],
            activity: UserActivity(mediaId: id, isFavorite: true, watchStatus: .wanted)
        )
        do {
            try database?.upsertMediaItem(item)
            mediaItems = try database?.fetchAllMedia() ?? mediaItems
            selectedMediaId = item.id
            showToast("已收藏入放映室：\(item.title)")
        } catch {
            showToast("入库失败：\(error.localizedDescription)")
        }
    }

    func closeMiniStage() {
        isPlaying = false
        activePlayingMedia = nil
        activePlayingSource = nil
        showToast("已关闭悬浮影院微窗")
    }

    func showToast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.6))
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }
}
