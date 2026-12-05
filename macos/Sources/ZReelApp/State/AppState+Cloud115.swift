import Foundation
import WebKit
import ZReelCore

@MainActor
extension AppState {
    var hasCloud115Configured: Bool {
        !cloud115Cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Account & Cookie Sync

    func verifyCloud115Account() async {
        let cookie = cloud115Cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cookie.isEmpty else {
            cloud115Account = nil
            showToast("请先粘贴 115 Cookie 或在内置浏览器登录后一键读取")
            return
        }
        do {
            let info = try await Cloud115Service.shared.verifyAccount(cookie: cookie, userAgent: cloud115UserAgent)
            cloud115Account = info
            showToast("115 网盘已连接：\(info.displayName)\(info.isVIP ? " (VIP)" : "")")
        } catch {
            cloud115Account = nil
            showToast("115 验证失败：\(error.localizedDescription)")
        }
    }

    func open115WebLoginInBrowser() {
        showingSettings = false
        showingCloud115Sheet = false
        activeSpace = .browser
        browserSubMode = .webBrowser
        navigateActiveTab(to: "https://115.com/")
        showToast("请在内置浏览器中扫码或登录 115，完成后回到「115 网盘 / 设置」点击一键同步 Cookie")
    }

    func captureCloud115CookieFromBrowser() async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let cookies = await withCheckedContinuation { continuation in
            store.getAllCookies { list in
                continuation.resume(returning: list)
            }
        }
        let matching = cookies.filter { c in
            let d = c.domain.lowercased()
            return d == "115.com" || d.hasSuffix(".115.com")
        }
        guard !matching.isEmpty else {
            showToast("内置浏览器中尚未检测到 115 登录态，请先点击「打开 115 网页登录」")
            return
        }

        // Deduplicate by cookie name (prefer latest/longest value)
        var map: [String: String] = [:]
        for c in matching {
            map[c.name] = c.value
        }
        let hasAuth = map.keys.contains { ["UID", "CID", "SEID"].contains($0.uppercased()) }
        guard hasAuth else {
            showToast("未读取到有效 115 登录凭证（UID/CID/SEID），请确认已在内置浏览器完成登录")
            return
        }

        let header = map
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "; ")
        self.cloud115Cookie = header
        await verifyCloud115Account()
    }

    // MARK: - Sync Magnet to 115 Offline Download

    func syncMagnetTo115(magnetURI: String, media: MediaItem? = nil) async {
        guard hasCloud115Configured else {
            showingSettings = true
            showToast("请先在暗房设置中配置 115 网盘 Cookie")
            return
        }
        guard !isSyncingTo115 else { return }
        isSyncingTo115 = true
        defer { isSyncingTo115 = false }

        do {
            let result = try await Cloud115Service.shared.addOfflineMagnet(
                magnetURI,
                cookie: cloud115Cookie,
                targetCID: cloud115TargetCID,
                userAgent: cloud115UserAgent
            )
            showToast(result.message)

            // Poll up to 3 times (1.2s, 2.5s, 4.0s) to catch 115 cloud instant-cache (秒传)
            let targetHash = (result.infoHash ?? MediaFilenameParser.extractInfoHash(from: magnetURI) ?? "").lowercased()
            let waitSchedule: [Double] = [1.2, 2.5, 4.0]
            var attachedFile: Cloud115FileItem?

            for delay in waitSchedule {
                try? await Task.sleep(for: .seconds(delay))
                guard let tasks = try? await Cloud115Service.shared.fetchOfflineTasks(
                    cookie: cloud115Cookie,
                    page: 1,
                    userAgent: cloud115UserAgent
                ) else { continue }
                self.cloud115OfflineTasks = tasks

                if let matched = tasks.first(where: { !$0.infoHash.isEmpty && $0.infoHash.lowercased() == targetHash }),
                   matched.isCompleted,
                   let videoFile = try? await Cloud115Service.shared.findPrimaryVideoFile(
                       forTask: matched,
                       cookie: cloud115Cookie,
                       userAgent: cloud115UserAgent
                   ),
                   !videoFile.pickCode.isEmpty {
                    attachedFile = videoFile
                    break
                }
            }

            if let videoFile = attachedFile {
                if let targetMedia = media {
                    _ = attachCloud115Source(
                        to: targetMedia,
                        pickCode: videoFile.pickCode,
                        fileName: videoFile.name,
                        sizeBytes: videoFile.sizeBytes
                    )
                    showToast("115 秒传完成！已为《\(targetMedia.title)》挂载 115 优先片源，点击放映即享满速")
                } else {
                    showToast("115 秒传完成：\(videoFile.name)（可在「115」面板一键播放）")
                }
            } else {
                showToast("已推送到 115 离线下载，完成后点击「立即放映」将自动优先通过 115 播放")
            }
        } catch {
            showToast("同步到 115 失败：\(error.localizedDescription)")
        }
    }

    /// On-demand check before P2P playback: if the user already synced this magnet to 115 and
    /// 115 cloud offline has completed, automatically attach & return the `.cloud115` source so
    /// clicking "立即放映" seamlessly plays via 115 high-speed stream!
    func tryResolveCompleted115Source(for media: MediaItem, magnetSource: MediaSource) async -> MediaSource? {
        guard hasCloud115Configured else { return nil }
        let targetHash = (magnetSource.infoHash ?? MediaFilenameParser.extractInfoHash(from: magnetSource.uri) ?? "").lowercased()
        guard !targetHash.isEmpty else { return nil }

        guard let tasks = try? await Cloud115Service.shared.fetchOfflineTasks(
            cookie: cloud115Cookie,
            page: 1,
            userAgent: cloud115UserAgent
        ) else {
            return nil
        }
        self.cloud115OfflineTasks = tasks

        guard let matched = tasks.first(where: { !$0.infoHash.isEmpty && $0.infoHash.lowercased() == targetHash }),
              matched.isCompleted,
              let videoFile = try? await Cloud115Service.shared.findPrimaryVideoFile(
                  forTask: matched,
                  cookie: cloud115Cookie,
                  userAgent: cloud115UserAgent
              ),
              !videoFile.pickCode.isEmpty else {
            return nil
        }

        return attachCloud115Source(
            to: media,
            pickCode: videoFile.pickCode,
            fileName: videoFile.name,
            sizeBytes: videoFile.sizeBytes
        )
    }

    @discardableResult
    func attachCloud115Source(
        to media: MediaItem,
        pickCode: String,
        fileName: String,
        sizeBytes: Int64
    ) -> MediaSource {
        let parsed = MediaFilenameParser.parse(fileName)
        let uri = Cloud115Service.canonicalPickCodeURI(pickCode)
        let sizeTag = sizeBytes > 0 ? " · \(ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file))" : ""
        let cloudSrc = MediaSource(
            id: "115-\(pickCode)",
            mediaId: media.id,
            sourceType: .cloud115,
            displayName: "115 云端秒播 · \(parsed.resolution)\(sizeTag)",
            uri: uri,
            fileSize: sizeBytes,
            resolution: parsed.resolution,
            dynamicRange: parsed.dynamicRange,
            videoCodec: parsed.videoCodec,
            audioCodec: parsed.audioCodec,
            hasZhSub: parsed.hasZhSub,
            peersCount: 999,
            isAvailable: true
        )
        var updated = mediaItems.first(where: { $0.id == media.id }) ?? media
        updated.sources.removeAll { $0.id == cloudSrc.id || $0.uri == uri }
        updated.sources.insert(cloudSrc, at: 0)
        try? database?.upsertMediaItem(updated)
        reloadLibrary()
        return cloudSrc
    }

    // MARK: - Offline Tasks & Cloud File Browser

    func refreshCloud115OfflineTasks() async {
        guard hasCloud115Configured else {
            showToast("请先配置 115 Cookie")
            return
        }
        isLoading115Tasks = true
        defer { isLoading115Tasks = false }
        do {
            let tasks = try await Cloud115Service.shared.fetchOfflineTasks(
                cookie: cloud115Cookie,
                page: 1,
                userAgent: cloud115UserAgent
            )
            self.cloud115OfflineTasks = tasks
        } catch {
            showToast("刷新 115 离线列表失败：\(error.localizedDescription)")
        }
    }

    func loadCloud115Folder(cid: String, name: String? = nil, pushToStack: Bool = false) async {
        guard hasCloud115Configured else {
            showToast("请先配置 115 Cookie")
            return
        }
        isLoading115Files = true
        defer { isLoading115Files = false }
        do {
            let items = try await Cloud115Service.shared.listFiles(
                inFolderCID: cid,
                cookie: cloud115Cookie,
                userAgent: cloud115UserAgent
            )
            self.cloud115BrowserFiles = items
            if pushToStack, let name {
                if cloud115FolderStack.last?.cid != cid {
                    cloud115FolderStack.append((cid: cid, name: name))
                }
            }
        } catch {
            showToast("读取 115 目录失败：\(error.localizedDescription)")
        }
    }

    func popCloud115Folder() async {
        guard cloud115FolderStack.count > 1 else { return }
        cloud115FolderStack.removeLast()
        let current = cloud115FolderStack.last ?? ("0", "根目录")
        await loadCloud115Folder(cid: current.cid, name: nil, pushToStack: false)
    }

    // MARK: - Play or Ingest via 115 Link / Offline Task / Cloud File

    func playCloud115Link(
        _ rawInput: String,
        titleHint: String? = nil,
        saveToLibrary: Bool = false
    ) async {
        guard let kind = Cloud115Service.parse115Link(rawInput) else {
            showToast("无法识别为有效的 115 链接（支持 115 直链 / .m3u8 / pickcode / 分享链接）")
            return
        }

        switch kind {
        case .shareLink:
            showingCloud115Sheet = false
            activeSpace = .browser
            browserSubMode = .webBrowser
            navigateActiveTab(to: rawInput.trimmingCharacters(in: .whitespacesAndNewlines))
            showToast("已在内置浏览器打开 115 分享链接，转存到网盘后即可在「115 网盘」面板一键播放")

        case .directStream(let url, let suggested):
            let label = (titleHint?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? suggested
                ?? url.lastPathComponent
            let parsed = MediaFilenameParser.parse(label)
            let mediaId = saveToLibrary
                ? "115-direct-\(abs(url.absoluteString.hashValue))"
                : "115-live-\(UUID().uuidString.prefix(8))"
            let source = MediaSource(
                id: "115-url-\(abs(url.absoluteString.hashValue))",
                mediaId: mediaId,
                sourceType: .cloud115,
                displayName: "115 链接直播 · \(parsed.resolution)",
                uri: url.absoluteString,
                resolution: parsed.resolution,
                dynamicRange: parsed.dynamicRange,
                videoCodec: parsed.videoCodec,
                audioCodec: parsed.audioCodec,
                hasZhSub: parsed.hasZhSub,
                peersCount: 999,
                isAvailable: true
            )
            let media = await buildAndOptionallySave115Media(
                mediaId: mediaId,
                rawLabel: label,
                parsed: parsed,
                source: source,
                saveToLibrary: saveToLibrary
            )
            showingCloud115Sheet = false
            play(media: media, source: source)

        case .pickCode(let pc):
            guard hasCloud115Configured else {
                showingSettings = true
                showToast("通过 115 PickCode 播放需先配置 115 Cookie")
                return
            }
            var resolvedName = titleHint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if resolvedName.isEmpty {
                if let stream = try? await Cloud115Service.shared.resolvePlayableStream(
                    pickCode: pc,
                    cookie: cloud115Cookie,
                    userAgent: cloud115UserAgent
                ) {
                    resolvedName = stream.fileName
                } else {
                    resolvedName = "115 云端影片 \(pc.prefix(6))"
                }
            }
            let parsed = MediaFilenameParser.parse(resolvedName)
            let mediaId = "115-pc-\(pc)"
            let source = MediaSource(
                id: "115-\(pc)",
                mediaId: mediaId,
                sourceType: .cloud115,
                displayName: "115 云端秒播 · \(parsed.resolution)",
                uri: Cloud115Service.canonicalPickCodeURI(pc),
                resolution: parsed.resolution,
                dynamicRange: parsed.dynamicRange,
                videoCodec: parsed.videoCodec,
                audioCodec: parsed.audioCodec,
                hasZhSub: parsed.hasZhSub,
                peersCount: 999,
                isAvailable: true
            )
            let media = await buildAndOptionallySave115Media(
                mediaId: mediaId,
                rawLabel: resolvedName,
                parsed: parsed,
                source: source,
                saveToLibrary: saveToLibrary
            )
            showingCloud115Sheet = false
            play(media: media, source: source)
        }
    }

    func playCloud115OfflineTask(_ task: Cloud115OfflineTask, saveToLibrary: Bool = false) async {
        guard hasCloud115Configured else {
            showingSettings = true
            showToast("请先配置 115 Cookie")
            return
        }
        guard task.isCompleted else {
            showToast("该 115 离线任务尚未完成（\(task.statusLabel)）")
            return
        }
        do {
            guard let videoFile = try await Cloud115Service.shared.findPrimaryVideoFile(
                forTask: task,
                cookie: cloud115Cookie,
                userAgent: cloud115UserAgent
            ), !videoFile.pickCode.isEmpty else {
                showToast("未在该 115 离线任务目录中找到可播放视频文件")
                return
            }
            await playCloud115File(videoFile, saveToLibrary: saveToLibrary)
        } catch {
            showToast("打开 115 离线文件失败：\(error.localizedDescription)")
        }
    }

    func playCloud115File(_ file: Cloud115FileItem, saveToLibrary: Bool = false) async {
        guard !file.pickCode.isEmpty else {
            showToast("该 115 文件缺少 pickcode")
            return
        }
        let folderPath = cloud115FolderStack.map(\.name)
        let parsed = MediaFilenameParser.parse(file.name)
        let se = EpisodeOrderingService.extractSeasonAndEpisode(from: file.name, folderPath: folderPath)
        let inferred = EpisodeOrderingService.inferSeriesTitleAndYear(filename: file.name, folderPath: folderPath)
        let mediaId = "115-pc-\(file.pickCode)"
        let sizeTag = file.sizeBytes > 0 ? " · \(file.formattedSize)" : ""
        let source = MediaSource(
            id: "115-\(file.pickCode)",
            mediaId: mediaId,
            sourceType: .cloud115,
            displayName: "115 云端秒播 · \(parsed.resolution)\(sizeTag)",
            uri: Cloud115Service.canonicalPickCodeURI(file.pickCode),
            fileSize: file.sizeBytes,
            resolution: parsed.resolution,
            dynamicRange: parsed.dynamicRange,
            videoCodec: parsed.videoCodec,
            audioCodec: parsed.audioCodec,
            hasZhSub: parsed.hasZhSub,
            peersCount: 999,
            isAvailable: true
        )
        let media = await buildAndOptionallySave115Media(
            mediaId: mediaId,
            rawLabel: file.name,
            inferredTitle: inferred.title,
            inferredYear: inferred.releaseYear,
            seasonEpisode: se,
            parsed: parsed,
            source: source,
            saveToLibrary: saveToLibrary
        )
        showingCloud115Sheet = false
        play(media: media, source: source)
    }

    /// Adds a single 115 file into the library (with full Douban+IMDb poster & rating enrichment) without forcing immediate playback.
    func ingestCloud115FileToLibrary(_ file: Cloud115FileItem) async {
        guard !file.pickCode.isEmpty else {
            showToast("该 115 文件缺少 pickcode")
            return
        }
        let folderPath = cloud115FolderStack.map(\.name)
        let parsed = MediaFilenameParser.parse(file.name)
        let se = EpisodeOrderingService.extractSeasonAndEpisode(from: file.name, folderPath: folderPath)
        let inferred = EpisodeOrderingService.inferSeriesTitleAndYear(filename: file.name, folderPath: folderPath)
        let mediaId = "115-pc-\(file.pickCode)"
        let sizeTag = file.sizeBytes > 0 ? " · \(file.formattedSize)" : ""
        let source = MediaSource(
            id: "115-\(file.pickCode)",
            mediaId: mediaId,
            sourceType: .cloud115,
            displayName: "115 云端秒播 · \(parsed.resolution)\(sizeTag)",
            uri: Cloud115Service.canonicalPickCodeURI(file.pickCode),
            fileSize: file.sizeBytes,
            resolution: parsed.resolution,
            dynamicRange: parsed.dynamicRange,
            videoCodec: parsed.videoCodec,
            audioCodec: parsed.audioCodec,
            hasZhSub: parsed.hasZhSub,
            peersCount: 999,
            isAvailable: true
        )
        _ = await buildAndOptionallySave115Media(
            mediaId: mediaId,
            rawLabel: file.name,
            inferredTitle: inferred.title,
            inferredYear: inferred.releaseYear,
            seasonEpisode: se,
            parsed: parsed,
            source: source,
            saveToLibrary: true
        )
    }

    /// Recursively scans a 115 Cloud Drive folder (including all Season/subfolders), aggregates multi-season TV series
    /// into single show entries with full Season->Episode trees, imports standalone movies, and auto-enriches posters & ratings.
    func scanCloud115Folder(cid: String, folderName: String) {
        guard hasCloud115Configured else {
            showToast("请先配置 115 Cookie")
            return
        }
        guard !isScanning115Folder else { return }

        cloud115ScanTask?.cancel()
        cloud115ScanTask = Task {
            await performScanCloud115Folder(cid: cid, folderName: folderName)
        }
    }

    func cancelCloud115FolderScan() {
        cloud115ScanTask?.cancel()
        cloud115ScanTask = nil
        isScanning115Folder = false
        cloud115ScanStatusText = ""
        showToast("已取消 115 目录扫描")
    }

    func removeWatchedCloud115Folder(cid: String) {
        watchedCloud115Folders.removeAll { $0.cid == cid }
    }

    func refreshAllWatchedCloud115Folders() async {
        guard hasCloud115Configured else {
            showToast("请先配置 115 Cookie")
            return
        }
        guard !watchedCloud115Folders.isEmpty else {
            showToast("暂无已监听的 115 目录，请先在 115 面板扫描至少一个文件夹")
            return
        }
        guard !isScanning115Folder else { return }
        let folders = watchedCloud115Folders
        for folder in folders {
            await performScanCloud115Folder(cid: folder.cid, folderName: folder.name)
        }
    }

    private func recordWatchedCloud115Folder(cid: String, name: String) {
        let now = ISO8601DateFormatter().string(from: Date())
        let entry = WatchedCloud115Folder(cid: cid, name: name.isEmpty ? "目录 \(cid)" : name, lastScannedAt: now)
        watchedCloud115Folders.removeAll { $0.cid == cid }
        watchedCloud115Folders.insert(entry, at: 0)
    }

    private func performScanCloud115Folder(cid: String, folderName: String) async {
        guard let database else { return }
        isScanning115Folder = true
        cloud115ScanStatusText = "正在递归扫描 115 目录「\(folderName)」..."
        defer {
            isScanning115Folder = false
            cloud115ScanStatusText = ""
            cloud115ScanTask = nil
        }

        do {
            let scanned = try await Cloud115Service.shared.scanFolderVideosRecursive(
                rootCID: cid,
                rootName: folderName,
                cookie: cloud115Cookie,
                userAgent: cloud115UserAgent,
                onProgress: { [weak self] folders, videos, currentFolder in
                    Task { @MainActor [weak self] in
                        self?.cloud115ScanStatusText = "已扫描 \(folders) 个目录 · 发现 \(videos) 个视频（当前：\(currentFolder)）"
                    }
                }
            )
            guard !Task.isCancelled else { return }
            guard !scanned.isEmpty else {
                showToast("目录「\(folderName)」中未发现可播放视频文件")
                return
            }

            let grouped = Cloud115Service.groupScannedVideos(scanned)
            var tvCount = 0
            var totalEpisodeCount = 0
            var movieCount = 0
            var itemsToEnrich: [MediaItem] = []
            let palette = ["#E8A849", "#E06D35", "#D95328", "#7FA4D9", "#3DA86E", "#C97D63"]

            for entry in grouped {
                guard !Task.isCancelled else { return }
                let primaryFile = entry.primaryFile
                let parsed = MediaFilenameParser.parse(primaryFile.name)

                if entry.mediaType == .tv {
                    // Merge into an existing TV series of the same title if present
                    let existingTV = mediaItems.first {
                        $0.mediaType == .tv && $0.title.caseInsensitiveCompare(entry.title) == .orderedSame
                    }
                    let mediaId = existingTV?.id ?? "115-tv-\(abs(entry.title.lowercased().hashValue))"
                    var episodes = existingTV?.episodes ?? []

                    for ge in entry.episodes {
                        let epURI = Cloud115Service.canonicalPickCodeURI(ge.file.pickCode)
                        let epId = "\(mediaId)-s\(ge.seasonNumber)e\(ge.episodeNumber)"
                        let epTitle = URL(fileURLWithPath: ge.file.name).deletingPathExtension().lastPathComponent
                        let ep = Episode(
                            id: epId,
                            mediaId: mediaId,
                            seasonNumber: ge.seasonNumber,
                            episodeNumber: ge.episodeNumber,
                            title: epTitle,
                            sourceType: .cloud115,
                            uri: epURI,
                            fileSize: ge.file.sizeBytes
                        )
                        episodes.removeAll { $0.id == ep.id || $0.uri == epURI }
                        episodes.append(ep)
                    }
                    episodes = EpisodeOrderingService.sortEpisodes(episodes)

                    let seasonTotal = Set(episodes.map(\.seasonNumber)).count
                    let primaryURI = Cloud115Service.canonicalPickCodeURI(primaryFile.pickCode)
                    let seriesSource = MediaSource(
                        id: "115-\(primaryFile.pickCode)",
                        mediaId: mediaId,
                        sourceType: .cloud115,
                        displayName: "115 云盘剧集 · 共 \(seasonTotal) 季 \(episodes.count) 集 · \(parsed.resolution)",
                        uri: primaryURI,
                        fileSize: entry.episodes.reduce(0) { $0 + $1.file.sizeBytes },
                        resolution: parsed.resolution,
                        dynamicRange: parsed.dynamicRange,
                        videoCodec: parsed.videoCodec,
                        audioCodec: parsed.audioCodec,
                        hasZhSub: parsed.hasZhSub,
                        peersCount: episodes.count,
                        isAvailable: true
                    )

                    var tvItem: MediaItem
                    if var existing = existingTV {
                        existing.episodes = episodes
                        existing.sources.removeAll { $0.sourceType == .cloud115 && $0.displayName.hasPrefix("115 云盘剧集") }
                        existing.sources.insert(seriesSource, at: 0)
                        tvItem = existing
                    } else {
                        let idx = mediaItems.count + tvCount + movieCount + 1
                        tvItem = MediaItem(
                            id: mediaId,
                            frameCode: String(format: "%02dA", idx),
                            mediaType: .tv,
                            title: entry.title,
                            originalTitle: entry.title,
                            releaseYear: entry.releaseYear ?? Calendar.current.component(.year, from: Date()),
                            runtimeMinutes: 50,
                            overview: "来自 115 网盘目录「\(folderName)」扫描入库，共 \(seasonTotal) 季 \(episodes.count) 集。",
                            accentHex: palette[idx % palette.count],
                            matchConfidence: 76,
                            sources: [seriesSource],
                            episodes: episodes,
                            activity: UserActivity(mediaId: mediaId, isFavorite: false, watchStatus: .wanted)
                        )
                    }
                    try database.upsertMediaItem(tvItem)
                    tvCount += 1
                    totalEpisodeCount += entry.episodes.count
                    if (tvItem.posterURL?.isEmpty ?? true) || tvItem.ratings.isEmpty {
                        itemsToEnrich.append(tvItem)
                    }
                } else {
                    let uri = Cloud115Service.canonicalPickCodeURI(primaryFile.pickCode)
                    if (try? database.findMediaBySourceURI(uri)) != nil {
                        continue
                    }
                    let mediaId = "115-pc-\(primaryFile.pickCode)"
                    let idx = mediaItems.count + tvCount + movieCount + 1
                    let sizeTag = primaryFile.sizeBytes > 0 ? " · \(primaryFile.formattedSize)" : ""
                    let src = MediaSource(
                        id: "115-\(primaryFile.pickCode)",
                        mediaId: mediaId,
                        sourceType: .cloud115,
                        displayName: "115 云端秒播 · \(parsed.resolution)\(sizeTag)",
                        uri: uri,
                        fileSize: primaryFile.sizeBytes,
                        resolution: parsed.resolution,
                        dynamicRange: parsed.dynamicRange,
                        videoCodec: parsed.videoCodec,
                        audioCodec: parsed.audioCodec,
                        hasZhSub: parsed.hasZhSub,
                        peersCount: 999,
                        isAvailable: true
                    )
                    let movieItem = MediaItem(
                        id: mediaId,
                        frameCode: String(format: "%02dA", idx),
                        mediaType: .movie,
                        title: entry.title,
                        originalTitle: URL(fileURLWithPath: primaryFile.name).deletingPathExtension().lastPathComponent,
                        releaseYear: entry.releaseYear ?? Calendar.current.component(.year, from: Date()),
                        overview: "来自 115 网盘目录「\(folderName)」：\(primaryFile.name)",
                        accentHex: palette[idx % palette.count],
                        matchConfidence: 75,
                        sources: [src],
                        activity: UserActivity(mediaId: mediaId, isFavorite: false, watchStatus: .wanted)
                    )
                    try database.upsertMediaItem(movieItem)
                    movieCount += 1
                    itemsToEnrich.append(movieItem)
                }
            }

            reloadLibrary()
            if let first = itemsToEnrich.first {
                selectedMediaId = first.id
            }

            // Enrich posters, ratings, director & overview once per unique movie/series
            for (i, item) in itemsToEnrich.enumerated() {
                guard !Task.isCancelled else { break }
                cloud115ScanStatusText = "正在刮削封面与豆瓣/IMDb 评分 (\(i + 1)/\(itemsToEnrich.count))：\(item.title)"
                _ = await enrichMetadataMultiEngine(for: item, silent: true)
            }

            reloadLibrary()
            recordWatchedCloud115Folder(cid: cid, name: folderName)
            var parts: [String] = []
            if tvCount > 0 { parts.append("\(tvCount) 部剧集（共 \(totalEpisodeCount) 集）") }
            if movieCount > 0 { parts.append("\(movieCount) 部电影") }
            let summary = parts.isEmpty ? "全部内容均已存在于片库中" : "入库 " + parts.joined(separator: "、")
            showToast("115 目录「\(folderName)」扫描完成：\(summary)")
        } catch is CancellationError {
            // Cancelled cleanly
        } catch {
            showToast("扫描 115 目录失败：\(error.localizedDescription)")
        }
    }

    private func buildAndOptionallySave115Media(
        mediaId: String,
        rawLabel: String,
        inferredTitle: String? = nil,
        inferredYear: Int? = nil,
        seasonEpisode: (season: Int, episode: Int)? = nil,
        parsed: ParsedMediaFilename,
        source: MediaSource,
        saveToLibrary: Bool
    ) async -> MediaItem {
        let resolvedTitle = (inferredTitle?.isEmpty == false) ? inferredTitle! : (parsed.cleanTitle.isEmpty ? rawLabel : parsed.cleanTitle)
        let resolvedYear = inferredYear ?? parsed.releaseYear ?? Calendar.current.component(.year, from: Date())
        let isTV = seasonEpisode != nil || parsed.season != nil || parsed.episode != nil

        // If saving a TV episode and series already exists in library, merge directly as an Episode!
        if saveToLibrary, isTV,
           var existingTV = mediaItems.first(where: {
               $0.mediaType == .tv && $0.title.caseInsensitiveCompare(resolvedTitle) == .orderedSame
           }) {
            let s = seasonEpisode?.season ?? parsed.season ?? 1
            let e = seasonEpisode?.episode ?? parsed.episode ?? (existingTV.episodes.count + 1)
            let ep = Episode(
                id: "\(existingTV.id)-s\(s)e\(e)",
                mediaId: existingTV.id,
                seasonNumber: s,
                episodeNumber: e,
                title: URL(fileURLWithPath: rawLabel).deletingPathExtension().lastPathComponent,
                sourceType: .cloud115,
                uri: source.uri,
                fileSize: source.fileSize
            )
            existingTV.episodes.removeAll { $0.id == ep.id || $0.uri == ep.uri }
            existingTV.episodes.append(ep)
            existingTV.episodes = EpisodeOrderingService.sortEpisodes(existingTV.episodes)
            try? database?.upsertMediaItem(existingTV)
            if (existingTV.posterURL?.isEmpty ?? true) || existingTV.ratings.isEmpty {
                existingTV = await enrichMetadataMultiEngine(for: existingTV, silent: true)
            }
            reloadLibrary()
            selectedMediaId = existingTV.id
            showToast("已将 \(ep.codeLabel) 合并入剧集《\(existingTV.title)》")
            return existingTV
        }

        var episodes: [Episode] = []
        if isTV {
            let s = seasonEpisode?.season ?? parsed.season ?? 1
            let e = seasonEpisode?.episode ?? parsed.episode ?? 1
            episodes = [
                Episode(
                    id: "\(mediaId)-s\(s)e\(e)",
                    mediaId: mediaId,
                    seasonNumber: s,
                    episodeNumber: e,
                    title: URL(fileURLWithPath: rawLabel).deletingPathExtension().lastPathComponent,
                    sourceType: .cloud115,
                    uri: source.uri,
                    fileSize: source.fileSize
                )
            ]
        }

        var media = MediaItem(
            id: mediaId,
            frameCode: String(format: "%02dA", mediaItems.count + 1),
            mediaType: isTV ? .tv : .movie,
            title: resolvedTitle,
            originalTitle: URL(fileURLWithPath: rawLabel).deletingPathExtension().lastPathComponent,
            releaseYear: resolvedYear,
            runtimeMinutes: isTV ? 50 : 120,
            overview: "来自 115 网盘云端直链片源：\(rawLabel)",
            sources: [source],
            episodes: episodes,
            activity: UserActivity(mediaId: mediaId, isFavorite: false, watchStatus: .wanted)
        )

        if saveToLibrary {
            try? database?.upsertMediaItem(media)
            reloadLibrary()
            selectedMediaId = media.id
            media = await enrichMetadataMultiEngine(for: media, silent: false)
        }
        return media
    }

    // MARK: - Playback Execution for SourceType.cloud115

    func startCloud115Playback(media: MediaItem, source: MediaSource) async {
        isPreparingStream = true
        streamLoadErrorMessage = nil
        activeCloud115StreamURL = nil

        guard let kind = Cloud115Service.parse115Link(source.uri) else {
            isPreparingStream = false
            streamLoadingStageText = ""
            streamLoadErrorMessage = "无效的 115 播放源地址：\(source.uri)"
            return
        }

        switch kind {
        case .directStream(let directURL, let suggested):
            let headers = Cloud115Service.buildPlaybackHeaders(cookie: cloud115Cookie, userAgent: cloud115UserAgent)
            self.activeCloud115StreamURL = directURL
            self.isPreparingStream = false
            self.streamLoadingStageText = ""
            self.streamLoadErrorMessage = nil
            playerEngine.load(url: directURL, headers: headers, suggestedFilename: suggested ?? media.originalTitle)
            markWatchingIfNeeded(media)
            showToast("正在播放 115 直链：\(media.title)")

        case .pickCode(let pickCode):
            streamLoadingStageText = "正在向 115 网盘请求高清云端播放流（pickcode: \(pickCode.prefix(8))...）..."
            do {
                let resolved = try await Cloud115Service.shared.resolvePlayableStream(
                    pickCode: pickCode,
                    cookie: cloud115Cookie,
                    userAgent: cloud115UserAgent
                )
                guard !Task.isCancelled else { return }
                self.activeCloud115StreamURL = resolved.streamURL
                self.isPreparingStream = false
                self.streamLoadingStageText = ""
                self.streamLoadErrorMessage = nil
                playerEngine.load(
                    url: resolved.streamURL,
                    headers: resolved.headers,
                    suggestedFilename: resolved.fileName
                )
                markWatchingIfNeeded(media)
                showToast("115 高速起播（\(resolved.qualityLabel)）：\(resolved.fileName)")
            } catch {
                guard !Task.isCancelled else { return }
                self.isPreparingStream = false
                self.streamLoadingStageText = ""
                self.streamLoadErrorMessage = "115 播放流解析失败：\(error.localizedDescription)"
                showToast("115 起播失败：\(error.localizedDescription)")
            }

        case .shareLink:
            self.isPreparingStream = false
            self.streamLoadingStageText = ""
            open115WebLoginInBrowser()
            navigateActiveTab(to: source.uri)
        }
    }
}
