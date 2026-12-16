import AppKit
import Foundation
import ZReelCore

@MainActor
extension AppState {
    // MARK: - Magnet Auto-Ingest (Parse Name -> IMDb Lookup & Enrich -> Upsert to Library)

    /// Full automated pipeline:
    /// 1) Expand bare InfoHash or validate magnet URI
    /// 2) Parse clean title, year, SxxExx & technical badges from `dn=` (or fallback label)
    /// 3) Query IMDb (`IMDbLookupService`) for official title, poster, director, cast, overview, runtime & rating
    /// 4) Cross-check offline IMDb index & optional TMDB (if key configured) + extract real poster accent color
    /// 5) Merge into existing library item (1:N multi-source) or insert new `MediaItem` into SQLite
    func ingestMagnetToLibrary(
        _ rawInput: String,
        overrideDisplayName: String? = nil,
        autoPlay: Bool = false
    ) async {
        guard database != nil else { return }
        guard let magnetURI = MediaFilenameParser.expandBareInfoHashIfNeeded(rawInput) else {
            showToast("请输入有效的 magnet:? 链接或 40 位 InfoHash")
            return
        }

        isIngestingMagnet = true
        ingestStatusMessage = "正在解析磁力链接与技术规格..."
        defer {
            isIngestingMagnet = false
            ingestStatusMessage = ""
        }

        let infoHash = MediaFilenameParser.extractInfoHash(from: magnetURI)
        var rawLabel = overrideDisplayName?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if rawLabel.isEmpty {
            rawLabel = URLComponents(string: magnetURI)?
                .queryItems?
                .first(where: { $0.name == "dn" })?
                .value?
                .removingPercentEncoding ?? ""
        }

        var probedFileSize: Int64 = 0
        var probedPrimaryIndex: Int = 0

        // If bare magnet has no `dn=` and no manual title override, resolve via dual-channel:
        // 1) Fast HTTPS DHT metadata index (< 1s, works behind system proxy / UDP firewall)
        // 2) Live Rust librqbit BEP 9 probe over ephemeral UDP DHT + public trackers
        if rawLabel.isEmpty, let infoHash {
            ingestStatusMessage = "裸磁力不含片名，正在通过 DHT 公共索引与 P2P 引擎解析种子元数据..."
            if !engineConnected {
                await bootSidecarAndStartPolling()
            }
            let liveTrackers = await DynamicTrackerService.shared.activeTrackers()
            if let resolved = await MagnetMetadataResolver.resolveBareMagnet(
                magnetURI: magnetURI,
                infoHash: infoHash,
                sidecarClient: engineConnected ? sidecarClient : nil,
                trackers: liveTrackers
            ) {
                rawLabel = resolved.displayName
                probedFileSize = resolved.fileSizeBytes
                probedPrimaryIndex = resolved.primaryFileIndex
                ingestStatusMessage = "已解析种子片名（\(resolved.sourceLabel)）：\(rawLabel)"
            }
        }

        // If bare magnet still has no name (0 peers / dead swarm / UDP blocked), save as review draft & open IMDb Rematch modal!
        if rawLabel.isEmpty {
            let shortHash = String((infoHash ?? UUID().uuidString).prefix(10))
            let draftId = "bare-\(infoHash ?? UUID().uuidString)"
            let src = MediaSource(
                id: "mag-\(infoHash ?? UUID().uuidString)",
                mediaId: draftId,
                sourceType: .magnet,
                displayName: "裸磁力 · 待探测做种",
                uri: magnetURI,
                infoHash: infoHash
            )
            let draft = MediaItem(
                id: draftId,
                frameCode: String(format: "%02dA", mediaItems.count + 1),
                title: "待识别磁力 (\(shortHash))",
                originalTitle: magnetURI,
                releaseYear: Calendar.current.component(.year, from: Date()),
                overview: "该裸磁力不含片名（&dn=），且 18 秒内未在 DHT / 公网 Tracker 探测到活跃做种节点（可能为死种/冷门种，或当前网络拦截了 UDP）。请在弹窗输入片名匹配 IMDb，或在设置中配置 P2P SOCKS5 代理。",
                matchConfidence: 0,
                sources: [src],
                activity: UserActivity(mediaId: draftId, isFavorite: false, watchStatus: .wanted)
            )
            if let db = self.database {
                try? db.upsertMediaItem(draft)
                reloadLibrary()
                selectedMediaId = draft.id
            }
            showingAddMagnetSheet = false
            rematchTargetMedia = draft
            showToast("18秒内未在 DHT/Tracker 探测到该裸磁力的做种节点，已弹出 IMDb 手动匹配")
            return
        }

        let parsed = MediaFilenameParser.parse(rawLabel)
        let preferredType: MediaType = (parsed.season != nil || parsed.episode != nil) ? .tv : .movie

        ingestStatusMessage = "正在 IMDb 检索《\(parsed.cleanTitle)》\(parsed.releaseYear.map { " (\($0))" } ?? "")..."
        var candidates = (try? await IMDbLookupService.searchTitles(
            query: parsed.cleanTitle,
            targetYear: parsed.releaseYear,
            preferredType: preferredType
        )) ?? []

        if candidates.isEmpty {
            let asciiOnly = String(parsed.cleanTitle.unicodeScalars.filter { $0.isASCII }.map(Character.init))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if asciiOnly.count >= 2 && asciiOnly != parsed.cleanTitle {
                candidates = (try? await IMDbLookupService.searchTitles(
                    query: asciiOnly,
                    targetYear: parsed.releaseYear,
                    preferredType: preferredType
                )) ?? []
            }
        }

        // If IMDb returned candidates but confidence is < 85% (ambiguous / remake / missing year),
        // surface the Top-3 poster confirmation sheet for instant 1-click user disambiguation.
        if let best = candidates.first, best.confidenceScore < 85 && candidates.count > 1 {
            showingAddMagnetSheet = false
            pendingIMDbConfirmation = PendingMagnetIMDbConfirmation(
                magnetURI: magnetURI,
                infoHash: infoHash,
                rawLabel: rawLabel,
                parsed: parsed,
                candidates: Array(candidates.prefix(3)),
                autoPlay: autoPlay,
                fileSize: probedFileSize,
                fileIndex: probedPrimaryIndex
            )
            return
        }

        await finalizeMagnetIngest(
            magnetURI: magnetURI,
            infoHash: infoHash,
            rawLabel: rawLabel,
            parsed: parsed,
            selectedCandidate: candidates.first,
            autoPlay: autoPlay,
            fileSize: probedFileSize,
            fileIndex: probedPrimaryIndex
        )
    }

    func finalizeMagnetIngest(
        magnetURI: String,
        infoHash: String?,
        rawLabel: String,
        parsed: ParsedMediaFilename,
        selectedCandidate: IMDbSearchCandidate?,
        autoPlay: Bool,
        fileSize: Int64 = 0,
        fileIndex: Int = 0
    ) async {
        guard let database else { return }

        isIngestingMagnet = true
        defer {
            isIngestingMagnet = false
            ingestStatusMessage = ""
        }

        let sourceId = "mag-\(infoHash ?? UUID().uuidString)"
        let draftMediaId = "imdb-draft-\(infoHash ?? UUID().uuidString)"

        var imdbMeta: IMDbEnrichedMetadata? = nil
        if let selectedCandidate {
            ingestStatusMessage = "正在获取 IMDb《\(selectedCandidate.title)》完整详情与海报..."
            imdbMeta = await IMDbLookupService.fetchDetails(for: selectedCandidate)
        }

        var targetItem: MediaItem
        if let meta = imdbMeta,
           let existing = try? database.findMediaByExternalIds(tmdbId: nil, imdbId: meta.imdbId) {
            targetItem = existing
        } else if let existingByURI = try? database.findMediaBySourceURI(magnetURI) {
            targetItem = existingByURI
        } else {
            let nextCode = String(format: "%02dA", mediaItems.count + 1)
            let itemId = imdbMeta.map { "imdb-\($0.imdbId)" } ?? draftMediaId
            targetItem = MediaItem(
                id: itemId,
                frameCode: nextCode,
                mediaType: imdbMeta?.mediaType ?? ((parsed.season != nil || parsed.episode != nil) ? .tv : .movie),
                title: imdbMeta?.title ?? parsed.cleanTitle,
                originalTitle: imdbMeta?.originalTitle ?? rawLabel,
                releaseYear: imdbMeta?.releaseYear ?? parsed.releaseYear ?? Calendar.current.component(.year, from: Date()),
                runtimeMinutes: imdbMeta?.runtimeMinutes ?? 120,
                director: imdbMeta?.director ?? "",
                cast: imdbMeta?.cast ?? [],
                overview: imdbMeta?.overview ?? "",
                accentHex: "#E8A849",
                posterURL: imdbMeta?.posterURL,
                imdbId: imdbMeta?.imdbId,
                matchConfidence: imdbMeta?.confidenceScore ?? 65,
                activity: UserActivity(mediaId: itemId, isFavorite: false, watchStatus: .wanted)
            )
        }

        // Apply IMDb metadata enrichment even if merged onto a draft
        if let meta = imdbMeta {
            if !meta.title.isEmpty { targetItem.title = meta.title }
            if !meta.originalTitle.isEmpty { targetItem.originalTitle = meta.originalTitle }
            targetItem.releaseYear = meta.releaseYear
            targetItem.runtimeMinutes = meta.runtimeMinutes
            if !meta.director.isEmpty { targetItem.director = meta.director }
            if !meta.cast.isEmpty { targetItem.cast = meta.cast }
            if !meta.overview.isEmpty { targetItem.overview = meta.overview }
            if let poster = meta.posterURL { targetItem.posterURL = poster }
            targetItem.imdbId = meta.imdbId
            targetItem.matchConfidence = max(targetItem.matchConfidence, meta.confidenceScore)

            if let score = meta.ratingScore, score > 0 {
                targetItem.ratings.removeAll { $0.source == .imdb }
                targetItem.ratings.append(ExternalRating(
                    mediaId: targetItem.id,
                    source: .imdb,
                    score: score,
                    voteCount: meta.ratingVotes
                ))
            } else if let offline = try? database.lookupImdbOfflineRating(imdbId: meta.imdbId) {
                targetItem.ratings.removeAll { $0.source == .imdb }
                targetItem.ratings.append(ExternalRating(
                    mediaId: targetItem.id,
                    source: .imdb,
                    score: offline.averageRating,
                    voteCount: offline.numVotes
                ))
            }
        }

        let newSource = MediaSource(
            id: sourceId,
            mediaId: targetItem.id,
            sourceType: .magnet,
            displayName: "磁力 · \(parsed.resolution)\(parsed.dynamicRange != "SDR" ? " \(parsed.dynamicRange)" : "")",
            uri: magnetURI,
            infoHash: infoHash,
            fileIndex: fileIndex,
            fileSize: fileSize,
            resolution: parsed.resolution,
            dynamicRange: parsed.dynamicRange,
            videoCodec: parsed.videoCodec,
            audioCodec: parsed.audioCodec,
            hasZhSub: parsed.hasZhSub,
            peersCount: 0
        )
        if !targetItem.sources.contains(where: { $0.uri == magnetURI || (infoHash != nil && $0.infoHash == infoHash) }) {
            targetItem.sources.insert(newSource, at: 0)
        }

        // Extract ambient accent color from poster if available
        if let poster = targetItem.posterURL {
            ingestStatusMessage = "正在缓存海报并提取暗房主色调..."
            if let hex = await PosterDiskCache.shared.dominantAccentHex(for: poster) {
                targetItem.accentHex = hex
            }
        }

        do {
            try database.upsertMediaItem(targetItem)
            reloadLibrary()
            selectedMediaId = targetItem.id
            showingAddMagnetSheet = false

            // Optional secondary enrichment via TMDB if user configured a TMDB Key
            if !tmdbAPIKey.isEmpty {
                await scrapeTMDB(for: targetItem, silent: true)
            }

            if let imdb = imdbMeta {
                let scoreText = imdb.ratingScore.map { String(format: " · IMDb %.1f", $0) } ?? ""
                showToast("已通过 IMDb 补全入库：《\(targetItem.title)》(\(targetItem.releaseYear))\(scoreText)")
            } else {
                showToast("已解析入库：《\(targetItem.title)》（IMDb 未精确命中，可在详情页纠偏）")
            }

            if autoPlay, let latest = mediaItems.first(where: { $0.id == targetItem.id }) {
                play(media: latest, source: latest.sources.first(where: { $0.uri == magnetURI }) ?? latest.sources.first)
            }
        } catch {
            showToast("磁力入库失败：\(error.localizedDescription)")
        }
    }

    /// Zero-API-key multi-engine metadata enrichment (Douban CN -> English sub_title + IMDb HD poster/rating + Offline IMDb + optional TMDB).
    /// Handles Chinese titles (e.g. `权力的游戏`, `奥本海默`), English titles, and hybrid CN+EN filenames reliably.
    @discardableResult
    func enrichMetadataMultiEngine(
        for item: MediaItem,
        silent: Bool = false,
        forceResetExistingMatch: Bool = false
    ) async -> MediaItem {
        guard let database else { return item }
        var updated = item
        if forceResetExistingMatch {
            updated.imdbId = nil
            updated.doubanId = nil
            updated.tmdbId = nil
            updated.posterURL = nil
            updated.backdropURL = nil
            updated.director = ""
            updated.cast = []
            updated.ratings = []
            if !updated.overview.hasPrefix("来自 115") && !updated.overview.hasPrefix("本地目录") {
                updated.overview = ""
            }
            updated.matchConfidence = 60
        }

        let hasCJK = Self.containsCJK(updated.title)
        let currentYear = Calendar.current.component(.year, from: Date())
        let targetYear: Int? = (updated.releaseYear >= 1900 && updated.releaseYear < currentYear) ? updated.releaseYear : nil
        var matchedAny = false

        // 1. Douban zero-key lookup (always run for CJK titles or when missing Douban rating/ID)
        var englishHint: String? = nil
        if hasCJK || updated.doubanId == nil || updated.doubanRating == nil {
            var doubanQueries: [String] = [updated.title]
            if hasCJK {
                let cjkOnly = Self.extractCJKTitlePrefix(from: updated.title)
                if !cjkOnly.isEmpty && cjkOnly != updated.title {
                    doubanQueries.append(cjkOnly)
                }
            }
            var douban: DoubanEnrichedMetadata? = nil
            for q in doubanQueries {
                if let found = await DoubanSyncService.shared.lookupPublicEnrichment(
                    query: q,
                    targetYear: targetYear,
                    preferredType: updated.mediaType
                ) {
                    douban = found
                    break
                }
            }
            if let douban {
                matchedAny = true
                updated.doubanId = douban.doubanId
                if !douban.title.isEmpty && (hasCJK || updated.title.isEmpty) {
                    updated.title = douban.title
                }
                if !douban.subTitle.isEmpty {
                    englishHint = douban.subTitle
                    if updated.originalTitle.isEmpty || updated.originalTitle == item.title || updated.originalTitle.contains(".") || forceResetExistingMatch {
                        updated.originalTitle = douban.subTitle
                    }
                }
                if let y = douban.releaseYear, y >= 1900 {
                    updated.releaseYear = y
                }
                if let dbPoster = douban.posterURL, (updated.posterURL == nil || updated.posterURL?.isEmpty == true) {
                    updated.posterURL = dbPoster
                }
                if let dbImdb = douban.imdbId, updated.imdbId == nil {
                    updated.imdbId = dbImdb
                }
                if !douban.director.isEmpty && updated.director.isEmpty {
                    updated.director = douban.director
                }
                if !douban.cast.isEmpty && updated.cast.isEmpty {
                    updated.cast = douban.cast
                }
                if !douban.overview.isEmpty && (updated.overview.isEmpty || updated.overview.hasPrefix("来自 115") || updated.overview.hasPrefix("本地目录")) {
                    updated.overview = douban.overview
                }
                if let dbScore = douban.score, dbScore > 0 {
                    updated.ratings.removeAll { $0.source == .douban }
                    updated.ratings.append(ExternalRating(
                        mediaId: updated.id,
                        source: .douban,
                        score: dbScore,
                        voteCount: douban.voteCount
                    ))
                }
                updated.matchConfidence = max(updated.matchConfidence, 90)
            }
        }

        // 2. IMDb zero-key enrichment (by exact IMDb ID from Douban, or English sub_title, or clean English title)
        var imdbMeta: IMDbEnrichedMetadata? = nil
        if let knownImdbId = updated.imdbId, knownImdbId.hasPrefix("tt") {
            imdbMeta = await IMDbLookupService.fetchDetailsById(
                knownImdbId,
                fallbackTitle: updated.title,
                preferredType: updated.mediaType
            )
        }
        if imdbMeta == nil {
            var queries: [String] = []
            if let en = englishHint, !en.isEmpty { queries.append(en) }
            let asciiFromTitle = Self.extractASCIIWords(from: updated.title)
            if asciiFromTitle.count >= 3 && !queries.contains(asciiFromTitle) { queries.append(asciiFromTitle) }
            let asciiFromOriginal = Self.extractASCIIWords(from: updated.originalTitle)
            if asciiFromOriginal.count >= 3 && !queries.contains(asciiFromOriginal) { queries.append(asciiFromOriginal) }
            if !hasCJK && !queries.contains(updated.title) { queries.append(updated.title) }

            for q in queries {
                let parsed = ParsedMediaFilename(
                    cleanTitle: q,
                    releaseYear: targetYear,
                    season: updated.mediaType == .tv ? 1 : nil
                )
                if let resolved = try? await IMDbLookupService.resolveFromParsedFilename(parsed, minConfidence: 58) {
                    imdbMeta = resolved
                    break
                }
            }
        }

        if let meta = imdbMeta {
            matchedAny = true
            updated.imdbId = meta.imdbId
            // Preserve Chinese display title if we already have one; fill originalTitle with official English title
            if !Self.containsCJK(updated.title) && !meta.title.isEmpty {
                updated.title = meta.title
            }
            if !meta.originalTitle.isEmpty {
                updated.originalTitle = meta.originalTitle
            }
            if meta.releaseYear >= 1900 {
                updated.releaseYear = meta.releaseYear
            }
            if meta.runtimeMinutes > 0 {
                updated.runtimeMinutes = meta.runtimeMinutes
            }
            if !meta.director.isEmpty && updated.director.isEmpty {
                updated.director = meta.director
            }
            if !meta.cast.isEmpty && updated.cast.isEmpty {
                updated.cast = meta.cast
            }
            if !meta.overview.isEmpty && (updated.overview.isEmpty || updated.overview.hasPrefix("来自 115") || updated.overview.hasPrefix("本地目录")) {
                updated.overview = meta.overview
            }
            // Prefer IMDb Amazon CDN poster when missing or when Douban poster wasn't set
            if let imdbPoster = meta.posterURL, !imdbPoster.isEmpty {
                if updated.posterURL == nil || updated.posterURL?.isEmpty == true {
                    updated.posterURL = imdbPoster
                }
            }
            updated.matchConfidence = max(updated.matchConfidence, meta.confidenceScore)

            if let score = meta.ratingScore, score > 0 {
                updated.ratings.removeAll { $0.source == .imdb }
                updated.ratings.append(ExternalRating(
                    mediaId: updated.id,
                    source: .imdb,
                    score: score,
                    voteCount: meta.ratingVotes
                ))
            } else if let offline = try? database.lookupImdbOfflineRating(imdbId: meta.imdbId) {
                updated.ratings.removeAll { $0.source == .imdb }
                updated.ratings.append(ExternalRating(
                    mediaId: updated.id,
                    source: .imdb,
                    score: offline.averageRating,
                    voteCount: offline.numVotes
                ))
            }
        }

        // 3. Extract darkroom ambient glow accent color from poster
        if let poster = updated.posterURL, !poster.isEmpty {
            if let hex = await PosterDiskCache.shared.dominantAccentHex(for: poster) {
                updated.accentHex = hex
            }
        }

        try? database.upsertMediaItem(updated)
        reloadLibrary()

        // 4. Optional TMDB Chinese enrichment if user configured TMDB API Key
        if !tmdbAPIKey.isEmpty {
            await scrapeTMDB(for: updated, silent: true)
            if let latest = mediaItems.first(where: { $0.id == updated.id }) {
                updated = latest
            }
        }

        if !silent {
            if matchedAny {
                let scoreBits = [
                    updated.imdbRating.map { String(format: "IMDb %.1f", $0.score) },
                    updated.doubanRating.map { String(format: "豆瓣 %.1f", $0.score) }
                ].compactMap { $0 }.joined(separator: " · ")
                showToast("已补全《\(updated.title)》封面与信息\(scoreBits.isEmpty ? "" : "（\(scoreBits)）")")
            } else {
                showToast("暂未自动命中《\(item.title)》，可点击「评分与纠偏 → 手动纠偏」搜索绑定")
            }
        }
        return updated
    }

    /// Zero-API-key IMDb + Douban enrichment for any existing item in the library.
    func enrichWithIMDb(for item: MediaItem) async {
        isScrapingTMDB = true
        defer { isScrapingTMDB = false }
        _ = await enrichMetadataMultiEngine(for: item, silent: false)
    }

    /// Batch backfills missing posters & ratings for all library items (especially previously imported 115/local videos).
    func backfillMissingMetadataForLibrary() async {
        let targets = mediaItems.filter { ($0.posterURL?.isEmpty ?? true) || $0.ratings.isEmpty }
        guard !targets.isEmpty else {
            showToast("当前片库全部影片均已有封面与评分")
            return
        }
        isScrapingTMDB = true
        defer { isScrapingTMDB = false }
        var enrichedCount = 0
        for (idx, item) in targets.enumerated() {
            showToast("正在补全封面与评分 (\(idx + 1)/\(targets.count))：\(item.title)")
            let res = await enrichMetadataMultiEngine(for: item, silent: true)
            if (res.posterURL?.isEmpty == false) || !res.ratings.isEmpty {
                enrichedCount += 1
            }
        }
        showToast("批量补全完成：成功更新 \(enrichedCount)/\(targets.count) 部影片的封面与评分")
    }

    /// Removes tiny ad/promo/bonus/trailer clips (< 150MB or ad/特典 keywords),
    /// repairs dirty/split episode titles (e.g. `不死法医 第一季第01集`, `帝王计划...第一季01集`, `阳光电影dygod.org.初吻`),
    /// and merges duplicate items sharing the same IMDb ID, Douban ID, or normalized clean title into a single 1:N MediaItem.
    @discardableResult
    func deduplicateAndCleanLibrary(removeSmallAds: Bool = true, silent: Bool = false) -> (removedAds: Int, mergedDuplicates: Int) {
        guard let database else { return (0, 0) }
        var removedAds = 0
        var mergedDuplicates = 0
        var repairedTitles = 0

        let currentItems = (try? database.fetchAllMedia()) ?? mediaItems

        // 1. Remove standalone tiny ad/promo/bonus clips & clean dirty titles / split TV episodes
        var kept: [MediaItem] = []
        for rawItem in currentItems {
            var item = rawItem
            if removeSmallAds && item.mediaType == .movie && item.episodes.isEmpty && !item.sources.isEmpty {
                let allLookLikeAdsOrTiny = item.sources.allSatisfy { src in
                    guard src.sourceType == .cloud115 || src.sourceType == .localFile else { return false }
                    let candidates = [item.title, item.originalTitle, src.displayName, item.overview]
                    if candidates.contains(where: { Cloud115Service.isJunkOrAdVideo(fileName: $0, sizeBytes: 0, isEpisode: false) }) {
                        return true
                    }
                    return Cloud115Service.isJunkOrAdVideo(
                        fileName: item.originalTitle.isEmpty ? src.displayName : item.originalTitle,
                        sizeBytes: src.fileSize,
                        isEpisode: false
                    )
                }
                if allLookLikeAdsOrTiny {
                    try? database.deleteMediaItem(id: item.id)
                    removedAds += 1
                    continue
                }
            }

            // Repair dirty titles & promote misclassified single-episode movies (e.g. `帝王计划...第一季01集` or `不死法医 第一季第01集`)
            let sampleFilename: String = {
                if let firstEp = item.episodes.first, !firstEp.title.isEmpty { return firstEp.title }
                if item.overview.hasPrefix("来自 115 网盘目录") || item.overview.hasPrefix("本地目录扫描入库：") {
                    if let colon = item.overview.lastIndex(of: "：") {
                        return String(item.overview[item.overview.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                return item.originalTitle.isEmpty ? item.title : item.originalTitle
            }()

            let parsedFromTitle = MediaFilenameParser.parse(item.title)
            let seFromSample = EpisodeOrderingService.extractSeasonAndEpisode(from: sampleFilename)
                ?? EpisodeOrderingService.extractSeasonAndEpisode(from: item.title)

            // Promote misclassified single-source movie that is actually a TV episode (e.g. `帝王计划：怪兽遗产第一季01集`)
            if item.mediaType == .movie && item.episodes.isEmpty && item.sources.count == 1,
               let se = seFromSample,
               let primarySrc = item.sources.first {
                item.mediaType = .tv
                item.episodes = [
                    Episode(
                        id: "\(item.id)-s\(se.season)e\(se.episode)",
                        mediaId: item.id,
                        seasonNumber: se.season,
                        episodeNumber: se.episode,
                        title: URL(fileURLWithPath: sampleFilename).deletingPathExtension().lastPathComponent,
                        sourceType: primarySrc.sourceType,
                        uri: primarySrc.uri,
                        fileSize: primarySrc.fileSize
                    )
                ]
                repairedTitles += 1
            }

            // If item.title still contains dirty episode/site/tech suffixes, clean it and clear corrupted auto-matched IDs
            let cleanedTitle = parsedFromTitle.cleanTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanedTitle.isEmpty && cleanedTitle != item.title && cleanedTitle.count < item.title.count {
                let hadDirtyTag = item.title.contains("第") && (item.title.contains("季") || item.title.contains("集"))
                    || item.title.contains("阳光电影")
                    || item.title.contains("电影天堂")
                    || item.title.contains("梦幻天堂")
                    || item.title.contains("S0")
                    || item.title.contains("E0")
                    || item.title.contains("H265")
                    || item.title.contains("HD1280")
                    || item.title.contains("BD")
                    || item.title.contains("全") && item.title.contains("季")
                    || item.title.contains("[")
                if hadDirtyTag {
                    item.title = cleanedTitle
                    if let y = parsedFromTitle.releaseYear, y >= 1920 {
                        item.releaseYear = y
                    }
                    // Clear likely-corrupted auto-match when dirty title was the reason IMDb matched garbage (e.g. "01" -> "12:01")
                    if item.matchConfidence < 100 {
                        item.imdbId = nil
                        item.doubanId = nil
                        item.posterURL = nil
                        item.backdropURL = nil
                        item.ratings = []
                        item.matchConfidence = 60
                    }
                    try? database.upsertMediaItem(item)
                    repairedTitles += 1
                }
            }

            kept.append(item)
        }

        // 2. Group & merge duplicates by IMDb ID -> Douban ID -> (mediaType + normalized title)
        var groups: [[MediaItem]] = []
        for item in kept {
            let normTitle = item.title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if let gIdx = groups.firstIndex(where: { group in
                group.contains { other in
                    if let i1 = item.imdbId, !i1.isEmpty, i1 == other.imdbId { return true }
                    if let d1 = item.doubanId, !d1.isEmpty, d1 == other.doubanId { return true }
                    if item.mediaType == other.mediaType,
                       !normTitle.isEmpty,
                       other.title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) == normTitle {
                        if item.mediaType == .tv { return true }
                        return abs(item.releaseYear - other.releaseYear) <= 1
                    }
                    return false
                }
            }) {
                groups[gIdx].append(item)
            } else {
                groups.append([item])
            }
        }

        for group in groups where group.count > 1 {
            // Choose richest item as canonical keeper
            let ranked = group.sorted { a, b in
                let scoreA = (a.posterURL?.isEmpty == false ? 4 : 0) + a.ratings.count * 3 + a.episodes.count * 2 + a.sources.count
                let scoreB = (b.posterURL?.isEmpty == false ? 4 : 0) + b.ratings.count * 3 + b.episodes.count * 2 + b.sources.count
                if scoreA != scoreB { return scoreA > scoreB }
                return (a.sources.map(\.fileSize).max() ?? 0) > (b.sources.map(\.fileSize).max() ?? 0)
            }
            var keeper = ranked[0]
            for dup in ranked.dropFirst() {
                if keeper.posterURL?.isEmpty ?? true, let p = dup.posterURL { keeper.posterURL = p }
                if keeper.backdropURL?.isEmpty ?? true, let b = dup.backdropURL { keeper.backdropURL = b }
                if keeper.imdbId == nil { keeper.imdbId = dup.imdbId }
                if keeper.doubanId == nil { keeper.doubanId = dup.doubanId }
                if keeper.director.isEmpty { keeper.director = dup.director }
                if keeper.cast.isEmpty { keeper.cast = dup.cast }
                if keeper.overview.isEmpty || keeper.overview.hasPrefix("来自 115") {
                    if !dup.overview.isEmpty && !dup.overview.hasPrefix("来自 115") {
                        keeper.overview = dup.overview
                    }
                }
                for r in dup.ratings where !keeper.ratings.contains(where: { $0.source == r.source }) {
                    keeper.ratings.append(ExternalRating(mediaId: keeper.id, source: r.source, score: r.score, voteCount: r.voteCount))
                }
                for s in dup.sources where !keeper.sources.contains(where: { $0.uri == s.uri }) {
                    var reparented = s
                    reparented.mediaId = keeper.id
                    keeper.sources.append(reparented)
                }
                for ep in dup.episodes where !keeper.episodes.contains(where: { $0.uri == ep.uri || ($0.seasonNumber == ep.seasonNumber && $0.episodeNumber == ep.episodeNumber) }) {
                    keeper.episodes.append(Episode(
                        id: "\(keeper.id)-s\(ep.seasonNumber)e\(ep.episodeNumber)",
                        mediaId: keeper.id,
                        seasonNumber: ep.seasonNumber,
                        episodeNumber: ep.episodeNumber,
                        title: ep.title,
                        sourceType: ep.sourceType,
                        uri: ep.uri,
                        infoHash: ep.infoHash,
                        fileIndex: ep.fileIndex,
                        fileSize: ep.fileSize
                    ))
                }
                keeper.episodes = EpisodeOrderingService.sortEpisodes(keeper.episodes)
                try? database.deleteMediaItem(id: dup.id)
                mergedDuplicates += 1
            }
            try? database.upsertMediaItem(keeper)
        }

        if removedAds > 0 || mergedDuplicates > 0 || repairedTitles > 0 {
            reloadLibrary()
        }
        if !silent {
            if removedAds == 0 && mergedDuplicates == 0 && repairedTitles == 0 {
                showToast("片库非常干净，未发现广告小视频、脏片名或重复影片")
            } else {
                var msgs: [String] = []
                if removedAds > 0 { msgs.append("清理 \(removedAds) 个广告/特典") }
                if repairedTitles > 0 { msgs.append("修复 \(repairedTitles) 条脏片名/剧集") }
                if mergedDuplicates > 0 { msgs.append("合并 \(mergedDuplicates) 条重复影片") }
                showToast("片库整理完成：" + msgs.joined(separator: "，"))
            }
        }
        return (removedAds, mergedDuplicates)
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { s in
            (0x4E00...0x9FFF).contains(s.value) || (0x3400...0x4DBF).contains(s.value)
        }
    }

    private static func extractCJKTitlePrefix(from text: String) -> String {
        // For hybrid titles like "绝命毒师 Breaking Bad" or "邪恶力量 Supernatural", extract leading Chinese title for Douban
        if let regex = try? NSRegularExpression(pattern: #"^([\p{Han}0-9：:·！!？?、\s]+)"#),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let r = Range(match.range(at: 1), in: text) {
            let prefix = String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            if prefix.count >= 2 && containsCJK(prefix) {
                return prefix
            }
        }
        return text
    }

    private static func extractASCIIWords(from text: String) -> String {
        let parsed = MediaFilenameParser.parse(text).cleanTitle
        return IMDbLookupService.extractMeaningfulEnglishQuery(from: parsed)
    }

    func deleteMediaItem(_ item: MediaItem) {
        guard let database else { return }
        do {
            try database.deleteMediaItem(id: item.id)
            if selectedMediaId == item.id { selectedMediaId = nil }
            reloadLibrary()
            showToast("已从内容库移除《\(item.title)》")
        } catch {
            showToast("移除失败：\(error.localizedDescription)")
        }
    }

    func clearEntireLibrary() {
        guard let database else { return }
        for item in mediaItems {
            try? database.deleteMediaItem(id: item.id)
        }
        selectedMediaId = nil
        reloadLibrary()
        showToast("已清空本地内容库")
    }

    // MARK: - User Activity & Progress

    func toggleFavorite(for item: MediaItem) {
        guard let idx = mediaItems.firstIndex(where: { $0.id == item.id }) else { return }
        mediaItems[idx].activity.isFavorite.toggle()
        persistActivityLogged(mediaItems[idx].activity)
        showToast(mediaItems[idx].activity.isFavorite ? "已收藏《\(item.title)》" : "已取消收藏")
    }

    func setRating(_ rating: Int, for item: MediaItem) {
        guard let idx = mediaItems.firstIndex(where: { $0.id == item.id }) else { return }
        mediaItems[idx].activity.userRating = rating
        persistActivityLogged(mediaItems[idx].activity)
        showToast("已为《\(item.title)》评为 \(rating) 星")
    }

    func setWatchStatus(_ status: WatchStatus, for item: MediaItem) {
        guard let idx = mediaItems.firstIndex(where: { $0.id == item.id }) else { return }
        mediaItems[idx].activity.watchStatus = status
        persistActivityLogged(mediaItems[idx].activity)
        showToast("《\(item.title)》已标记为：\(status.displayName)")
    }

    func saveNotes(_ notes: String, for item: MediaItem) {
        guard let idx = mediaItems.firstIndex(where: { $0.id == item.id }) else { return }
        mediaItems[idx].activity.notes = notes
        persistActivityLogged(mediaItems[idx].activity)
        editingNotesMedia = nil
        showToast("已保存《\(item.title)》个人影评笔记")
    }

    func createCollection(name: String, description: String = "") {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let database else { return }
        let col = MediaCollection(name: trimmed, description: description)
        do {
            try database.upsertCollection(col)
            reloadLibrary()
            showToast("已创建自定义片单：\(trimmed)")
        } catch {
            showToast("创建片单失败：\(error.localizedDescription)")
        }
    }

    func createSmartCollection(name: String, description: String = "", rule: SmartCollectionRule) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let database else { return }
        let col = MediaCollection(
            name: trimmed,
            description: description,
            isSmart: true,
            smartRuleJSON: rule.encodedJSON()
        )
        do {
            try database.upsertCollection(col)
            reloadLibrary()
            selectedCollectionId = col.id
            showToast("已创建动态智能片单：\(trimmed)")
        } catch {
            showToast("创建智能片单失败：\(error.localizedDescription)")
        }
    }

    func toggleMedia(_ media: MediaItem, inCollection collection: MediaCollection) {
        guard let database else { return }
        do {
            if collection.mediaIds.contains(media.id) {
                try database.removeMedia(media.id, fromCollection: collection.id)
                showToast("已从「\(collection.name)」移除《\(media.title)》")
            } else {
                try database.addMedia(media.id, toCollection: collection.id)
                showToast("已加入片单「\(collection.name)」：《\(media.title)》")
            }
            reloadLibrary()
        } catch {
            showToast("更新片单失败：\(error.localizedDescription)")
        }
    }

    func deleteCollection(_ collection: MediaCollection) {
        guard let database else { return }
        do {
            try database.deleteCollection(id: collection.id)
            if selectedCollectionId == collection.id { selectedCollectionId = nil }
            reloadLibrary()
            showToast("已删除片单：\(collection.name)")
        } catch {
            showToast("删除片单失败：\(error.localizedDescription)")
        }
    }

    func searchOmniTMDB() async {
        let q = omniQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2, !tmdbAPIKey.isEmpty else {
            omniTMDBResults = []
            return
        }
        let client = TMDBClient(apiKey: tmdbAPIKey)
        if let results = try? await client.searchMulti(query: q) {
            omniTMDBResults = Array(results.prefix(4))
        }
    }

    func markWatchingIfNeeded(_ media: MediaItem) {
        guard let idx = mediaItems.firstIndex(where: { $0.id == media.id }) else { return }
        if mediaItems[idx].activity.watchStatus == .none || mediaItems[idx].activity.watchStatus == .wanted {
            mediaItems[idx].activity.watchStatus = .watching
            persistActivityLogged(mediaItems[idx].activity)
        }
    }

    func persistPlaybackProgress(currentTime: Double, duration: Double) {
        guard let playing = activePlayingMedia,
              let idx = mediaItems.firstIndex(where: { $0.id == playing.id }) else { return }
        lastSavedProgressTime = currentTime
        mediaItems[idx].activity.progressSeconds = currentTime
        if duration > 0 {
            mediaItems[idx].activity.durationSeconds = duration
            if currentTime / duration >= 0.92 {
                mediaItems[idx].activity.watchStatus = .watched
            }
        }
        persistActivityLogged(mediaItems[idx].activity)

        if let src = activePlayingSource {
            let selectedAudio = playerSnapshot.audioTracks.first(where: \.isSelected)?.id
            let selectedSub = playerSnapshot.subtitleTracks.first(where: \.isSelected)?.id
            let sp = SourcePlaybackProgress(
                sourceId: src.id,
                mediaId: playing.id,
                positionSeconds: currentTime,
                durationSeconds: duration,
                audioTrackId: selectedAudio,
                subtitleTrackId: selectedSub
            )
            try? database?.upsertSourceProgress(sp, episodeCode: activeEpisode?.codeLabel)
            if let history = try? database?.fetchWatchHistory(limit: 40) {
                self.watchHistory = history
            }
        }
    }

    private func persistActivityLogged(_ activity: UserActivity) {
        do {
            try database?.updateActivity(activity)
        } catch {
            ZReelLogger.database.error("updateActivity failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Local Directory Scanner

    func pickAndScanLocalDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "选择本地电影或剧集文件夹"
        if panel.runModal() == .OK, let dirURL = panel.url {
            scanLocalDirectory(dirURL)
        }
    }

    func pickPermanentSaveDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.title = "选择「流式预览转永久保存」目标目录"
        if panel.runModal() == .OK, let dirURL = panel.url {
            permanentSaveDir = dirURL.path
            showToast("永久保存目录已更新：\(dirURL.path)")
        }
    }

    func scanLocalDirectory(_ dirURL: URL) {
        guard let database else { return }
        do {
            let report = try LocalDirectoryScanner.scan(directory: dirURL, into: database)
            reloadLibrary()
            if let firstNew = report.newlyImportedMediaIds.first {
                selectedMediaId = firstNew
            }
            showToast("扫描完成：发现 \(report.scannedFiles) 部视频，新增入库 \(report.importedItems) 部")

            if !tmdbAPIKey.isEmpty && !report.newlyImportedMediaIds.isEmpty {
                Task {
                    for id in report.newlyImportedMediaIds {
                        if let item = mediaItems.first(where: { $0.id == id }) {
                            await scrapeTMDB(for: item, silent: true)
                        }
                    }
                    showToast("TMDB 元数据与离线 IMDb 评分已自动补全")
                }
            }
        } catch {
            showToast("目录扫描失败：\(error.localizedDescription)")
        }
    }

    // MARK: - TMDB / IMDb Offline / OMDb / Douban Sync & Rematch

    func scrapeTMDB(for item: MediaItem, silent: Bool = false) async {
        guard let database else { return }
        let client = TMDBClient(apiKey: tmdbAPIKey)
        guard client.isConfigured else {
            if !silent {
                showingSettings = true
                showToast("请先在设置中填写免费的 TMDB API Key")
            }
            return
        }

        isScrapingTMDB = true
        defer { isScrapingTMDB = false }

        do {
            let parsed = ParsedMediaFilename(
                cleanTitle: item.title,
                releaseYear: item.releaseYear,
                season: item.mediaType == .tv ? 1 : nil
            )
            guard let meta = try await client.scrapeMetadata(for: parsed) else {
                if !silent { showToast("TMDB 未找到《\(item.title)》匹配结果，可进入待确认收件箱手动绑定") }
                return
            }

            var updated = item
            updated.title = meta.title
            updated.originalTitle = meta.originalTitle
            updated.releaseYear = meta.releaseYear
            updated.runtimeMinutes = meta.runtimeMinutes
            if !meta.director.isEmpty { updated.director = meta.director }
            if !meta.cast.isEmpty { updated.cast = meta.cast }
            if !meta.overview.isEmpty { updated.overview = meta.overview }
            updated.posterURL = meta.posterURL
            updated.backdropURL = meta.backdropURL
            if let poster = meta.posterURL,
               let extractedAccent = await PosterDiskCache.shared.dominantAccentHex(for: poster) {
                updated.accentHex = extractedAccent
            }
            updated.tmdbId = meta.tmdbId
            updated.imdbId = meta.imdbId ?? item.imdbId
            updated.matchConfidence = meta.confidenceScore

            var ratings = updated.ratings
            if meta.tmdbScore > 0 {
                ratings.removeAll { $0.source == .tmdb }
                ratings.append(ExternalRating(mediaId: updated.id, source: .tmdb, score: meta.tmdbScore, voteCount: meta.tmdbVotes))
            }
            if let imdbId = updated.imdbId, let offline = try? database.lookupImdbOfflineRating(imdbId: imdbId) {
                ratings.removeAll { $0.source == .imdb }
                ratings.append(ExternalRating(mediaId: updated.id, source: .imdb, score: offline.averageRating, voteCount: offline.numVotes))
            }
            updated.ratings = ratings

            try database.upsertMediaItem(updated)
            reloadLibrary()
            if !silent {
                showToast("TMDB 刮削成功：《\(updated.title)》（置信度 \(meta.confidenceScore)%）")
            }
        } catch {
            if !silent { showToast("TMDB 刮削失败：\(error.localizedDescription)") }
        }
    }

    func syncIMDbOfflineDataset() async {
        guard let database, !isSyncingIMDb else { return }
        isSyncingIMDb = true
        imdbSyncProgressRows = 0
        showToast("正在拉取 IMDb 官方公开数据集 title.ratings.tsv.gz...")

        do {
            let report = try await IMDbOfflineRatingsService.downloadAndSync(into: database) { [weak self] rows in
                Task { @MainActor [weak self] in
                    self?.imdbSyncProgressRows = rows
                }
            }
            self.imdbOfflineCount = (try? database.imdbOfflineRatingsCount()) ?? report.importedRecords
            reloadLibrary()
            showToast("IMDb 离线库同步完成：索引 \(report.importedRecords) 条，刷新片库 \(report.updatedLibraryItems) 部")
        } catch {
            showToast("IMDb 离线评分同步失败：\(error.localizedDescription)")
        }
        isSyncingIMDb = false
    }

    func handleDoubanBrowserPayload(_ jsonString: String) {
        guard let database, let data = jsonString.data(using: .utf8) else { return }
        do {
            let items = try JSONDecoder().decode([DoubanBrowserSyncItem].self, from: data)
            guard !items.isEmpty else {
                showToast("当前豆瓣页面未检测到可同步的条目或片单，请打开具体影片页或「我看过/我想看」页")
                return
            }
            let summary = try DoubanSyncService.mergeSyncedItems(items, into: database)
            reloadLibrary()
            showToast("豆瓣协同同步完成：匹配 \(summary.matchedExisting) 部，新增 \(summary.createdNew) 部，更新评分 \(summary.updatedRatings) 条")
        } catch {
            showToast("解析豆瓣页面数据失败：\(error.localizedDescription)")
        }
    }

    func syncDoubanPublic(for item: MediaItem) async {
        guard let database else { return }
        do {
            guard let found = try await DoubanSyncService.shared.lookupPublicSummary(query: item.imdbId ?? item.title) else {
                showToast("豆瓣公开通道未匹配到《\(item.title)》")
                return
            }
            let summary = try DoubanSyncService.mergeSyncedItems([found], into: database)
            reloadLibrary()
            showToast("已关联豆瓣条目 ID \(found.doubanId)（匹配 \(summary.matchedExisting)）")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    func syncOMDbRatings(for item: MediaItem) async {
        guard let database else { return }
        guard let imdbId = item.imdbId, !imdbId.isEmpty else {
            showToast("请先通过 TMDB 刮削获取 imdb_id 再同步烂番茄/Metascore")
            return
        }
        let client = OMDbClient(apiKey: omdbAPIKey)
        guard client.isConfigured else {
            showingSettings = true
            showToast("请先在暗房设置中填写免费 OMDb API Key")
            return
        }
        do {
            let bundle = try await client.fetchRatings(imdbId: imdbId)
            var updated = item
            if let rt = bundle.rottenTomatoesPercent {
                updated.ratings.removeAll { $0.source == .rottenTomatoes }
                updated.ratings.append(ExternalRating(mediaId: item.id, source: .rottenTomatoes, score: rt, voteCount: 0))
            }
            if let meta = bundle.metascore {
                updated.ratings.removeAll { $0.source == .metacritic }
                updated.ratings.append(ExternalRating(mediaId: item.id, source: .metacritic, score: meta, voteCount: 0))
            }
            try database.upsertMediaItem(updated)
            reloadLibrary()
            showToast("已更新《\(item.title)》烂番茄与 Metascore 评分")
        } catch {
            showToast("OMDb 同步失败：\(error.localizedDescription)")
        }
    }

    func pickAndImportRatingsCSV() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.title = "导入豆瓣或 IMDb 导出的 CSV 片单文件"
        if panel.runModal() == .OK, let url = panel.url, let database {
            do {
                let raw = try String(contentsOf: url, encoding: .utf8)
                let summary = try DoubanSyncService.importRatingsCSV(raw, into: database)
                reloadLibrary()
                showToast("CSV 导入完成：匹配 \(summary.matchedExisting) 部，新增 \(summary.createdNew) 部，写入评分 \(summary.updatedRatings) 条")
            } catch {
                showToast("CSV 导入失败：\(error.localizedDescription)")
            }
        }
    }

    /// Applies a chosen Douban candidate, fetches full Douban subject details, and cross-enriches IMDb HD poster/rating.
    func applyDoubanCandidateRematch(for item: MediaItem, candidate: DoubanEnrichedMetadata) async {
        guard let database else { return }
        isScrapingTMDB = true
        defer { isScrapingTMDB = false }

        let detailed = await DoubanSyncService.shared.fetchSubjectDetails(for: candidate)
        var updated = item
        updated.doubanId = detailed.doubanId
        updated.mediaType = item.episodes.isEmpty ? detailed.mediaType : .tv
        if !detailed.title.isEmpty { updated.title = detailed.title }
        if !detailed.subTitle.isEmpty { updated.originalTitle = detailed.subTitle }
        if let y = detailed.releaseYear, y >= 1900 { updated.releaseYear = y }
        if let poster = detailed.posterURL, !poster.isEmpty { updated.posterURL = poster }
        updated.backdropURL = nil
        if let dbImdb = detailed.imdbId { updated.imdbId = dbImdb } else { updated.imdbId = nil }
        if !detailed.director.isEmpty { updated.director = detailed.director }
        if !detailed.cast.isEmpty { updated.cast = detailed.cast }
        if !detailed.overview.isEmpty { updated.overview = detailed.overview }
        updated.ratings = []
        if let dbScore = detailed.score, dbScore > 0 {
            updated.ratings.append(ExternalRating(
                mediaId: updated.id,
                source: .douban,
                score: dbScore,
                voteCount: detailed.voteCount
            ))
        }
        updated.matchConfidence = 100

        // Cross-enrich IMDb details & HD poster via discovered IMDb ID or English subTitle
        var imdbMeta: IMDbEnrichedMetadata? = nil
        if let tt = updated.imdbId, tt.hasPrefix("tt") {
            imdbMeta = await IMDbLookupService.fetchDetailsById(tt, fallbackTitle: updated.title, preferredType: updated.mediaType)
        } else if !detailed.subTitle.isEmpty {
            let parsed = ParsedMediaFilename(
                cleanTitle: detailed.subTitle,
                releaseYear: detailed.releaseYear,
                season: updated.mediaType == .tv ? 1 : nil
            )
            imdbMeta = try? await IMDbLookupService.resolveFromParsedFilename(parsed, minConfidence: 55)
        }
        if let imdb = imdbMeta {
            updated.imdbId = imdb.imdbId
            if updated.posterURL?.isEmpty ?? true, let p = imdb.posterURL { updated.posterURL = p }
            if updated.director.isEmpty && !imdb.director.isEmpty { updated.director = imdb.director }
            if updated.cast.isEmpty && !imdb.cast.isEmpty { updated.cast = imdb.cast }
            if updated.overview.isEmpty && !imdb.overview.isEmpty { updated.overview = imdb.overview }
            if let score = imdb.ratingScore, score > 0 {
                updated.ratings.append(ExternalRating(mediaId: updated.id, source: .imdb, score: score, voteCount: imdb.ratingVotes))
            } else if let offline = try? database.lookupImdbOfflineRating(imdbId: imdb.imdbId) {
                updated.ratings.append(ExternalRating(mediaId: updated.id, source: .imdb, score: offline.averageRating, voteCount: offline.numVotes))
            }
        }
        if let poster = updated.posterURL, !poster.isEmpty,
           let hex = await PosterDiskCache.shared.dominantAccentHex(for: poster) {
            updated.accentHex = hex
        }

        do {
            try database.upsertMediaItem(updated)
            _ = deduplicateAndCleanLibrary(removeSmallAds: false, silent: true)
            reloadLibrary()
            selectedMediaId = updated.id
            rematchTargetMedia = nil
            showToast("已通过豆瓣精准匹配：《\(updated.title)》(\(updated.releaseYear))")
        } catch {
            showToast("保存豆瓣匹配失败：\(error.localizedDescription)")
        }
    }

    /// Renames a media item to the user-specified title/year/type, clears stale/wrong metadata bindings,
    /// and immediately re-runs Douban + IMDb (+ TMDB) auto-matching based on the corrected name!
    func renameAndAutoRematch(
        for item: MediaItem,
        newTitle: String,
        newYear: Int?,
        newMediaType: MediaType,
        imdbId: String? = nil,
        doubanURLOrId: String? = nil
    ) async {
        guard let database else { return }
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showToast("请输入正确的影片名称")
            return
        }

        isScrapingTMDB = true
        defer { isScrapingTMDB = false }

        var updated = item
        updated.title = trimmed
        updated.originalTitle = trimmed
        updated.mediaType = newMediaType
        if let newYear, (1900...2035).contains(newYear) {
            updated.releaseYear = newYear
        }
        updated.imdbId = nil
        updated.doubanId = nil
        updated.tmdbId = nil
        updated.posterURL = nil
        updated.backdropURL = nil
        updated.director = ""
        updated.cast = []
        updated.ratings = []
        if !updated.overview.hasPrefix("来自 115") && !updated.overview.hasPrefix("本地目录") {
            updated.overview = ""
        }
        if let imdbId, !imdbId.trimmingCharacters(in: .whitespaces).isEmpty {
            updated.imdbId = imdbId.trimmingCharacters(in: .whitespaces)
        }
        if let rawDouban = doubanURLOrId, let dId = DoubanSyncService.extractDoubanId(from: rawDouban) {
            updated.doubanId = dId
        }

        try? database.upsertMediaItem(updated)
        rematchTargetMedia = nil
        showToast("正在按新片名《\(trimmed)》重新匹配豆瓣与 IMDb...")

        let enriched = await enrichMetadataMultiEngine(for: updated, silent: false, forceResetExistingMatch: false)
        var finalItem = enriched
        finalItem.matchConfidence = max(finalItem.matchConfidence, 95)
        try? database.upsertMediaItem(finalItem)
        _ = deduplicateAndCleanLibrary(removeSmallAds: false, silent: true)
        reloadLibrary()
        if mediaItems.contains(where: { $0.id == finalItem.id }) {
            selectedMediaId = finalItem.id
        }
    }

    func applyIMDbCandidateRematch(for item: MediaItem, candidate: IMDbSearchCandidate) async {
        guard let database else { return }
        isScrapingTMDB = true
        defer { isScrapingTMDB = false }

        let meta = await IMDbLookupService.fetchDetails(for: candidate)
        var updated = item
        updated.imdbId = meta.imdbId
        updated.mediaType = meta.mediaType
        updated.title = meta.title
        updated.originalTitle = meta.originalTitle
        updated.releaseYear = meta.releaseYear
        updated.runtimeMinutes = meta.runtimeMinutes
        if !meta.director.isEmpty { updated.director = meta.director }
        if !meta.cast.isEmpty { updated.cast = meta.cast }
        if !meta.overview.isEmpty { updated.overview = meta.overview }
        if let poster = meta.posterURL {
            updated.posterURL = poster
            if let hex = await PosterDiskCache.shared.dominantAccentHex(for: poster) {
                updated.accentHex = hex
            }
        }
        updated.matchConfidence = 100
        if let score = meta.ratingScore, score > 0 {
            updated.ratings.removeAll { $0.source == .imdb }
            updated.ratings.append(ExternalRating(mediaId: updated.id, source: .imdb, score: score, voteCount: meta.ratingVotes))
        } else if let offline = try? database.lookupImdbOfflineRating(imdbId: meta.imdbId) {
            updated.ratings.removeAll { $0.source == .imdb }
            updated.ratings.append(ExternalRating(mediaId: updated.id, source: .imdb, score: offline.averageRating, voteCount: offline.numVotes))
        }

        do {
            try database.upsertMediaItem(updated)
            reloadLibrary()
            selectedMediaId = updated.id
            rematchTargetMedia = nil
            showToast("已通过 IMDb 补全：《\(updated.title)》(\(meta.releaseYear))")
        } catch {
            showToast("保存 IMDb 匹配失败：\(error.localizedDescription)")
        }
    }

    func applyManualRematch(
        for item: MediaItem,
        title: String,
        originalTitle: String,
        year: Int,
        imdbId: String?,
        doubanURLOrId: String?,
        tmdbCandidate: TMDBSearchCandidate? = nil
    ) {
        guard let database else { return }
        var updated = item
        if let cand = tmdbCandidate {
            updated.tmdbId = cand.id
            updated.mediaType = cand.mediaType
            updated.title = cand.title
            updated.originalTitle = cand.originalTitle
            if let y = cand.releaseYear { updated.releaseYear = y }
            if !cand.overview.isEmpty { updated.overview = cand.overview }
            updated.posterURL = cand.posterURL
            updated.backdropURL = cand.backdropURL
        } else {
            if !title.isEmpty { updated.title = title }
            if !originalTitle.isEmpty { updated.originalTitle = originalTitle }
            updated.releaseYear = year
        }
        if let imdbId, !imdbId.trimmingCharacters(in: .whitespaces).isEmpty {
            updated.imdbId = imdbId.trimmingCharacters(in: .whitespaces)
        }
        if let rawDouban = doubanURLOrId, let dId = DoubanSyncService.extractDoubanId(from: rawDouban) {
            updated.doubanId = dId
        }
        updated.matchConfidence = 100

        if let imdb = updated.imdbId, let offline = try? database.lookupImdbOfflineRating(imdbId: imdb) {
            updated.ratings.removeAll { $0.source == .imdb }
            updated.ratings.append(ExternalRating(mediaId: updated.id, source: .imdb, score: offline.averageRating, voteCount: offline.numVotes))
        }

        do {
            try database.upsertMediaItem(updated)
            reloadLibrary()
            rematchTargetMedia = nil
            showToast("已完成人工纠偏：《\(updated.title)》")
        } catch {
            showToast("保存纠偏失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Phase 3: iCloud Drive / WebDAV Sync & Kodi/Jellyfin .nfo Export

    func pushICloudSnapshot() {
        guard let database else { return }
        do {
            let folder = CloudSyncService.defaultICloudDriveDirectory()
            let (url, report) = try CloudSyncService.pushToSyncFolder(folder, database: database)
            showToast("已导出 \(report.exportedCount) 部片库快照至 iCloud：\(url.lastPathComponent)")
        } catch {
            showToast("iCloud 同步上传失败：\(error.localizedDescription)")
        }
    }

    func pullICloudSnapshot() {
        guard let database else { return }
        do {
            let folder = CloudSyncService.defaultICloudDriveDirectory()
            let report = try CloudSyncService.pullFromSyncFolder(folder, database: database)
            reloadLibrary()
            showToast("iCloud 合并完成：新增 \(report.mergedNewCount) 部，更新 \(report.updatedCount) 部")
        } catch {
            showToast("iCloud 拉取失败：\(error.localizedDescription)")
        }
    }

    func pushWebDAVSnapshot() async {
        guard let database else { return }
        isCloudSyncing = true
        defer { isCloudSyncing = false }
        do {
            let report = try await CloudSyncService.pushToWebDAV(
                endpointURL: webdavURL,
                username: webdavUsername,
                password: webdavPassword,
                database: database
            )
            showToast("WebDAV 上传成功：已同步 \(report.exportedCount) 部影片元数据")
        } catch {
            showToast("WebDAV 上传失败：\(error.localizedDescription)")
        }
    }

    func pullWebDAVSnapshot() async {
        guard let database else { return }
        isCloudSyncing = true
        defer { isCloudSyncing = false }
        do {
            let report = try await CloudSyncService.pullFromWebDAV(
                endpointURL: webdavURL,
                username: webdavUsername,
                password: webdavPassword,
                database: database
            )
            reloadLibrary()
            showToast("WebDAV 拉取合并完成：新增 \(report.mergedNewCount) 部，更新 \(report.updatedCount) 部")
        } catch {
            showToast("WebDAV 拉取失败：\(error.localizedDescription)")
        }
    }

    func exportNFO(for item: MediaItem) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.title = "选择导出 Kodi/Jellyfin .nfo 的目标文件夹"
        if panel.runModal() == .OK, let dir = panel.url {
            do {
                let out = try CloudSyncService.exportNFO(for: item, to: dir)
                showToast("已导出 Kodi/Jellyfin 兼容文件：\(out.lastPathComponent)")
            } catch {
                showToast("导出 .nfo 失败：\(error.localizedDescription)")
            }
        }
    }

    func exportAllNFO() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.title = "批量导出全部影片的 Kodi/Jellyfin .nfo 文件"
        if panel.runModal() == .OK, let dir = panel.url {
            var count = 0
            for item in mediaItems {
                if (try? CloudSyncService.exportNFO(for: item, to: dir)) != nil {
                    count += 1
                }
            }
            showToast("已批量导出 \(count) 份 Kodi/Jellyfin .nfo 文件")
        }
    }
}
