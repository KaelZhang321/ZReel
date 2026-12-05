import Foundation
import SQLite3

/// Independent SQLite + FTS5 personal cinema database for ZReel.
/// Completely decoupled from legacy AVBook tables; separates MediaItem from 1:N MediaSources.
public final class LibraryDatabase {
    private var db: OpaquePointer?
    public let path: String

    public init(path: String) throws {
        self.path = path
        if path != ":memory:" {
            let dir = URL(fileURLWithPath: path).deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        if sqlite3_open(path, &db) != SQLITE_OK {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite error"
            throw ZReelError.databaseOpenFailed(msg)
        }
        try migrate()
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    private func exec(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? "SQL execution error"
            sqlite3_free(errMsg)
            throw ZReelError.sqlExecutionFailed(message)
        }
    }

    private func migrate() throws {
        try exec("PRAGMA foreign_keys = ON;")
        try exec("""
        CREATE TABLE IF NOT EXISTS media_items (
            id TEXT PRIMARY KEY,
            frame_code TEXT NOT NULL DEFAULT '01A',
            media_type TEXT NOT NULL DEFAULT 'movie',
            title TEXT NOT NULL,
            original_title TEXT NOT NULL DEFAULT '',
            release_year INTEGER NOT NULL DEFAULT 2024,
            runtime_minutes INTEGER NOT NULL DEFAULT 120,
            director TEXT NOT NULL DEFAULT '',
            overview TEXT NOT NULL DEFAULT '',
            accent_hex TEXT NOT NULL DEFAULT '#E8A849',
            tmdb_id INTEGER,
            imdb_id TEXT,
            douban_id TEXT,
            created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
        );

        CREATE TABLE IF NOT EXISTS external_ratings (
            media_id TEXT NOT NULL,
            source TEXT NOT NULL,
            score REAL NOT NULL,
            vote_count INTEGER NOT NULL DEFAULT 0,
            synced_at TEXT NOT NULL,
            PRIMARY KEY (media_id, source),
            FOREIGN KEY (media_id) REFERENCES media_items(id) ON DELETE CASCADE
        );

        CREATE TABLE IF NOT EXISTS media_sources (
            id TEXT PRIMARY KEY,
            media_id TEXT NOT NULL,
            source_type TEXT NOT NULL,
            display_name TEXT NOT NULL,
            uri TEXT NOT NULL,
            info_hash TEXT,
            file_index INTEGER NOT NULL DEFAULT 0,
            file_size INTEGER NOT NULL DEFAULT 0,
            resolution TEXT NOT NULL DEFAULT '1080p',
            dynamic_range TEXT NOT NULL DEFAULT 'SDR',
            video_codec TEXT NOT NULL DEFAULT 'HEVC',
            audio_codec TEXT NOT NULL DEFAULT 'AAC',
            has_zh_sub INTEGER NOT NULL DEFAULT 0,
            peers_count INTEGER NOT NULL DEFAULT 0,
            is_available INTEGER NOT NULL DEFAULT 1,
            FOREIGN KEY (media_id) REFERENCES media_items(id) ON DELETE CASCADE
        );

        CREATE TABLE IF NOT EXISTS user_activities (
            media_id TEXT PRIMARY KEY,
            is_favorite INTEGER NOT NULL DEFAULT 0,
            watch_status TEXT NOT NULL DEFAULT 'none',
            user_rating INTEGER NOT NULL DEFAULT 0,
            notes TEXT NOT NULL DEFAULT '',
            progress_seconds REAL NOT NULL DEFAULT 0,
            duration_seconds REAL NOT NULL DEFAULT 0,
            FOREIGN KEY (media_id) REFERENCES media_items(id) ON DELETE CASCADE
        );

        CREATE VIRTUAL TABLE IF NOT EXISTS media_items_fts USING fts5(
            id UNINDEXED,
            title,
            original_title,
            director,
            overview
        );
        """)
    }

    public func upsertMediaItem(_ item: MediaItem) throws {
        try exec("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try runPrepared("""
            INSERT INTO media_items (id, frame_code, media_type, title, original_title, release_year, runtime_minutes, director, overview, accent_hex, tmdb_id, imdb_id, douban_id)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                frame_code=excluded.frame_code,
                media_type=excluded.media_type,
                title=excluded.title,
                original_title=excluded.original_title,
                release_year=excluded.release_year,
                runtime_minutes=excluded.runtime_minutes,
                director=excluded.director,
                overview=excluded.overview,
                accent_hex=excluded.accent_hex,
                tmdb_id=excluded.tmdb_id,
                imdb_id=excluded.imdb_id,
                douban_id=excluded.douban_id;
            """) { stmt in
                bindText(stmt, 1, item.id)
                bindText(stmt, 2, item.frameCode)
                bindText(stmt, 3, item.mediaType.rawValue)
                bindText(stmt, 4, item.title)
                bindText(stmt, 5, item.originalTitle)
                sqlite3_bind_int(stmt, 6, Int32(item.releaseYear))
                sqlite3_bind_int(stmt, 7, Int32(item.runtimeMinutes))
                bindText(stmt, 8, item.director)
                bindText(stmt, 9, item.overview)
                bindText(stmt, 10, item.accentHex)
                if let tmdb = item.tmdbId { sqlite3_bind_int(stmt, 11, Int32(tmdb)) } else { sqlite3_bind_null(stmt, 11) }
                bindOptionalText(stmt, 12, item.imdbId)
                bindOptionalText(stmt, 13, item.doubanId)
            }

            try runPrepared("DELETE FROM media_items_fts WHERE id = ?;") { stmt in
                bindText(stmt, 1, item.id)
            }
            try runPrepared("INSERT INTO media_items_fts (id, title, original_title, director, overview) VALUES (?, ?, ?, ?, ?);") { stmt in
                bindText(stmt, 1, item.id)
                bindText(stmt, 2, item.title)
                bindText(stmt, 3, item.originalTitle)
                bindText(stmt, 4, item.director)
                bindText(stmt, 5, item.overview)
            }

            for rating in item.ratings {
                try runPrepared("""
                INSERT INTO external_ratings (media_id, source, score, vote_count, synced_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(media_id, source) DO UPDATE SET
                    score=excluded.score, vote_count=excluded.vote_count, synced_at=excluded.synced_at;
                """) { stmt in
                    bindText(stmt, 1, item.id)
                    bindText(stmt, 2, rating.source.rawValue)
                    sqlite3_bind_double(stmt, 3, rating.score)
                    sqlite3_bind_int(stmt, 4, Int32(rating.voteCount))
                    bindText(stmt, 5, rating.syncedAt)
                }
            }

            for src in item.sources {
                try runPrepared("""
                INSERT INTO media_sources (id, media_id, source_type, display_name, uri, info_hash, file_index, file_size, resolution, dynamic_range, video_codec, audio_codec, has_zh_sub, peers_count, is_available)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    display_name=excluded.display_name, uri=excluded.uri, peers_count=excluded.peers_count, is_available=excluded.is_available;
                """) { stmt in
                    bindText(stmt, 1, src.id)
                    bindText(stmt, 2, item.id)
                    bindText(stmt, 3, src.sourceType.rawValue)
                    bindText(stmt, 4, src.displayName)
                    bindText(stmt, 5, src.uri)
                    bindOptionalText(stmt, 6, src.infoHash)
                    sqlite3_bind_int(stmt, 7, Int32(src.fileIndex))
                    sqlite3_bind_int64(stmt, 8, src.fileSize)
                    bindText(stmt, 9, src.resolution)
                    bindText(stmt, 10, src.dynamicRange)
                    bindText(stmt, 11, src.videoCodec)
                    bindText(stmt, 12, src.audioCodec)
                    sqlite3_bind_int(stmt, 13, src.hasZhSub ? 1 : 0)
                    sqlite3_bind_int(stmt, 14, Int32(src.peersCount))
                    sqlite3_bind_int(stmt, 15, src.isAvailable ? 1 : 0)
                }
            }

            try upsertActivityInternal(item.activity)
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    public func updateActivity(_ activity: UserActivity) throws {
        try upsertActivityInternal(activity)
    }

    private func upsertActivityInternal(_ activity: UserActivity) throws {
        try runPrepared("""
        INSERT INTO user_activities (media_id, is_favorite, watch_status, user_rating, notes, progress_seconds, duration_seconds)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(media_id) DO UPDATE SET
            is_favorite=excluded.is_favorite,
            watch_status=excluded.watch_status,
            user_rating=excluded.user_rating,
            notes=excluded.notes,
            progress_seconds=excluded.progress_seconds,
            duration_seconds=excluded.duration_seconds;
        """) { stmt in
            bindText(stmt, 1, activity.mediaId)
            sqlite3_bind_int(stmt, 2, activity.isFavorite ? 1 : 0)
            bindText(stmt, 3, activity.watchStatus.rawValue)
            sqlite3_bind_int(stmt, 4, Int32(activity.userRating))
            bindText(stmt, 5, activity.notes)
            sqlite3_bind_double(stmt, 6, activity.progressSeconds)
            sqlite3_bind_double(stmt, 7, activity.durationSeconds)
        }
    }

    public func fetchAllMedia(searchQuery: String = "") throws -> [MediaItem] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let sql: String
        if trimmed.isEmpty {
            sql = "SELECT id, frame_code, media_type, title, original_title, release_year, runtime_minutes, director, overview, accent_hex, tmdb_id, imdb_id, douban_id FROM media_items ORDER BY frame_code ASC;"
        } else {
            sql = """
            SELECT m.id, m.frame_code, m.media_type, m.title, m.original_title, m.release_year, m.runtime_minutes, m.director, m.overview, m.accent_hex, m.tmdb_id, m.imdb_id, m.douban_id
            FROM media_items m
            JOIN media_items_fts f ON m.id = f.id
            WHERE media_items_fts MATCH ?
            ORDER BY m.release_year DESC;
            """
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }

        if !trimmed.isEmpty {
            let safeQuery = trimmed.replacingOccurrences(of: "\"", with: "") + "*"
            bindText(stmt, 1, safeQuery)
        }

        var items: [MediaItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = colText(stmt, 0)
            let mediaType = MediaType(rawValue: colText(stmt, 2)) ?? .movie
            let tmdbId = sqlite3_column_type(stmt, 10) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, 10))
            let imdbId = sqlite3_column_type(stmt, 11) == SQLITE_NULL ? nil : colText(stmt, 11)
            let doubanId = sqlite3_column_type(stmt, 12) == SQLITE_NULL ? nil : colText(stmt, 12)

            let ratings = try fetchRatings(mediaId: id)
            let sources = try fetchSources(mediaId: id)
            let activity = try fetchActivity(mediaId: id)

            items.append(MediaItem(
                id: id,
                frameCode: colText(stmt, 1),
                mediaType: mediaType,
                title: colText(stmt, 3),
                originalTitle: colText(stmt, 4),
                releaseYear: Int(sqlite3_column_int(stmt, 5)),
                runtimeMinutes: Int(sqlite3_column_int(stmt, 6)),
                director: colText(stmt, 7),
                overview: colText(stmt, 8),
                accentHex: colText(stmt, 9),
                tmdbId: tmdbId,
                imdbId: imdbId,
                doubanId: doubanId,
                ratings: ratings,
                sources: sources,
                activity: activity
            ))
        }
        return items
    }

    public func seedDemoLibraryIfEmpty() throws {
        let existing = try fetchAllMedia()
        guard existing.isEmpty else { return }

        let demos: [MediaItem] = [
            MediaItem(
                id: "dune-part-two-2024",
                frameCode: "01A",
                title: "沙丘2",
                originalTitle: "DUNE: PART TWO",
                releaseYear: 2024,
                runtimeMinutes: 166,
                director: "丹尼斯·维伦纽瓦",
                overview: "保罗·厄崔迪与契妮及弗雷曼人联手，在厄拉科斯星球的无尽沙海之上展开复仇与宿命之战，在挚爱与宇宙命运之间做出终极抉择。",
                accentHex: "#E8A849",
                tmdbId: 693134,
                imdbId: "tt15239678",
                doubanId: "35603727",
                ratings: [
                    ExternalRating(mediaId: "dune-part-two-2024", source: .imdb, score: 8.5, voteCount: 542000),
                    ExternalRating(mediaId: "dune-part-two-2024", source: .douban, score: 8.2, voteCount: 488000)
                ],
                sources: [
                    MediaSource(id: "src-dune-local", mediaId: "dune-part-two-2024", sourceType: .localFile, displayName: "SSD 本地原盘 · Remux", uri: "/Volumes/CinemaSSD/Dune.Part.Two.2024.2160p.DV.mkv", fileSize: 45_741_400_000, resolution: "2160p", dynamicRange: "DV", videoCodec: "HEVC", audioCodec: "Atmos", hasZhSub: true),
                    MediaSource(id: "src-dune-mag1", mediaId: "dune-part-two-2024", sourceType: .magnet, displayName: "磁力 · 4K HDR10 精压", uri: "magnet:?xt=urn:btih:8a7f2c91e34a8a7f2c91e34a8a7f2c91e34a0001&dn=Dune.Part.Two.2024.2160p.HDR10.HEVC", infoHash: "8a7f2c91e34a8a7f2c91e34a8a7f2c91e34a0001", fileSize: 19_756_800_000, resolution: "2160p", dynamicRange: "HDR10", videoCodec: "HEVC", audioCodec: "EAC3", hasZhSub: true, peersCount: 68)
                ],
                activity: UserActivity(mediaId: "dune-part-two-2024", isFavorite: true, watchStatus: .watching, userRating: 5, progressSeconds: 4350, durationSeconds: 9960)
            ),
            MediaItem(
                id: "blade-runner-2049",
                frameCode: "02A",
                title: "银翼杀手 2049",
                originalTitle: "BLADE RUNNER 2049",
                releaseYear: 2017,
                runtimeMinutes: 164,
                director: "丹尼斯·维伦纽瓦",
                overview: "新一代银翼杀手 K 偶然发掘出一桩足以颠覆人类与复制人社会秩序的深埋秘密，循着线索踏上寻找失踪三十年的前任银翼杀手戴克之旅。",
                accentHex: "#E06D35",
                tmdbId: 335984,
                imdbId: "tt1856101",
                doubanId: "10512661",
                ratings: [
                    ExternalRating(mediaId: "blade-runner-2049", source: .imdb, score: 8.0, voteCount: 689000),
                    ExternalRating(mediaId: "blade-runner-2049", source: .douban, score: 8.3, voteCount: 620000)
                ],
                sources: [
                    MediaSource(id: "src-br-mag1", mediaId: "blade-runner-2049", sourceType: .magnet, displayName: "磁力 · 4K UHD BluRay", uri: "magnet:?xt=urn:btih:3e91b4423e91b4423e91b4423e91b4423e910002&dn=Blade.Runner.2049.2017.2160p.HDR10", infoHash: "3e91b4423e91b4423e91b4423e91b4423e910002", fileSize: 23_729_600_000, resolution: "2160p", dynamicRange: "HDR10", videoCodec: "HEVC", audioCodec: "TrueHD", hasZhSub: true, peersCount: 54)
                ],
                activity: UserActivity(mediaId: "blade-runner-2049", isFavorite: true, watchStatus: .watched, userRating: 5, progressSeconds: 2655, durationSeconds: 9840)
            ),
            MediaItem(
                id: "oppenheimer-2023",
                frameCode: "03A",
                title: "奥本海默",
                originalTitle: "OPPENHEIMER",
                releaseYear: 2023,
                runtimeMinutes: 180,
                director: "克里斯托弗·诺兰",
                overview: "聚焦“原子弹之父”罗伯特·奥本海默在曼哈顿计划中的狂热、辉煌与战后听证会的道德炼狱，展现改变人类历史进程的普罗米修斯时刻。",
                accentHex: "#D95328",
                tmdbId: 872585,
                imdbId: "tt15398776",
                doubanId: "35593344",
                ratings: [
                    ExternalRating(mediaId: "oppenheimer-2023", source: .imdb, score: 8.3, voteCount: 810000),
                    ExternalRating(mediaId: "oppenheimer-2023", source: .douban, score: 8.8, voteCount: 912000)
                ],
                sources: [
                    MediaSource(id: "src-opp-local", mediaId: "oppenheimer-2023", sourceType: .localFile, displayName: "本地硬盘 · IMAX 满屏版", uri: "/Volumes/CinemaSSD/Oppenheimer.2023.2160p.IMAX.mkv", fileSize: 39_513_700_000, resolution: "2160p", dynamicRange: "HDR10", videoCodec: "HEVC", audioCodec: "DTS-HD", hasZhSub: true)
                ],
                activity: UserActivity(mediaId: "oppenheimer-2023", isFavorite: false, watchStatus: .wanted, userRating: 4)
            ),
            MediaItem(
                id: "interstellar-2014",
                frameCode: "04A",
                title: "星际穿越",
                originalTitle: "INTERSTELLAR",
                releaseYear: 2014,
                runtimeMinutes: 169,
                director: "克里斯托弗·诺兰",
                overview: "近未来地球农作物枯萎，前宇航员库珀穿越土星旁的神秘虫洞，跨越时间与五维空间，为人类与挚爱的女儿寻找跨越星海的归途。",
                accentHex: "#7FA4D9",
                tmdbId: 157336,
                imdbId: "tt0816692",
                doubanId: "1889243",
                ratings: [
                    ExternalRating(mediaId: "interstellar-2014", source: .imdb, score: 8.7, voteCount: 2200000),
                    ExternalRating(mediaId: "interstellar-2014", source: .douban, score: 9.4, voteCount: 2000000)
                ],
                sources: [
                    MediaSource(id: "src-int-local", mediaId: "interstellar-2014", sourceType: .localFile, displayName: "SSD 本地 · IMAX 收藏版", uri: "/Volumes/CinemaSSD/Interstellar.2014.2160p.IMAX.mkv", fileSize: 54_975_500_000, resolution: "2160p", dynamicRange: "HDR10", videoCodec: "HEVC", audioCodec: "DTS-HD", hasZhSub: true),
                    MediaSource(id: "src-int-mag1", mediaId: "interstellar-2014", sourceType: .magnet, displayName: "磁力 · 4K 10bit 精压", uri: "magnet:?xt=urn:btih:44ad902144ad902144ad902144ad902144ad0004&dn=Interstellar.2014.2160p.IMAX.HDR10.HEVC", infoHash: "44ad902144ad902144ad902144ad902144ad0004", fileSize: 20_937_900_000, resolution: "2160p", dynamicRange: "HDR10", videoCodec: "HEVC", audioCodec: "EAC3", hasZhSub: true, peersCount: 142)
                ],
                activity: UserActivity(mediaId: "interstellar-2014", isFavorite: true, watchStatus: .watched, userRating: 5, progressSeconds: 7510, durationSeconds: 10140)
            )
        ]

        for item in demos {
            try upsertMediaItem(item)
        }
    }

    private func fetchRatings(mediaId: String) throws -> [ExternalRating] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT source, score, vote_count, synced_at FROM external_ratings WHERE media_id = ?;", -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, mediaId)
        var list: [ExternalRating] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let src = RatingSource(rawValue: colText(stmt, 0)) ?? .imdb
            list.append(ExternalRating(
                mediaId: mediaId,
                source: src,
                score: sqlite3_column_double(stmt, 1),
                voteCount: Int(sqlite3_column_int(stmt, 2)),
                syncedAt: colText(stmt, 3)
            ))
        }
        return list
    }

    private func fetchSources(mediaId: String) throws -> [MediaSource] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id, source_type, display_name, uri, info_hash, file_index, file_size, resolution, dynamic_range, video_codec, audio_codec, has_zh_sub, peers_count, is_available FROM media_sources WHERE media_id = ?;", -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, mediaId)
        var list: [MediaSource] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            list.append(MediaSource(
                id: colText(stmt, 0),
                mediaId: mediaId,
                sourceType: SourceType(rawValue: colText(stmt, 1)) ?? .magnet,
                displayName: colText(stmt, 2),
                uri: colText(stmt, 3),
                infoHash: sqlite3_column_type(stmt, 4) == SQLITE_NULL ? nil : colText(stmt, 4),
                fileIndex: Int(sqlite3_column_int(stmt, 5)),
                fileSize: sqlite3_column_int64(stmt, 6),
                resolution: colText(stmt, 7),
                dynamicRange: colText(stmt, 8),
                videoCodec: colText(stmt, 9),
                audioCodec: colText(stmt, 10),
                hasZhSub: sqlite3_column_int(stmt, 11) == 1,
                peersCount: Int(sqlite3_column_int(stmt, 12)),
                isAvailable: sqlite3_column_int(stmt, 13) == 1
            ))
        }
        return list
    }

    private func fetchActivity(mediaId: String) throws -> UserActivity {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT is_favorite, watch_status, user_rating, notes, progress_seconds, duration_seconds FROM user_activities WHERE media_id = ?;", -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, mediaId)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return UserActivity(
                mediaId: mediaId,
                isFavorite: sqlite3_column_int(stmt, 0) == 1,
                watchStatus: WatchStatus(rawValue: colText(stmt, 1)) ?? .none,
                userRating: Int(sqlite3_column_int(stmt, 2)),
                notes: colText(stmt, 3),
                progressSeconds: sqlite3_column_double(stmt, 4),
                durationSeconds: sqlite3_column_double(stmt, 5)
            )
        }
        return UserActivity(mediaId: mediaId)
    }

    private func runPrepared(_ sql: String, bind: (OpaquePointer?) -> Void) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        bind(stmt)
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
    }

    private func bindText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String) {
        sqlite3_bind_text(stmt, idx, (value as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    private func bindOptionalText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String?) {
        if let value { bindText(stmt, idx, value) } else { sqlite3_bind_null(stmt, idx) }
    }

    private func colText(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: c)
    }

    private func lastError() -> String {
        db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error"
    }
}
