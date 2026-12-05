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
        let parsed = MediaFilenameParser.parse(file.name)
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
            parsed: parsed,
            source: source,
            saveToLibrary: saveToLibrary
        )
        showingCloud115Sheet = false
        play(media: media, source: source)
    }

    private func buildAndOptionallySave115Media(
        mediaId: String,
        rawLabel: String,
        parsed: ParsedMediaFilename,
        source: MediaSource,
        saveToLibrary: Bool
    ) async -> MediaItem {
        var media = MediaItem(
            id: mediaId,
            frameCode: "115",
            mediaType: (parsed.season != nil || parsed.episode != nil) ? .tv : .movie,
            title: parsed.cleanTitle.isEmpty ? rawLabel : parsed.cleanTitle,
            originalTitle: URL(fileURLWithPath: rawLabel).deletingPathExtension().lastPathComponent,
            releaseYear: parsed.releaseYear ?? Calendar.current.component(.year, from: Date()),
            overview: "来自 115 网盘云端直链片源：\(rawLabel)",
            sources: [source]
        )

        if saveToLibrary {
            // Best-effort zero-key IMDb enrichment for clean title
            if let first = (try? await IMDbLookupService.searchTitles(
                query: media.title,
                targetYear: parsed.releaseYear,
                preferredType: media.mediaType
            ))?.first {
                let details = await IMDbLookupService.fetchDetails(for: first)
                media.imdbId = details.imdbId
                if !details.title.isEmpty { media.title = details.title }
                if !details.originalTitle.isEmpty { media.originalTitle = details.originalTitle }
                media.releaseYear = details.releaseYear
                if !details.overview.isEmpty { media.overview = details.overview }
                if let poster = details.posterURL { media.posterURL = poster }
                if !details.director.isEmpty { media.director = details.director }
                if !details.cast.isEmpty { media.cast = details.cast }
                if details.runtimeMinutes > 0 { media.runtimeMinutes = details.runtimeMinutes }
                if let score = details.ratingScore {
                    media.ratings.append(ExternalRating(
                        mediaId: media.id,
                        source: .imdb,
                        score: score,
                        voteCount: details.ratingVotes
                    ))
                }
                media.matchConfidence = details.confidenceScore
            }
            try? database?.upsertMediaItem(media)
            reloadLibrary()
            selectedMediaId = media.id
            showToast("已将 115 云端影片入库：《\(media.title)》")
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
