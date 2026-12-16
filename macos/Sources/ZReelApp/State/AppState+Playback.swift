import AppKit
import Foundation
import ZReelCore

@MainActor
extension AppState {
    func bindPlayerCallbacks() {
        playerEngine.onSnapshotChange = { [weak self] snap in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.playerSnapshot = snap
                self.isPlaying = snap.isPlaying
                if snap.duration > 0 {
                    self.playbackProgressRatio = min(1.0, max(0.0, snap.currentTime / snap.duration))

                    // Seamless source-switch timestamp preservation
                    if let targetSeek = self.pendingSeekAfterLoadSeconds, !snap.isBuffering {
                        self.pendingSeekAfterLoadSeconds = nil
                        if targetSeek > 2 && targetSeek < snap.duration - 2 {
                            self.playerEngine.seek(to: targetSeek)
                            self.showToast("已无损切换片源并续播至 \(Self.formatClock(targetSeek))")
                        }
                    }

                    // Per-media Skip Intro / Skip Outro enforcement
                    if let policy = self.activeSkipPolicy {
                        if policy.skipIntroSeconds >= 3,
                           !self.hasAppliedIntroSkipForCurrentItem,
                           snap.duration > policy.skipIntroSeconds + 15,
                           snap.currentTime >= 0.3,
                           snap.currentTime < policy.skipIntroSeconds - 1.5 {
                            self.hasAppliedIntroSkipForCurrentItem = true
                            self.playerEngine.seek(to: policy.skipIntroSeconds)
                            self.showToast("已自动跳过片头（\(Int(policy.skipIntroSeconds)) 秒）")
                        }
                        if policy.skipOutroSeconds >= 5,
                           !self.hasTriggeredOutroSkipForCurrentItem,
                           snap.duration > 90,
                           snap.currentTime > 30,
                           (snap.duration - snap.currentTime) <= policy.skipOutroSeconds {
                            self.hasTriggeredOutroSkipForCurrentItem = true
                            if self.autoPlayNextEpisode,
                               let current = self.activeEpisode,
                               let next = EpisodeOrderingService.nextEpisode(after: current, in: self.activeEpisodeList) {
                                self.showToast("跳过片尾，自动连播：\(next.codeLabel)")
                                self.playEpisode(next)
                            }
                        }
                    }
                }
                if abs(snap.currentTime - self.lastSavedProgressTime) >= 5.0, snap.currentTime > 3 {
                    self.persistPlaybackProgress(currentTime: snap.currentTime, duration: snap.duration)
                }
            }
        }

        playerEngine.onPlaybackFinished = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.autoPlayNextEpisode,
                      let current = self.activeEpisode,
                      let next = EpisodeOrderingService.nextEpisode(after: current, in: self.activeEpisodeList) else {
                    return
                }
                self.showToast("自动连播下一集：\(next.codeLabel)")
                self.playEpisode(next)
            }
        }
    }

    func startSidecarSSEStream() {
        sseTask?.cancel()
        sseTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.engineConnected else {
                    try? await Task.sleep(for: .seconds(3))
                    continue
                }
                do {
                    for try await torrents in self.sidecarClient.streamEvents() {
                        if Task.isCancelled { break }
                        self.applyTorrentSnapshots(torrents)
                    }
                } catch {
                    ZReelLogger.sidecar.debug("SSE stream reconnecting: \(error.localizedDescription, privacy: .public)")
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    func applyTorrentSnapshots(_ list: [EngineTorrentResponse]) {
        self.activeTorrents = list
        if let hash = activeTorrentInfoHash,
           let detail = list.first(where: { $0.infoHash.caseInsensitiveCompare(hash) == .orderedSame }) {
            self.activeTorrentStats = detail
            if detail.state == "initializing" {
                self.engineSpeedText = "正在拉取元数据..."
                if let msg = detail.statusMessage, !msg.isEmpty {
                    self.streamLoadingStageText = msg
                }
                deadTorrentStallSeconds = 0
                deadTorrentWarningMessage = nil
                return
            }

            self.engineSpeedText = detail.downloadBytesPerSec > 0
                ? "↓ \(detail.formattedDownloadSpeed)"
                : (detail.finished ? "缓存完成" : "\(detail.peers) Peers")

            // 35-second dead-torrent circuit breaker guard (only after live; gives uTP NAT peers time to unchoke)
            if detail.state == "live" && !detail.finished && detail.downloadBytesPerSec == 0 {
                deadTorrentStallSeconds += 1
                if deadTorrentStallSeconds == 35 {
                    let msg = "当前磁力 35 秒无下载速度（Peers: \(detail.peers)，做种: \(detail.seeders)），可能处于排队等待做种或片源冷门，可继续等待或切换其他片源"
                    deadTorrentWarningMessage = msg
                    showToast(msg)
                }
            } else {
                deadTorrentStallSeconds = 0
                deadTorrentWarningMessage = nil
            }

            let videoFiles = detail.files.filter(\.isVideo)
            if videoFiles.count > 1 && self.activeEpisodeList.count != videoFiles.count,
               let media = self.activePlayingMedia {
                let eps = EpisodeOrderingService.buildEpisodes(
                    from: detail.files,
                    mediaId: media.id,
                    infoHash: detail.infoHash,
                    magnetURI: self.activePlayingSource?.uri ?? ""
                )
                self.activeEpisodeList = eps
                if self.activeEpisode == nil {
                    self.activeEpisode = eps.first { $0.fileIndex == detail.primaryFileIndex } ?? eps.first
                }
            }
        } else {
            let totalDl = list.reduce(Int64(0)) { $0 + $1.downloadBytesPerSec }
            self.engineSpeedText = totalDl > 0
                ? "↓ \(EngineTorrentResponse.formatSpeed(totalDl))"
                : "librqbit 就绪"
            deadTorrentStallSeconds = 0
            deadTorrentWarningMessage = nil
        }
    }

    func pollSidecarStats() async {
        guard engineConnected else { return }
        if let hash = activeTorrentInfoHash {
            if let detail = try? await sidecarClient.getTorrent(idOrHash: hash) {
                self.activeTorrentStats = detail
                self.engineSpeedText = detail.downloadBytesPerSec > 0
                    ? "↓ \(detail.formattedDownloadSpeed)"
                    : (detail.finished ? "缓存完成" : "\(detail.peers) Peers")

                let videoFiles = detail.files.filter(\.isVideo)
                if videoFiles.count > 1 && self.activeEpisodeList.count != videoFiles.count,
                   let media = self.activePlayingMedia {
                    let eps = EpisodeOrderingService.buildEpisodes(
                        from: detail.files,
                        mediaId: media.id,
                        infoHash: detail.infoHash,
                        magnetURI: self.activePlayingSource?.uri ?? ""
                    )
                    self.activeEpisodeList = eps
                    if self.activeEpisode == nil {
                        self.activeEpisode = eps.first { $0.fileIndex == detail.primaryFileIndex } ?? eps.first
                    }
                }
            }
            return
        }

        // Idle lightweight heartbeat (only polls /health every 10s instead of full torrent list)
        if let health = try? await sidecarClient.checkHealth() {
            let totalSpeed = health.totalDownloadBytesPerSec ?? 0
            self.engineSpeedText = totalSpeed > 0
                ? "↓ \(EngineTorrentResponse.formatSpeed(totalSpeed))"
                : "librqbit 就绪"
        }
    }

    // MARK: - Playback & Episodes

    /// Picks the fastest available source automatically:
    /// 1. Available local file -> 2. 115 Cloud Drive stream -> 3. HLS VOD stream -> 4. Torrent -> 5. Magnet P2P
    func preferredSource(for media: MediaItem) -> MediaSource? {
        if let local = media.sources.first(where: {
            $0.sourceType == .localFile && FileManager.default.fileExists(atPath: $0.uri)
        }) {
            return local
        }
        if let cloud115 = media.sources.first(where: { $0.sourceType == .cloud115 }) {
            return cloud115
        }
        if let hls = media.sources.first(where: { $0.sourceType == .hlsStream }) {
            return hls
        }
        if let torrent = media.sources.first(where: { $0.sourceType == .torrent }) {
            return torrent
        }
        return media.sources.first
    }

    func play(media: MediaItem, source: MediaSource? = nil) {
        if media.mediaType == .comic || source?.sourceType == .zipComic {
            openComic(media)
            return
        }
        activeReadingComic = nil
        activeComicArchive = nil
        playbackLaunchTask?.cancel()
        playbackLaunchTask = nil

        let explicitSourceSelection = (source != nil)
        let targetSource = source ?? preferredSource(for: media)
        activePlayingMedia = media
        activePlayingSource = targetSource
        activeTorrentInfoHash = nil
        activeTorrentStats = nil
        activeCloud115StreamURL = nil
        deadTorrentStallSeconds = 0
        deadTorrentWarningMessage = nil
        streamLoadErrorMessage = nil
        activeEpisodeList = media.episodes
        activeEpisode = media.episodes.first
        onlineSubtitles = []
        activeSkipPolicy = (try? database?.fetchSkipPolicy(mediaId: media.id)) ?? MediaSkipPolicy(mediaId: media.id)
        hasAppliedIntroSkipForCurrentItem = false
        hasTriggeredOutroSkipForCurrentItem = false
        activeSpace = .theater

        guard let targetSource else {
            isPreparingStream = false
            streamLoadingStageText = ""
            streamLoadErrorMessage = "该影片暂无可播放片源，请先添加本地文件、磁力链接、HLS 点播源或 115 链接。"
            showToast("该影片暂无可播放片源")
            return
        }

        if targetSource.sourceType == .localFile {
            isPreparingStream = false
            streamLoadingStageText = ""
            let fileURL = URL(fileURLWithPath: targetSource.uri)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                streamLoadErrorMessage = "本地文件不存在或外置磁盘未连接：\(fileURL.lastPathComponent)"
                showToast("本地文件不存在或外置磁盘未连接：\(fileURL.lastPathComponent)")
                return
            }
            playerEngine.load(url: fileURL)
            let savedPos = pendingSeekAfterLoadSeconds
                ?? (try? database?.fetchSourceProgress(sourceId: targetSource.id))?.positionSeconds
                ?? media.activity.progressSeconds
            if savedPos > 10 {
                pendingSeekAfterLoadSeconds = nil
                playerEngine.seek(to: savedPos)
            }
            markWatchingIfNeeded(media)
            showToast("正在硬解播放：\(media.title)")
        } else if targetSource.sourceType == .cloud115 {
            isPreparingStream = true
            streamLoadingStageText = "正在解析 115 云端高清播放流..."
            playbackLaunchTask = Task {
                await startCloud115Playback(media: media, source: targetSource)
            }
        } else if targetSource.sourceType == .hlsStream {
            isPreparingStream = true
            streamLoadingStageText = hlsAdFilterEnabled
                ? "正在通过 Rust HLS 代理净化 M3U8 切片广告..."
                : "正在加载 HLS 高清点播流..."
            playbackLaunchTask = Task {
                await startHLSStreamPlayback(media: media, source: targetSource, streamURI: targetSource.uri)
            }
        } else {
            isPreparingStream = true
            let shouldCheck115First = !explicitSourceSelection && targetSource.sourceType == .magnet && hasCloud115Configured
            streamLoadingStageText = shouldCheck115First
                ? "正在检查 115 网盘是否已离线秒传完成..."
                : "正在连接 Rust librqbit P2P 流媒体引擎..."
            playbackLaunchTask = Task {
                if shouldCheck115First,
                   let cloudSrc = await tryResolveCompleted115Source(for: media, magnetSource: targetSource) {
                    guard !Task.isCancelled else { return }
                    self.activePlayingSource = cloudSrc
                    await startCloud115Playback(media: media, source: cloudSrc)
                    return
                }
                guard !Task.isCancelled else { return }
                await startMagnetPlayback(media: media, source: targetSource, fileIndexOverride: nil)
            }
        }
    }

    func startHLSStreamPlayback(media: MediaItem, source: MediaSource, streamURI: String) async {
        guard let upstreamURL = URL(string: streamURI.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = upstreamURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            isPreparingStream = false
            streamLoadingStageText = ""
            streamLoadErrorMessage = "无效的 HLS / 直播流地址：\(streamURI)"
            showToast("无效的流媒体地址")
            return
        }

        let isPlaylist = streamURI.lowercased().contains(".m3u8")
        if isPlaylist && hlsAdFilterEnabled && !engineConnected {
            await bootSidecarAndStartPolling()
        }
        guard !Task.isCancelled else { return }

        let finalURL: URL
        if isPlaylist && hlsAdFilterEnabled && engineConnected {
            finalURL = sidecarClient.hlsProxyURL(for: upstreamURL, adFilter: true)
        } else {
            finalURL = upstreamURL
        }

        isPreparingStream = false
        streamLoadingStageText = ""
        streamLoadErrorMessage = nil

        if pendingSeekAfterLoadSeconds == nil,
           let saved = (try? database?.fetchSourceProgress(sourceId: source.id))?.positionSeconds,
           saved > 10 {
            pendingSeekAfterLoadSeconds = saved
        }

        playerEngine.load(url: finalURL)
        markWatchingIfNeeded(media)
        showToast(isPlaylist && hlsAdFilterEnabled && engineConnected
            ? "HLS 净化代理起播：\(media.title)"
            : "正在播放流媒体：\(media.title)")
    }

    func retryActivePlayback() {
        guard let media = activePlayingMedia else { return }
        play(media: media, source: activePlayingSource)
    }

    func playEpisode(_ episode: Episode) {
        activeEpisode = episode
        hasAppliedIntroSkipForCurrentItem = false
        hasTriggeredOutroSkipForCurrentItem = false
        streamLoadErrorMessage = nil
        activeSpace = .theater

        if episode.sourceType == .localFile {
            let url = URL(fileURLWithPath: episode.uri)
            guard FileManager.default.fileExists(atPath: url.path) else {
                showToast("剧集文件离线：\(url.lastPathComponent)")
                return
            }
            playerEngine.load(url: url)
            showToast("正在播放 \(episode.codeLabel)：\(episode.title)")
        } else if episode.sourceType == .cloud115 {
            let media = activePlayingMedia ?? mediaItems.first(where: { $0.id == episode.mediaId }) ?? MediaItem(
                id: episode.mediaId,
                mediaType: .tv,
                title: episode.title
            )
            activePlayingMedia = media
            if activeEpisodeList.isEmpty && !media.episodes.isEmpty {
                activeEpisodeList = media.episodes
            }
            let parsed = MediaFilenameParser.parse(episode.title)
            let epSource = MediaSource(
                id: "ep-\(episode.id)",
                mediaId: media.id,
                sourceType: .cloud115,
                displayName: "115 云端 · \(episode.codeLabel)",
                uri: episode.uri,
                fileSize: episode.fileSize,
                resolution: parsed.resolution,
                dynamicRange: parsed.dynamicRange,
                videoCodec: parsed.videoCodec,
                audioCodec: parsed.audioCodec,
                hasZhSub: parsed.hasZhSub,
                peersCount: 999,
                isAvailable: true
            )
            activePlayingSource = epSource
            activeSkipPolicy = (try? database?.fetchSkipPolicy(mediaId: media.id)) ?? MediaSkipPolicy(mediaId: media.id)
            playbackLaunchTask?.cancel()
            isPreparingStream = true
            streamLoadingStageText = "正在解析 115 云端剧集 \(episode.codeLabel)..."
            playbackLaunchTask = Task {
                await startCloud115Playback(media: media, source: epSource)
            }
        } else if episode.sourceType == .hlsStream {
            if let media = activePlayingMedia ?? mediaItems.first(where: { $0.id == episode.mediaId }) {
                activePlayingMedia = media
                let src = activePlayingSource ?? media.sources.first ?? MediaSource(
                    id: "ep-hls-\(episode.id)",
                    mediaId: media.id,
                    sourceType: .hlsStream,
                    displayName: "HLS · \(episode.codeLabel)",
                    uri: episode.uri
                )
                activePlayingSource = src
                playbackLaunchTask?.cancel()
                isPreparingStream = true
                streamLoadingStageText = "正在切换剧集 \(episode.codeLabel)（\(episode.title)）..."
                playbackLaunchTask = Task {
                    await startHLSStreamPlayback(media: media, source: src, streamURI: episode.uri)
                }
            }
        } else if let hash = episode.infoHash {
            let streamURL = sidecarClient.streamURL(infoHash: hash, fileIndex: episode.fileIndex)
            var headers: [String: String] = [:]
            if !sidecarClient.bearerToken.isEmpty {
                headers["Authorization"] = "Bearer \(sidecarClient.bearerToken)"
            }
            playerEngine.load(url: streamURL, headers: headers)
            showToast("librqbit 切换剧集：\(episode.codeLabel)")
        }
    }

    // MARK: - P1: Seamless Source Switch, Skip Policy, Offline MP4 Archive & Watch History

    var previousEpisodeInActiveList: Episode? {
        guard let current = activeEpisode, !activeEpisodeList.isEmpty else { return nil }
        let sorted = EpisodeOrderingService.sortEpisodes(activeEpisodeList)
        guard let idx = sorted.firstIndex(where: { $0.id == current.id }), idx > 0 else { return nil }
        return sorted[idx - 1]
    }

    var nextEpisodeInActiveList: Episode? {
        guard let current = activeEpisode, !activeEpisodeList.isEmpty else { return nil }
        return EpisodeOrderingService.nextEpisode(after: current, in: activeEpisodeList)
    }

    func playPreviousEpisode() {
        guard let prev = previousEpisodeInActiveList else { return }
        showToast("上一集：\(prev.codeLabel)")
        playEpisode(prev)
    }

    func playNextEpisode() {
        guard let next = nextEpisodeInActiveList else { return }
        showToast("下一集：\(next.codeLabel)")
        playEpisode(next)
    }

    func switchTheaterSource(to source: MediaSource) {
        guard let media = activePlayingMedia else { return }
        let preservedTime = playerSnapshot.currentTime
        if preservedTime > 3 {
            pendingSeekAfterLoadSeconds = preservedTime
        }
        play(media: media, source: source)
    }

    func probeActiveMediaSourcesLatency() async {
        guard let media = activePlayingMedia else { return }
        isProbingSourceLatencies = true
        defer { isProbingSourceLatencies = false }
        let sources = media.sources
        await withTaskGroup(of: (String, Int?).self) { group in
            for src in sources {
                group.addTask {
                    switch src.sourceType {
                    case .localFile, .zipComic:
                        let ok = FileManager.default.fileExists(atPath: src.uri)
                        return (src.id, ok ? 1 : -1)
                    case .hlsStream, .cloud115:
                        if src.uri.lowercased().hasPrefix("http") {
                            let ms = await FeedAggregatorService.probeLatencyMs(urlString: src.uri, timeoutSeconds: 4.0)
                            return (src.id, ms ?? -1)
                        }
                        return (src.id, 120)
                    case .torrent, .magnet:
                        return (src.id, nil)
                    }
                }
            }
            for await (id, ms) in group {
                if let ms {
                    activeSourceLatencies[id] = ms
                }
            }
        }
    }

    func saveSkipPolicy(introSeconds: Double, outroSeconds: Double) {
        guard let media = activePlayingMedia else { return }
        let policy = MediaSkipPolicy(
            mediaId: media.id,
            skipIntroSeconds: max(0, introSeconds),
            skipOutroSeconds: max(0, outroSeconds)
        )
        activeSkipPolicy = policy
        try? database?.upsertSkipPolicy(policy)
        showToast("已保存跳过策略：片头 \(Int(policy.skipIntroSeconds))s / 片尾 \(Int(policy.skipOutroSeconds))s")
    }

    func downloadActiveStreamToLocalLibrary() async {
        guard let media = activePlayingMedia, let src = activePlayingSource else {
            showToast("当前没有可离线下载的媒体流")
            return
        }
        guard src.sourceType == .hlsStream || src.sourceType == .cloud115 else {
            showToast("磁力流请使用「保留到本地片库」按钮")
            return
        }
        let targetURL: URL?
        var headers: [String: String] = [:]
        if src.sourceType == .cloud115 {
            targetURL = activeCloud115StreamURL ?? URL(string: src.uri)
            if !cloud115UserAgent.isEmpty {
                headers["User-Agent"] = cloud115UserAgent
            }
            if !cloud115Cookie.isEmpty {
                headers["Cookie"] = cloud115Cookie
            }
        } else {
            let epURI = activeEpisode?.uri ?? src.uri
            if let upstream = URL(string: epURI) {
                targetURL = (hlsAdFilterEnabled && engineConnected && epURI.lowercased().contains(".m3u8"))
                    ? sidecarClient.hlsProxyURL(for: upstream, adFilter: true)
                    : upstream
            } else {
                targetURL = nil
            }
        }

        guard let streamURL = targetURL else {
            showToast("无法获取当前流的下载地址")
            return
        }

        isDownloadingEpisode = true
        episodeDownloadStatusText = "FFmpeg 正在无损封装 MP4..."
        defer {
            isDownloadingEpisode = false
            episodeDownloadStatusText = ""
        }

        let safeTitle = media.title
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let epTag = activeEpisode.map { "_\($0.codeLabel)" } ?? ""
        let outDir = URL(fileURLWithPath: permanentSaveDir, isDirectory: true)
        let outURL = outDir.appendingPathComponent("\(safeTitle)\(epTag).mp4")

        do {
            let savedBytes = try await FFmpegRemuxStreamBridge.downloadStreamToMP4(
                sourceURL: streamURL,
                headers: headers,
                outputURL: outURL
            )
            let localSrc = MediaSource(
                id: "offline-mp4-\(abs(outURL.path.hashValue))",
                mediaId: media.id,
                sourceType: .localFile,
                displayName: "离线 MP4 归档\(epTag.isEmpty ? "" : " · \(activeEpisode?.codeLabel ?? "")")",
                uri: outURL.path,
                fileSize: savedBytes,
                resolution: src.resolution,
                dynamicRange: src.dynamicRange,
                videoCodec: "H.264/HEVC",
                audioCodec: "AAC",
                hasZhSub: src.hasZhSub,
                isAvailable: true
            )
            if var existing = mediaItems.first(where: { $0.id == media.id }) {
                existing.sources.removeAll { $0.id == localSrc.id }
                existing.sources.insert(localSrc, at: 0)
                try database?.upsertMediaItem(existing)
                activePlayingMedia = existing
            } else {
                var newMedia = media
                newMedia.sources.insert(localSrc, at: 0)
                try database?.upsertMediaItem(newMedia)
                activePlayingMedia = newMedia
            }
            reloadLibrary()
            showToast("离线 MP4 已归档：\(outURL.lastPathComponent)（\(ByteCountFormatter.string(fromByteCount: savedBytes, countStyle: .file))）")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    func refreshWatchHistory() {
        watchHistory = (try? database?.fetchWatchHistory(limit: 40)) ?? []
    }

    func resumeWatchHistoryEntry(_ entry: WatchHistoryEntry) {
        showingWatchHistorySheet = false
        guard let media = mediaItems.first(where: { $0.id == entry.mediaId }) else {
            showToast("该影片已从片库移除")
            return
        }
        let targetSource = media.sources.first(where: { $0.id == entry.sourceId }) ?? preferredSource(for: media)
        if entry.positionSeconds > 5 {
            pendingSeekAfterLoadSeconds = entry.positionSeconds
        }
        selectedMediaId = media.id
        play(media: media, source: targetSource)
    }

    func deleteWatchHistoryEntry(_ entry: WatchHistoryEntry) {
        try? database?.deleteWatchHistoryEntry(sourceId: entry.sourceId)
        refreshWatchHistory()
    }

    func clearAllWatchHistory() {
        try? database?.clearWatchHistory()
        watchHistory = []
        showToast("已清空全部观影记录")
    }

    private static func formatClock(_ sec: Double) -> String {
        let total = max(0, Int(sec))
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    func cancelActiveMagnetLaunch() {
        playbackLaunchTask?.cancel()
        playbackLaunchTask = nil
        if let hash = activeTorrentInfoHash, activeTorrentStats?.state == "initializing" {
            let client = sidecarClient
            Task { try? await client.deleteTorrent(idOrHash: hash, deleteFiles: false) }
        }
        isPreparingStream = false
        streamLoadingStageText = ""
        streamLoadErrorMessage = nil
        activeTorrentInfoHash = nil
        activeTorrentStats = nil
        activeSpace = .library
    }

    func startMagnetPlayback(media: MediaItem, source: MediaSource, fileIndexOverride: Int?) async {
        isPreparingStream = true
        streamLoadErrorMessage = nil

        if !engineConnected {
            streamLoadingStageText = "正在启动本地 Rust librqbit 引擎..."
            await bootSidecarAndStartPolling()
        }
        guard !Task.isCancelled else { return }
        guard engineConnected else {
            isPreparingStream = false
            streamLoadingStageText = ""
            streamLoadErrorMessage = "Rust librqbit 引擎未启动，无法边下边播。请点击「重新连接」或重启引擎。"
            showToast("Rust librqbit 引擎未启动，无法边下边播")
            return
        }

        streamLoadingStageText = "正在拉取活跃公网 Tracker 节点..."
        let liveTrackers = await DynamicTrackerService.shared.activeTrackers()
        guard !Task.isCancelled else { return }

        streamLoadingStageText = "正在向引擎提交非阻塞磁力任务..."
        do {
            let initial = try await sidecarClient.submitMagnet(
                source.uri,
                trackers: liveTrackers,
                asyncInit: true
            )
            guard !Task.isCancelled else { return }
            self.activeTorrentInfoHash = initial.infoHash
            self.activeTorrentStats = initial
            if let msg = initial.statusMessage, !msg.isEmpty {
                self.streamLoadingStageText = msg
            }

            // If torrent is already live (cached/re-added), attach stream immediately!
            if initial.state != "initializing" && (!initial.files.isEmpty || initial.totalBytes > 0) {
                attachLiveTorrentPlayback(resp: initial, media: media, source: source, fileIndexOverride: fileIndexOverride)
                return
            }

            // Non-blocking wait loop driven by 1s SSE + 1.5s fallback poll until metadata resolves or errors.
            let deadline = Date().addingTimeInterval(65.0)
            while Date() < deadline {
                guard !Task.isCancelled else { return }
                try? await Task.sleep(for: .milliseconds(900))
                guard !Task.isCancelled else { return }

                let latest: EngineTorrentResponse
                if let sseSnap = self.activeTorrentStats,
                   sseSnap.infoHash.caseInsensitiveCompare(initial.infoHash) == .orderedSame,
                   (sseSnap.state != "initializing" || sseSnap.errorMessage != nil) {
                    latest = sseSnap
                } else if let polled = try? await sidecarClient.getTorrent(idOrHash: initial.infoHash) {
                    self.activeTorrentStats = polled
                    latest = polled
                } else {
                    continue
                }

                if let msg = latest.statusMessage, !msg.isEmpty {
                    self.streamLoadingStageText = msg
                }

                if latest.state == "error" || latest.errorMessage != nil {
                    let detail = latest.errorMessage ?? "磁力解析超时"
                    handleMagnetLaunchFailure(detail)
                    return
                }

                if latest.state != "initializing" && (!latest.files.isEmpty || latest.totalBytes > 0) {
                    attachLiveTorrentPlayback(resp: latest, media: media, source: source, fileIndexOverride: fileIndexOverride)
                    return
                }
            }

            handleMagnetLaunchFailure("metadata_timeout: 60秒内未从 DHT/Tracker 连接到有效做种节点")
        } catch {
            guard !Task.isCancelled else { return }
            handleMagnetLaunchFailure(error.localizedDescription)
        }
    }

    private func handleMagnetLaunchFailure(_ detail: String) {
        self.isPreparingStream = false
        self.streamLoadingStageText = ""
        if detail.contains("timeout") || detail.contains("45秒") || detail.contains("60秒") || detail.contains("timed out") {
            self.streamLoadErrorMessage = "60 秒内未从公网 DHT / Tracker 获取到有效做种数据（可能原因：当前磁力冷门断种或仅限迅雷专有源，或代理节点拦截了 BT/P2P 流量）。建议：点击「重新连接」、在设置中检查网络/代理配置，或更换标准高健康度 BT 磁力源。"
        } else {
            self.streamLoadErrorMessage = "磁力流建立失败：\(detail)"
        }
        showToast("磁力起播失败：\(detail)")
    }

    private func attachLiveTorrentPlayback(
        resp: EngineTorrentResponse,
        media: MediaItem,
        source: MediaSource,
        fileIndexOverride: Int?
    ) {
        self.activeTorrentInfoHash = resp.infoHash
        self.activeTorrentStats = resp

        let fileIdx = fileIndexOverride ?? resp.primaryFileIndex
        let streamURL = sidecarClient.streamURL(infoHash: resp.infoHash, fileIndex: fileIdx)

        let videoFiles = resp.files.filter(\.isVideo)
        if videoFiles.count > 1 {
            let eps = EpisodeOrderingService.buildEpisodes(
                from: resp.files,
                mediaId: media.id,
                infoHash: resp.infoHash,
                magnetURI: source.uri
            )
            self.activeEpisodeList = eps
            self.activeEpisode = eps.first { $0.fileIndex == fileIdx } ?? eps.first
        }

        var headers: [String: String] = [:]
        if !sidecarClient.bearerToken.isEmpty {
            headers["Authorization"] = "Bearer \(sidecarClient.bearerToken)"
        }
        let primaryFile = resp.files.first(where: { $0.index == fileIdx })
        let suggestedName = primaryFile?.name ?? resp.name
        self.isPreparingStream = false
        self.streamLoadingStageText = ""
        self.streamLoadErrorMessage = nil
        playerEngine.load(url: streamURL, headers: headers, suggestedFilename: suggestedName)
        markWatchingIfNeeded(media)
        showToast("流通道已建立：\(resp.name)（\(resp.peers) Peers）")

        // Item 3: Auto-load embedded/adjacent subtitle file from torrent when available
        let subtitleFiles = resp.files.filter(\.isSubtitle)
        if let preferredSub = Self.selectPreferredTorrentSubtitle(from: subtitleFiles) {
            let client = sidecarClient
            let infoHash = resp.infoHash
            Task { [weak self] in
                guard let localSubURL = try? await client.downloadSubtitleFile(
                    infoHash: infoHash,
                    fileIndex: preferredSub.index,
                    suggestedFilename: preferredSub.name
                ) else { return }
                await MainActor.run {
                    guard let self, self.activeTorrentInfoHash == infoHash else { return }
                    if (try? self.playerEngine.loadExternalSubtitle(url: localSubURL)) != nil {
                        self.showToast("已自动载入种子字幕：\(URL(fileURLWithPath: preferredSub.name).lastPathComponent)")
                    }
                }
            }
        }

        // Item 5: Backfill real torrent tech specs & draft media title/metadata back into SQLite library
        Task { [weak self] in
            await self?.backfillLibraryMetadataFromTorrent(
                media: media,
                source: source,
                torrent: resp,
                primaryFile: primaryFile
            )
        }
    }

    static func selectPreferredTorrentSubtitle(from files: [EngineTorrentFile]) -> EngineTorrentFile? {
        guard !files.isEmpty else { return nil }
        let zhKeywords = ["chs", "cht", "zh", "chi", "zho", "中文", "简体", "繁体", "中字", "双语"]
        if let zh = files.first(where: { f in
            let lower = f.name.lowercased()
            return zhKeywords.contains { lower.contains($0) }
        }) {
            return zh
        }
        return files.first
    }

    private func backfillLibraryMetadataFromTorrent(
        media: MediaItem,
        source: MediaSource,
        torrent: EngineTorrentResponse,
        primaryFile: EngineTorrentFile?
    ) async {
        // Only backfill persisted library entries (skip transient ad-hoc LIVE items unless already in DB)
        guard let existing = mediaItems.first(where: { $0.id == media.id }) else { return }
        let rawName = primaryFile?.name ?? torrent.name
        let parsed = MediaFilenameParser.parse(rawName)
        let realSize = primaryFile?.length ?? torrent.totalBytes
        let hasTorrentSub = torrent.files.contains(where: \.isSubtitle)

        var updated = existing
        if let srcIdx = updated.sources.firstIndex(where: { $0.id == source.id }) {
            var s = updated.sources[srcIdx]
            if realSize > 0 { s.fileSize = realSize }
            if !parsed.resolution.isEmpty { s.resolution = parsed.resolution }
            if !parsed.dynamicRange.isEmpty { s.dynamicRange = parsed.dynamicRange }
            if !parsed.videoCodec.isEmpty { s.videoCodec = parsed.videoCodec }
            if !parsed.audioCodec.isEmpty { s.audioCodec = parsed.audioCodec }
            if parsed.hasZhSub || hasTorrentSub { s.hasZhSub = true }
            if torrent.peers > 0 { s.peersCount = torrent.peers }
            let sizeTag = realSize > 0 ? " · \(ByteCountFormatter.string(fromByteCount: realSize, countStyle: .file))" : ""
            s.displayName = "磁力 · \(s.resolution)\(sizeTag)"
            updated.sources[srcIdx] = s
            if activePlayingSource?.id == s.id {
                activePlayingSource = s
            }
        }

        let isDraft = updated.id.hasPrefix("imdb-draft-")
            || updated.id.hasPrefix("magnet-")
            || updated.matchConfidence < 72
            || updated.title == "未命名磁力影片"
            || updated.originalTitle.hasPrefix("magnet:?")

        if isDraft {
            let cleanedTitle = parsed.cleanTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanedTitle.isEmpty && cleanedTitle.count >= 2 && cleanedTitle != "未命名磁力影片" {
                updated.title = cleanedTitle
                updated.originalTitle = URL(fileURLWithPath: rawName).deletingPathExtension().lastPathComponent
                if let yr = parsed.releaseYear {
                    updated.releaseYear = yr
                }
                if updated.overview.contains("仅包含 InfoHash") || updated.overview.isEmpty {
                    updated.overview = "已从实时种子元数据回填：\(rawName)（\(ByteCountFormatter.string(fromByteCount: realSize, countStyle: .file))）。可在放映室点击「重新匹配」绑定精确 IMDb 海报与演职员。"
                }
            }
        }

        if updated != existing {
            try? database?.upsertMediaItem(updated)
            if activePlayingMedia?.id == updated.id {
                activePlayingMedia = updated
            }
            reloadLibrary()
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
            peersCount: 0
        )
        let tempMedia = MediaItem(
            id: mediaId,
            frameCode: "LIVE",
            mediaType: (parsed.season != nil || parsed.episode != nil) ? .tv : .movie,
            title: parsed.cleanTitle,
            originalTitle: label,
            releaseYear: parsed.releaseYear ?? 2024,
            sources: [source]
        )
        play(media: tempMedia, source: source)
    }

    func openLocalVideoFile(_ url: URL) {
        let parsed = MediaFilenameParser.parse(url.lastPathComponent)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let mediaId = "local-direct-\(url.path.hashValue)"
        let source = MediaSource(
            mediaId: mediaId,
            sourceType: .localFile,
            displayName: "本地直播 · \(parsed.resolution)",
            uri: url.path,
            fileSize: size,
            resolution: parsed.resolution,
            dynamicRange: parsed.dynamicRange,
            videoCodec: parsed.videoCodec,
            audioCodec: parsed.audioCodec,
            hasZhSub: parsed.hasZhSub || !SubtitleParser.discoverAdjacentSubtitles(for: url).isEmpty
        )
        let media = MediaItem(
            id: mediaId,
            frameCode: "LOC",
            title: parsed.cleanTitle,
            originalTitle: url.lastPathComponent,
            releaseYear: parsed.releaseYear ?? 2024,
            sources: [source]
        )
        play(media: media, source: source)
    }

    func openTorrentFile(_ url: URL) {
        Task {
            do {
                let data = try Data(contentsOf: url)
                let info = try BencodeParser.parseTorrent(data: data)
                let parsed = MediaFilenameParser.parse(info.name)
                if !engineConnected {
                    await bootSidecarAndStartPolling()
                }
                guard engineConnected else {
                    showToast("Rust librqbit 引擎未就绪，无法解析播放种子")
                    return
                }
                let resp = try await sidecarClient.submitTorrentData(data, trackers: info.trackers)
                let mediaId = "torrent-\(resp.infoHash)"
                let source = MediaSource(
                    mediaId: mediaId,
                    sourceType: .torrent,
                    displayName: "种子流 · \(parsed.resolution)",
                    uri: info.magnetURI ?? url.path,
                    infoHash: resp.infoHash,
                    fileIndex: resp.primaryFileIndex,
                    fileSize: info.totalSize,
                    resolution: parsed.resolution,
                    dynamicRange: parsed.dynamicRange,
                    videoCodec: parsed.videoCodec,
                    audioCodec: parsed.audioCodec,
                    hasZhSub: parsed.hasZhSub,
                    peersCount: resp.peers
                )
                let eps = resp.files.filter(\.isVideo).count > 1
                    ? EpisodeOrderingService.buildEpisodes(from: resp.files, mediaId: mediaId, infoHash: resp.infoHash, magnetURI: source.uri)
                    : []
                let media = MediaItem(
                    id: mediaId,
                    frameCode: "TOR",
                    mediaType: eps.count > 1 ? .tv : .movie,
                    title: parsed.cleanTitle,
                    originalTitle: info.name,
                    releaseYear: parsed.releaseYear ?? 2024,
                    sources: [source],
                    episodes: eps
                )
                self.activePlayingMedia = media
                self.activePlayingSource = source
                self.activeTorrentInfoHash = resp.infoHash
                self.activeTorrentStats = resp
                self.activeEpisodeList = eps
                self.activeEpisode = eps.first
                self.activeSpace = .theater

                let streamURL = sidecarClient.streamURL(infoHash: resp.infoHash, fileIndex: resp.primaryFileIndex)
                var headers: [String: String] = [:]
                if !sidecarClient.bearerToken.isEmpty {
                    headers["Authorization"] = "Bearer \(sidecarClient.bearerToken)"
                }
                let suggestedName = resp.files.first(where: { $0.index == resp.primaryFileIndex })?.name ?? info.name
                playerEngine.load(url: streamURL, headers: headers, suggestedFilename: suggestedName)
                showToast("已载入种子《\(info.name)》\(eps.count > 1 ? "（共 \(eps.count) 集）" : "")")
            } catch {
                showToast("种子文件播放失败：\(error.localizedDescription)")
            }
        }
    }

    func playRemoteTorrentURL(_ url: URL) {
        Task {
            showToast("正在下载远程 .torrent 种子...")
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).torrent")
                try data.write(to: tmp)
                openTorrentFile(tmp)
            } catch {
                showToast("下载种子失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: - VLC-Level Controls

    func togglePlayPause() {
        if isPlaying {
            playerEngine.pause()
            persistPlaybackProgress(currentTime: playerSnapshot.currentTime, duration: playerSnapshot.duration)
        } else {
            playerEngine.play()
        }
    }

    func seekToRatio(_ ratio: Double) {
        let clamped = max(0, min(1, ratio))
        playbackProgressRatio = clamped
        let dur = playerSnapshot.duration > 0 ? playerSnapshot.duration : Double((activePlayingMedia?.runtimeMinutes ?? 120) * 60)
        let targetSec = dur * clamped
        playerEngine.seek(to: targetSec)
        persistPlaybackProgress(currentTime: targetSec, duration: dur)
    }

    func seekRelative(_ deltaSeconds: Double) {
        playerEngine.seek(to: max(0, playerSnapshot.currentTime + deltaSeconds))
    }

    func stepFrame(by count: Int) {
        playerEngine.stepFrame(by: count)
        showToast(count > 0 ? "逐帧前进 +1 帧" : "逐帧后退 -1 帧")
    }

    func cycleABLoop() {
        showToast(playerEngine.cycleABLoop())
    }

    func toggleAlwaysOnTop() {
        isAlwaysOnTop.toggle()
        NSApp.keyWindow?.level = isAlwaysOnTop ? .floating : .normal
        showToast(isAlwaysOnTop ? "已开启悬浮置顶观影窗" : "已取消窗口置顶")
    }

    func captureScreenshot() {
        Task {
            let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            do {
                let saved = try await playerEngine.captureScreenshot(to: desktop)
                showToast("原分辨率截图已保存至桌面：\(saved.lastPathComponent)")
            } catch {
                showToast("截图失败：\(error.localizedDescription)")
            }
        }
    }

    func openInExternalPlayer(_ player: ExternalPlayerApp) {
        guard let url = activePlaybackURL else {
            showToast("当前没有可传递的播放地址")
            return
        }
        if ExternalPlayerApp.open(url: url, in: player) {
            showToast("已在 \(player.rawValue) 中打开当前片流")
        } else {
            showToast("未检测到已安装 \(player.rawValue)（\(player.bundlePath)）")
        }
    }

    func handleTheaterKey(_ character: String) -> Bool {
        guard let action = keybindingPreset.matchAction(character: character) else { return false }
        switch action {
        case .togglePlayPause: togglePlayPause()
        case .seekForward: seekRelative(keybindingPreset.seekStepSeconds)
        case .seekBackward: seekRelative(-keybindingPreset.seekStepSeconds)
        case .frameStepForward: stepFrame(by: 1)
        case .frameStepBackward: stepFrame(by: -1)
        case .speedUp:
            let next = min(4.0, playbackRate + 0.25)
            applyPlaybackRate(next)
            showToast("倍速：\(String(format: "%.2gx", next))")
        case .speedDown:
            let next = max(0.25, playbackRate - 0.25)
            applyPlaybackRate(next)
            showToast("倍速：\(String(format: "%.2gx", next))")
        case .cycleABLoop: cycleABLoop()
        case .screenshot: captureScreenshot()
        case .cycleSubtitle:
            dualSubtitlesEnabled.toggle()
            showToast(dualSubtitlesEnabled ? "双语字幕：开" : "双语字幕：关")
        }
        return true
    }

    func applyVolumePercent(_ percent: Double) {
        let clamped = max(0, min(200, percent))
        volumePercent = clamped
        if clamped > 0 {
            lastNonZeroVolumePercent = clamped
        }
        playerEngine.setVolumePercent(clamped)
    }

    func toggleMute() {
        if volumePercent > 0 {
            applyVolumePercent(0)
            showToast("已静音")
        } else {
            let restored = lastNonZeroVolumePercent > 0 ? lastNonZeroVolumePercent : 100
            applyVolumePercent(restored)
            showToast("已恢复音量：\(Int(restored))%")
        }
    }

    func toggleFullScreen() {
        NSApp.keyWindow?.toggleFullScreen(nil)
    }

    func applyAudioEQChange() {
        playerEngine.applyAudioEQ(audioEQ)
    }

    func jumpToChapter(_ chapter: MediaChapter) {
        playerEngine.seek(to: chapter.startTime)
        showToast("已跳转章节：\(chapter.title)")
    }

    func applyPlaybackRate(_ rate: Double) {
        playbackRate = rate
        playerEngine.setRate(rate)
    }

    func applySubtitleOffset(_ seconds: Double) {
        subtitleOffsetSeconds = seconds
        playerEngine.setSubtitleOffset(seconds)
    }

    // MARK: - Online Subtitles (OpenSubtitles)

    func searchOnlineSubtitles(customQuery: String = "") async {
        let client = OpenSubtitlesClient(apiKey: openSubtitlesAPIKey)
        guard client.isConfigured else {
            showingSettings = true
            showToast("请先在暗房设置中填写免费 OpenSubtitles API Key")
            return
        }

        isSearchingSubtitles = true
        defer { isSearchingSubtitles = false }

        var hash: String? = nil
        if let src = activePlayingSource, src.sourceType == .localFile {
            hash = try? OpenSubtitlesClient.computeOpenSubtitlesHash(for: URL(fileURLWithPath: src.uri))
        }
        let q = customQuery.isEmpty ? (activePlayingMedia?.originalTitle ?? activePlayingMedia?.title ?? "") : customQuery

        do {
            let results = try await client.search(query: q, imdbId: activePlayingMedia?.imdbId, movieHash: hash)
            self.onlineSubtitles = results
            showToast(results.isEmpty ? "未匹配到在线字幕，可尝试英文片名搜索" : "找到 \(results.count) 份在线字幕")
        } catch {
            showToast("在线字幕搜索失败：\(error.localizedDescription)")
        }
    }

    func applyOnlineSubtitle(_ result: OnlineSubtitleResult) async {
        let client = OpenSubtitlesClient(apiKey: openSubtitlesAPIKey)
        do {
            let fileURL = try await client.downloadSubtitle(fileId: result.fileId, suggestedFileName: result.fileName)
            try playerEngine.loadExternalSubtitle(url: fileURL)
            showToast("已下载并加载字幕：\(result.fileName)")
        } catch {
            showToast("字幕下载失败：\(error.localizedDescription)")
        }
    }

    func pickAndLoadExternalSubtitle() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "选择外挂字幕 (.srt / .ass / .vtt)"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try playerEngine.loadExternalSubtitle(url: url)
                showToast("已加载字幕：\(url.lastPathComponent)")
            } catch {
                showToast("字幕加载失败：\(error.localizedDescription)")
            }
        }
    }

    func pickAndOpenLocalMedia() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.title = "选择本地视频或 .torrent 种子文件"
        if panel.runModal() == .OK, let url = panel.url {
            if url.pathExtension.lowercased() == "torrent" {
                openTorrentFile(url)
            } else {
                openLocalVideoFile(url)
            }
        }
    }

    func closeMiniStage() {
        playbackLaunchTask?.cancel()
        playbackLaunchTask = nil
        persistPlaybackProgress(currentTime: playerSnapshot.currentTime, duration: playerSnapshot.duration)
        playerEngine.pause()
        isPlaying = false
        isPreparingStream = false
        streamLoadingStageText = ""
        streamLoadErrorMessage = nil
        activePlayingMedia = nil
        activePlayingSource = nil
        activeTorrentInfoHash = nil
        activeTorrentStats = nil
        activeCloud115StreamURL = nil
        showToast("已关闭悬浮影院微窗")
    }

    // MARK: - LAN DLNA Casting

    func discoverDLNADevices() async {
        isDiscoveringDLNA = true
        defer { isDiscoveringDLNA = false }
        let devices = await DLNACastService.discoverDevices(timeoutSeconds: 2.2)
        self.discoveredDLNADevices = devices
        showToast(devices.isEmpty ? "局域网未发现支持 DLNA/UPnP 的电视或投屏设备" : "发现 \(devices.count) 台局域网 DLNA 设备")
    }

    func castActiveStream(to device: DLNADevice) async {
        guard let lanIP = DLNACastService.localLANIPv4Address() else {
            showToast("无法获取本机局域网 IPv4 地址")
            return
        }
        if !engineConnected {
            await bootSidecarAndStartPolling()
        }
        guard engineConnected else {
            showToast("需要 Rust 流媒体引擎开启局域网只读投屏通道")
            return
        }

        do {
            let grant: CastGrantResponse
            let castTitle: String
            if let torrent = activeTorrentStats {
                let fileIdx = activeEpisode?.fileIndex ?? torrent.primaryFileIndex
                grant = try await sidecarClient.grantLanCast(infoHash: torrent.infoHash, fileIndex: fileIdx)
                castTitle = activePlayingMedia?.title ?? torrent.name
            } else if let src = activePlayingSource, src.sourceType == .localFile {
                grant = try await sidecarClient.grantLanFileCast(filePath: src.uri)
                castTitle = activePlayingMedia?.title ?? URL(fileURLWithPath: src.uri).deletingPathExtension().lastPathComponent
            } else {
                showToast("请先开始播放本地视频或磁力片流再投屏")
                return
            }

            guard let lanURL = URL(string: "http://\(lanIP):\(grant.lanPort)\(grant.streamPath)") else {
                showToast("投屏流地址构建失败")
                return
            }
            try await DLNACastService.cast(
                streamURL: lanURL,
                title: castTitle,
                to: device
            )
            self.activeCastingDevice = device
            showToast("已向「\(device.friendlyName)」推送只读安全流（端口 \(grant.lanPort)）")
        } catch {
            showToast("DLNA 投屏失败：\(error.localizedDescription)")
        }
    }

    func stopDLNACast() async {
        if let dev = activeCastingDevice {
            try? await DLNACastService.stop(on: dev)
        }
        try? await sidecarClient.revokeLanCast()
        activeCastingDevice = nil
        showToast("已停止 DLNA 投屏并关闭局域网只读端口")
    }

    // MARK: - Cache Governance & Permanent Save

    func refreshCacheStats() async {
        guard engineConnected else { return }
        if let stats = try? await sidecarClient.fetchCacheStats() {
            self.cacheStats = stats
        }
    }

    func pruneCacheNow() async {
        guard engineConnected else {
            showToast("Rust 引擎未连接")
            return
        }
        let maxBytes = Int64(cacheLimitGB * 1024 * 1024 * 1024)
        do {
            let report = try await sidecarClient.pruneCache(maxBytes: maxBytes)
            await refreshCacheStats()
            showToast("LRU 清理完成：释放 \(report.formattedFreedSize)（移除 \(report.removedFiles) 个旧缓存）")
        } catch {
            showToast("LRU 清理失败：\(error.localizedDescription)")
        }
    }

    func saveActiveStreamToPermanentLibrary() async {
        guard let torrent = activeTorrentStats, let media = activePlayingMedia else {
            showToast("当前没有活跃的 P2P 磁力流可保存")
            return
        }
        isSavingStreamToDisk = true
        defer { isSavingStreamToDisk = false }

        let fileIndex = activeEpisode?.fileIndex ?? torrent.primaryFileIndex
        do {
            let saved = try await sidecarClient.saveTorrentFileToLibrary(
                idOrHash: torrent.infoHash,
                fileIndex: fileIndex,
                destinationDir: permanentSaveDir
            )
            let localSrc = MediaSource(
                id: "saved-\(torrent.infoHash)-\(fileIndex)",
                mediaId: media.id,
                sourceType: .localFile,
                displayName: "本地永久收藏 (\(saved.linkMode == "hardlink" ? "硬链接" : "已归档"))",
                uri: saved.savedPath,
                fileSize: saved.sizeBytes,
                resolution: activePlayingSource?.resolution ?? "1080p",
                dynamicRange: activePlayingSource?.dynamicRange ?? "SDR",
                videoCodec: activePlayingSource?.videoCodec ?? "HEVC",
                audioCodec: activePlayingSource?.audioCodec ?? "AAC",
                hasZhSub: activePlayingSource?.hasZhSub ?? false,
                isAvailable: true
            )
            var updatedMedia = media
            updatedMedia.sources.removeAll { $0.id == localSrc.id }
            updatedMedia.sources.insert(localSrc, at: 0)
            try database?.upsertMediaItem(updatedMedia)
            reloadLibrary()
            showToast("已永久保存至本地片库：\(URL(fileURLWithPath: saved.savedPath).lastPathComponent)")
        } catch {
            showToast("保存失败：\(error.localizedDescription)")
        }
    }
}
