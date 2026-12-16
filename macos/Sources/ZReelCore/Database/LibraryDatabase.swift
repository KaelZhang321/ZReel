import Foundation
import SQLite3

/// Independent SQLite + FTS5 personal cinema database for ZReel.
/// Completely decoupled from legacy AVBook tables; separates MediaItem from 1:N MediaSources.
/// Repository methods are modularized across `LibraryDatabase+Collections.swift` and `LibraryDatabase+CreditsAndBrowser.swift`.
public final class LibraryDatabase: @unchecked Sendable {
    internal var db: OpaquePointer?
    internal let lock = NSRecursiveLock()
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
        sqlite3_busy_timeout(db, 5000)
        try migrate()
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    internal func exec(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? "SQL execution error"
            sqlite3_free(errMsg)
            throw ZReelError.sqlExecutionFailed(message)
        }
    }

    private func migrate() throws {
        lock.lock()
        defer { lock.unlock() }

        if path != ":memory:" {
            try? exec("PRAGMA journal_mode = WAL;")
        }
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
            series_name TEXT NOT NULL DEFAULT '',
            page_count INTEGER NOT NULL DEFAULT 0,
            overview TEXT NOT NULL DEFAULT '',
            accent_hex TEXT NOT NULL DEFAULT '#E8A849',
            poster_url TEXT,
            backdrop_url TEXT,
            tmdb_id INTEGER,
            imdb_id TEXT,
            douban_id TEXT,
            match_confidence INTEGER NOT NULL DEFAULT 100,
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

        CREATE TABLE IF NOT EXISTS imdb_offline_ratings (
            tconst TEXT PRIMARY KEY,
            average_rating REAL NOT NULL,
            num_votes INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS watched_directories (
            id TEXT PRIMARY KEY,
            path TEXT UNIQUE NOT NULL,
            label TEXT NOT NULL,
            last_scanned_at TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS episodes (
            id TEXT PRIMARY KEY,
            media_id TEXT NOT NULL,
            season_number INTEGER NOT NULL DEFAULT 1,
            episode_number INTEGER NOT NULL DEFAULT 1,
            title TEXT NOT NULL,
            source_type TEXT NOT NULL DEFAULT 'local_file',
            uri TEXT NOT NULL,
            info_hash TEXT,
            file_index INTEGER NOT NULL DEFAULT 0,
            file_size INTEGER NOT NULL DEFAULT 0,
            progress_seconds REAL NOT NULL DEFAULT 0,
            duration_seconds REAL NOT NULL DEFAULT 0,
            FOREIGN KEY (media_id) REFERENCES media_items(id) ON DELETE CASCADE
        );

        CREATE INDEX IF NOT EXISTS idx_episodes_media ON episodes(media_id, season_number, episode_number);

        CREATE TABLE IF NOT EXISTS feed_plugins (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            kind TEXT NOT NULL,
            endpoint_url TEXT NOT NULL,
            api_key TEXT NOT NULL DEFAULT '',
            is_enabled INTEGER NOT NULL DEFAULT 1
        );

        CREATE TABLE IF NOT EXISTS collections (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            description TEXT NOT NULL DEFAULT '',
            is_smart INTEGER NOT NULL DEFAULT 0,
            smart_rule_json TEXT
        );

        CREATE TABLE IF NOT EXISTS collection_items (
            collection_id TEXT NOT NULL,
            media_id TEXT NOT NULL,
            added_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
            PRIMARY KEY (collection_id, media_id),
            FOREIGN KEY (collection_id) REFERENCES collections(id) ON DELETE CASCADE,
            FOREIGN KEY (media_id) REFERENCES media_items(id) ON DELETE CASCADE
        );

        CREATE TABLE IF NOT EXISTS people (
            id TEXT PRIMARY KEY,
            tmdb_person_id INTEGER UNIQUE,
            name TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS media_credits (
            media_id TEXT NOT NULL,
            person_id TEXT NOT NULL,
            role TEXT NOT NULL DEFAULT 'cast',
            PRIMARY KEY (media_id, person_id, role),
            FOREIGN KEY (media_id) REFERENCES media_items(id) ON DELETE CASCADE,
            FOREIGN KEY (person_id) REFERENCES people(id) ON DELETE CASCADE
        );

        CREATE TABLE IF NOT EXISTS browser_bookmarks (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            url TEXT UNIQUE NOT NULL,
            created_at TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS browser_history (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            url TEXT NOT NULL,
            visited_at TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS adblock_domains (
            domain TEXT PRIMARY KEY
        );

        CREATE TABLE IF NOT EXISTS playback_progress (
            source_id TEXT PRIMARY KEY,
            media_id TEXT NOT NULL,
            position_seconds REAL NOT NULL DEFAULT 0,
            duration_seconds REAL NOT NULL DEFAULT 0,
            audio_track_id TEXT,
            subtitle_track_id TEXT,
            episode_code TEXT,
            updated_at TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS media_skip_policies (
            media_id TEXT PRIMARY KEY,
            skip_intro_seconds REAL NOT NULL DEFAULT 0,
            skip_outro_seconds REAL NOT NULL DEFAULT 0,
            FOREIGN KEY (media_id) REFERENCES media_items(id) ON DELETE CASCADE
        );

        CREATE TABLE IF NOT EXISTS iptv_channels (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            group_title TEXT NOT NULL DEFAULT '未分组',
            logo_url TEXT,
            tvg_id TEXT NOT NULL DEFAULT '',
            stream_url TEXT NOT NULL,
            is_favorite INTEGER NOT NULL DEFAULT 0
        );

        CREATE INDEX IF NOT EXISTS idx_media_sources_media ON media_sources(media_id);
        CREATE INDEX IF NOT EXISTS idx_external_ratings_media ON external_ratings(media_id);
        CREATE INDEX IF NOT EXISTS idx_collection_items_col ON collection_items(collection_id);
        CREATE INDEX IF NOT EXISTS idx_media_sources_uri ON media_sources(uri);
        CREATE INDEX IF NOT EXISTS idx_media_items_imdb ON media_items(imdb_id);
        CREATE INDEX IF NOT EXISTS idx_media_items_tmdb ON media_items(tmdb_id);
        CREATE INDEX IF NOT EXISTS idx_media_credits_media ON media_credits(media_id);
        CREATE INDEX IF NOT EXISTS idx_browser_history_visited ON browser_history(visited_at DESC);

        CREATE VIRTUAL TABLE IF NOT EXISTS media_items_fts USING fts5(
            id UNINDEXED,
            title,
            original_title,
            director,
            overview
        );
        """)

        let currentVersion = currentSchemaVersion()
        if currentVersion < 2 {
            try? exec("ALTER TABLE media_items ADD COLUMN poster_url TEXT;")
            try? exec("ALTER TABLE media_items ADD COLUMN backdrop_url TEXT;")
            try? exec("ALTER TABLE media_items ADD COLUMN match_confidence INTEGER NOT NULL DEFAULT 100;")
        }
        if currentVersion < 6 {
            // One-time cleanup of legacy v0.5–v1.5 demo seed entries while preserving all real user media & IMDb offline index
            try? exec("""
            DELETE FROM media_items
            WHERE id IN ('dune-part-two-2024', 'blade-runner-2049', 'oppenheimer-2023', 'interstellar-2014')
              AND id IN (
                  SELECT media_id FROM media_sources
                  WHERE uri LIKE '/Volumes/CinemaSSD/%'
                     OR info_hash IN (
                         '8a7f2c91e34a8a7f2c91e34a8a7f2c91e34a0001',
                         '3e91b4423e91b4423e91b4423e91b4423e910002',
                         '44ad902144ad902144ad902144ad902144ad0004'
                     )
              );
            DELETE FROM media_items_fts
            WHERE id NOT IN (SELECT id FROM media_items);
            """)
            try exec("PRAGMA user_version = 6;")
        }
        if currentVersion < 7 {
            try? exec("ALTER TABLE playback_progress ADD COLUMN episode_code TEXT;")
            try exec("PRAGMA user_version = 7;")
        }
        if currentVersion < 8 {
            try? exec("ALTER TABLE media_items ADD COLUMN series_name TEXT NOT NULL DEFAULT '';")
            try? exec("ALTER TABLE media_items ADD COLUMN page_count INTEGER NOT NULL DEFAULT 0;")
            try exec("PRAGMA user_version = 8;")
        }
    }

    private func currentSchemaVersion() -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
    }

    // MARK: - Core MediaItem CRUD

    public func upsertMediaItem(_ item: MediaItem) throws {
        lock.lock()
        defer { lock.unlock() }

        try exec("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try runPrepared("""
            INSERT INTO media_items (id, frame_code, media_type, title, original_title, release_year, runtime_minutes, director, series_name, page_count, overview, accent_hex, poster_url, backdrop_url, tmdb_id, imdb_id, douban_id, match_confidence)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                frame_code=excluded.frame_code,
                media_type=excluded.media_type,
                title=excluded.title,
                original_title=excluded.original_title,
                release_year=excluded.release_year,
                runtime_minutes=excluded.runtime_minutes,
                director=excluded.director,
                series_name=excluded.series_name,
                page_count=excluded.page_count,
                overview=excluded.overview,
                accent_hex=excluded.accent_hex,
                poster_url=COALESCE(excluded.poster_url, media_items.poster_url),
                backdrop_url=COALESCE(excluded.backdrop_url, media_items.backdrop_url),
                tmdb_id=COALESCE(excluded.tmdb_id, media_items.tmdb_id),
                imdb_id=COALESCE(excluded.imdb_id, media_items.imdb_id),
                douban_id=COALESCE(excluded.douban_id, media_items.douban_id),
                match_confidence=excluded.match_confidence;
            """) { stmt in
                bindText(stmt, 1, item.id)
                bindText(stmt, 2, item.frameCode)
                bindText(stmt, 3, item.mediaType.rawValue)
                bindText(stmt, 4, item.title)
                bindText(stmt, 5, item.originalTitle)
                sqlite3_bind_int(stmt, 6, Int32(item.releaseYear))
                sqlite3_bind_int(stmt, 7, Int32(item.runtimeMinutes))
                bindText(stmt, 8, item.director)
                bindText(stmt, 9, item.seriesName)
                sqlite3_bind_int(stmt, 10, Int32(item.pageCount))
                bindText(stmt, 11, item.overview)
                bindText(stmt, 12, item.accentHex)
                bindOptionalText(stmt, 13, item.posterURL)
                bindOptionalText(stmt, 14, item.backdropURL)
                if let tmdb = item.tmdbId { sqlite3_bind_int(stmt, 15, Int32(tmdb)) } else { sqlite3_bind_null(stmt, 15) }
                bindOptionalText(stmt, 16, item.imdbId)
                bindOptionalText(stmt, 17, item.doubanId)
                sqlite3_bind_int(stmt, 18, Int32(item.matchConfidence))
            }

            try runPrepared("DELETE FROM media_items_fts WHERE id = ?;") { stmt in
                bindText(stmt, 1, item.id)
            }
            try runPrepared("INSERT INTO media_items_fts (id, title, original_title, director, overview) VALUES (?, ?, ?, ?, ?);") { stmt in
                bindText(stmt, 1, item.id)
                bindText(stmt, 2, item.title)
                bindText(stmt, 3, item.originalTitle)
                bindText(stmt, 4, item.seriesName.isEmpty ? item.director : "\(item.director) \(item.seriesName)")
                bindText(stmt, 5, item.overview)
            }

            if !item.cast.isEmpty {
                try upsertCastInternal(item.cast, forMediaId: item.id, role: "cast")
            }

            for rating in item.ratings {
                try upsertExternalRatingInternal(rating, mediaId: item.id)
            }

            for src in item.sources {
                try upsertSourceInternal(src, mediaId: item.id)
            }

            for ep in item.episodes {
                try upsertEpisodeInternal(ep, mediaId: item.id)
            }

            try upsertActivityInternal(item.activity)
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    public func deleteMediaItem(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try runPrepared("DELETE FROM media_items WHERE id = ?;") { stmt in
                bindText(stmt, 1, id)
            }
            try runPrepared("DELETE FROM media_items_fts WHERE id = ?;") { stmt in
                bindText(stmt, 1, id)
            }
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    public func upsertExternalRating(_ rating: ExternalRating) throws {
        lock.lock()
        defer { lock.unlock() }
        try upsertExternalRatingInternal(rating, mediaId: rating.mediaId)
    }

    public func addSource(_ source: MediaSource) throws {
        lock.lock()
        defer { lock.unlock() }
        try upsertSourceInternal(source, mediaId: source.mediaId)
    }

    /// Atomically replaces all `media_sources` for a `MediaItem` (used when collapsing flat per-episode sources into a single series summary source).
    public func replaceSources(_ sources: [MediaSource], forMediaId mediaId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try runPrepared("DELETE FROM media_sources WHERE media_id = ?;") { stmt in
                bindText(stmt, 1, mediaId)
            }
            for src in sources {
                try upsertSourceInternal(src, mediaId: mediaId)
            }
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    public func updateActivity(_ activity: UserActivity) throws {
        lock.lock()
        defer { lock.unlock() }
        try upsertActivityInternal(activity)
    }

    public func findMediaBySourceURI(_ uri: String) throws -> MediaItem? {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT media_id FROM media_sources WHERE uri = ? LIMIT 1;", -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, uri)
        if sqlite3_step(stmt) == SQLITE_ROW {
            let mediaId = colText(stmt, 0)
            return try fetchMedia(id: mediaId)
        }
        return nil
    }

    public func findMediaByExternalIds(tmdbId: Int? = nil, imdbId: String? = nil) throws -> MediaItem? {
        lock.lock()
        defer { lock.unlock() }
        if let tmdbId {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT id FROM media_items WHERE tmdb_id = ? LIMIT 1;", -1, &stmt, nil) == SQLITE_OK {
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int(stmt, 1, Int32(tmdbId))
                if sqlite3_step(stmt) == SQLITE_ROW {
                    return try fetchMedia(id: colText(stmt, 0))
                }
            }
        }
        if let imdbId, !imdbId.isEmpty {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT id FROM media_items WHERE imdb_id = ? LIMIT 1;", -1, &stmt, nil) == SQLITE_OK {
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, 1, imdbId)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    return try fetchMedia(id: colText(stmt, 0))
                }
            }
        }
        return nil
    }

    // MARK: - Episodes & Low-Confidence Review Inbox

    public func upsertEpisodes(_ episodes: [Episode]) throws {
        guard !episodes.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE TRANSACTION;")
        do {
            for ep in episodes {
                try upsertEpisodeInternal(ep, mediaId: ep.mediaId)
            }
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    public func existingSourceURIs() throws -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT uri FROM media_sources;", -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        var set = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            set.insert(colText(stmt, 0))
        }
        return set
    }

    public func fetchLowConfidenceMedia(threshold: Int = 85) throws -> [MediaItem] {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        let sql = "SELECT id, frame_code, media_type, title, original_title, release_year, runtime_minutes, director, series_name, page_count, overview, accent_hex, poster_url, backdrop_url, tmdb_id, imdb_id, douban_id, match_confidence FROM media_items WHERE match_confidence < ? ORDER BY match_confidence ASC;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(threshold))
        return try assembleMediaItemsBulk(from: stmt)
    }

    // MARK: - Media Queries (O(1) Bulk Assembly — Zero N+1 Queries)

    public func fetchMedia(id: String) throws -> MediaItem? {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        let sql = "SELECT id, frame_code, media_type, title, original_title, release_year, runtime_minutes, director, series_name, page_count, overview, accent_hex, poster_url, backdrop_url, tmdb_id, imdb_id, douban_id, match_confidence FROM media_items WHERE id = ? LIMIT 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return try decodeSingleMediaRow(stmt)
    }

    public func fetchAllMedia(searchQuery: String = "", mediaType: MediaType? = nil) throws -> [MediaItem] {
        lock.lock()
        defer { lock.unlock() }
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let sql: String
        if trimmed.isEmpty {
            if mediaType != nil {
                sql = "SELECT id, frame_code, media_type, title, original_title, release_year, runtime_minutes, director, series_name, page_count, overview, accent_hex, poster_url, backdrop_url, tmdb_id, imdb_id, douban_id, match_confidence FROM media_items WHERE media_type = ? ORDER BY frame_code ASC;"
            } else {
                sql = "SELECT id, frame_code, media_type, title, original_title, release_year, runtime_minutes, director, series_name, page_count, overview, accent_hex, poster_url, backdrop_url, tmdb_id, imdb_id, douban_id, match_confidence FROM media_items ORDER BY frame_code ASC;"
            }
        } else {
            let typeClause = mediaType != nil ? "AND m.media_type = ?" : ""
            sql = """
            SELECT m.id, m.frame_code, m.media_type, m.title, m.original_title, m.release_year, m.runtime_minutes, m.director, m.series_name, m.page_count, m.overview, m.accent_hex, m.poster_url, m.backdrop_url, m.tmdb_id, m.imdb_id, m.douban_id, m.match_confidence
            FROM media_items m
            JOIN media_items_fts f ON m.id = f.id
            WHERE media_items_fts MATCH ? \(typeClause)
            ORDER BY m.release_year DESC;
            """
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }

        var bindIdx: Int32 = 1
        if !trimmed.isEmpty {
            let safeQuery = trimmed.replacingOccurrences(of: "\"", with: "") + "*"
            bindText(stmt, bindIdx, safeQuery)
            bindIdx += 1
        }
        if let mediaType {
            bindText(stmt, bindIdx, mediaType.rawValue)
        }

        return try assembleMediaItemsBulk(from: stmt)
    }

    /// Eliminates 5N+1 SQLite queries by fetching ratings, sources, episodes, activities, and cast in 5 bulk scans
    /// and joining them in O(N) memory time.
    private func assembleMediaItemsBulk(from stmt: OpaquePointer?) throws -> [MediaItem] {
        var bases: [MediaItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            bases.append(decodeBaseMediaRow(stmt))
        }
        guard !bases.isEmpty else { return [] }

        let ratingsMap = try fetchAllRatingsMap()
        let sourcesMap = try fetchAllSourcesMap()
        let episodesMap = try fetchAllEpisodesMap()
        let activitiesMap = try fetchAllActivitiesMap()
        let castMap = try fetchAllCastMap()

        return bases.map { item in
            var copy = item
            copy.ratings = ratingsMap[item.id] ?? []
            copy.sources = sourcesMap[item.id] ?? []
            copy.episodes = episodesMap[item.id] ?? []
            copy.activity = activitiesMap[item.id] ?? UserActivity(mediaId: item.id)
            copy.cast = castMap[item.id] ?? []
            return copy
        }
    }

    private func decodeBaseMediaRow(_ stmt: OpaquePointer?) -> MediaItem {
        let id = colText(stmt, 0)
        let mediaType = MediaType(rawValue: colText(stmt, 2)) ?? .movie
        let posterURL = sqlite3_column_type(stmt, 12) == SQLITE_NULL ? nil : colText(stmt, 12)
        let backdropURL = sqlite3_column_type(stmt, 13) == SQLITE_NULL ? nil : colText(stmt, 13)
        let tmdbId = sqlite3_column_type(stmt, 14) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, 14))
        let imdbId = sqlite3_column_type(stmt, 15) == SQLITE_NULL ? nil : colText(stmt, 15)
        let doubanId = sqlite3_column_type(stmt, 16) == SQLITE_NULL ? nil : colText(stmt, 16)
        let matchConfidence = sqlite3_column_type(stmt, 17) == SQLITE_NULL ? 100 : Int(sqlite3_column_int(stmt, 17))

        return MediaItem(
            id: id,
            frameCode: colText(stmt, 1),
            mediaType: mediaType,
            title: colText(stmt, 3),
            originalTitle: colText(stmt, 4),
            releaseYear: Int(sqlite3_column_int(stmt, 5)),
            runtimeMinutes: Int(sqlite3_column_int(stmt, 6)),
            director: colText(stmt, 7),
            seriesName: colText(stmt, 8),
            pageCount: Int(sqlite3_column_int(stmt, 9)),
            overview: colText(stmt, 10),
            accentHex: colText(stmt, 11),
            posterURL: posterURL,
            backdropURL: backdropURL,
            tmdbId: tmdbId,
            imdbId: imdbId,
            doubanId: doubanId,
            matchConfidence: matchConfidence
        )
    }

    private func decodeSingleMediaRow(_ stmt: OpaquePointer?) throws -> MediaItem {
        var item = decodeBaseMediaRow(stmt)
        item.ratings = try fetchRatings(mediaId: item.id)
        item.sources = try fetchSources(mediaId: item.id)
        item.episodes = try fetchEpisodes(mediaId: item.id)
        item.activity = try fetchActivity(mediaId: item.id)
        item.cast = try fetchCast(mediaId: item.id)
        return item
    }

    private func fetchAllRatingsMap() throws -> [String: [ExternalRating]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT media_id, source, score, vote_count, synced_at FROM external_ratings;", -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        var map: [String: [ExternalRating]] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let mediaId = colText(stmt, 0)
            let src = RatingSource(rawValue: colText(stmt, 1)) ?? .imdb
            map[mediaId, default: []].append(ExternalRating(
                mediaId: mediaId,
                source: src,
                score: sqlite3_column_double(stmt, 2),
                voteCount: Int(sqlite3_column_int(stmt, 3)),
                syncedAt: colText(stmt, 4)
            ))
        }
        return map
    }

    private func fetchAllSourcesMap() throws -> [String: [MediaSource]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(
            db,
            """
            SELECT id, media_id, source_type, display_name, uri, info_hash, file_index, file_size, resolution, dynamic_range, video_codec, audio_codec, has_zh_sub, peers_count, is_available
            FROM media_sources
            ORDER BY CASE source_type
                WHEN 'zip_comic' THEN 0
                WHEN 'local_file' THEN 0
                WHEN 'cloud_115' THEN 1
                WHEN 'hls_stream' THEN 2
                WHEN 'torrent' THEN 3
                ELSE 4
            END ASC, file_size DESC;
            """,
            -1,
            &stmt,
            nil
        ) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        var map: [String: [MediaSource]] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let mediaId = colText(stmt, 1)
            map[mediaId, default: []].append(MediaSource(
                id: colText(stmt, 0),
                mediaId: mediaId,
                sourceType: SourceType(rawValue: colText(stmt, 2)) ?? .magnet,
                displayName: colText(stmt, 3),
                uri: colText(stmt, 4),
                infoHash: sqlite3_column_type(stmt, 5) == SQLITE_NULL ? nil : colText(stmt, 5),
                fileIndex: Int(sqlite3_column_int(stmt, 6)),
                fileSize: sqlite3_column_int64(stmt, 7),
                resolution: colText(stmt, 8),
                dynamicRange: colText(stmt, 9),
                videoCodec: colText(stmt, 10),
                audioCodec: colText(stmt, 11),
                hasZhSub: sqlite3_column_int(stmt, 12) == 1,
                peersCount: Int(sqlite3_column_int(stmt, 13)),
                isAvailable: sqlite3_column_int(stmt, 14) == 1
            ))
        }
        return map
    }

    private func fetchAllEpisodesMap() throws -> [String: [Episode]] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id, media_id, season_number, episode_number, title, source_type, uri, info_hash, file_index, file_size, progress_seconds, duration_seconds FROM episodes ORDER BY season_number ASC, episode_number ASC, file_index ASC;", -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        var map: [String: [Episode]] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let mediaId = colText(stmt, 1)
            map[mediaId, default: []].append(Episode(
                id: colText(stmt, 0),
                mediaId: mediaId,
                seasonNumber: Int(sqlite3_column_int(stmt, 2)),
                episodeNumber: Int(sqlite3_column_int(stmt, 3)),
                title: colText(stmt, 4),
                sourceType: SourceType(rawValue: colText(stmt, 5)) ?? .localFile,
                uri: colText(stmt, 6),
                infoHash: sqlite3_column_type(stmt, 7) == SQLITE_NULL ? nil : colText(stmt, 7),
                fileIndex: Int(sqlite3_column_int(stmt, 8)),
                fileSize: sqlite3_column_int64(stmt, 9),
                progressSeconds: sqlite3_column_double(stmt, 10),
                durationSeconds: sqlite3_column_double(stmt, 11)
            ))
        }
        return map
    }

    private func fetchAllActivitiesMap() throws -> [String: UserActivity] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT media_id, is_favorite, watch_status, user_rating, notes, progress_seconds, duration_seconds FROM user_activities;", -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        var map: [String: UserActivity] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let mediaId = colText(stmt, 0)
            map[mediaId] = UserActivity(
                mediaId: mediaId,
                isFavorite: sqlite3_column_int(stmt, 1) == 1,
                watchStatus: WatchStatus(rawValue: colText(stmt, 2)) ?? .none,
                userRating: Int(sqlite3_column_int(stmt, 3)),
                notes: colText(stmt, 4),
                progressSeconds: sqlite3_column_double(stmt, 5),
                durationSeconds: sqlite3_column_double(stmt, 6)
            )
        }
        return map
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
                cast: ["提莫西·查拉梅", "赞达亚", "丽贝卡·弗格森", "哈维尔·巴登"],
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
                cast: ["瑞恩·高斯林", "哈里森·福特", "安娜·德·阿玛斯", "杰瑞德·莱托"],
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
                cast: ["基里安·墨菲", "艾米莉·布朗特", "马特·达蒙", "小罗伯特·唐尼"],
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
                cast: ["马修·麦康纳", "安妮·海瑟薇", "杰西卡·查斯坦", "提莫西·查拉梅"],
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
        try seedDefaultSmartCollectionsIfNeeded()
    }

    // MARK: - Internal SQLite Helpers

    private func upsertExternalRatingInternal(_ rating: ExternalRating, mediaId: String) throws {
        try runPrepared("""
        INSERT INTO external_ratings (media_id, source, score, vote_count, synced_at)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(media_id, source) DO UPDATE SET
            score=excluded.score, vote_count=excluded.vote_count, synced_at=excluded.synced_at;
        """) { stmt in
            bindText(stmt, 1, mediaId)
            bindText(stmt, 2, rating.source.rawValue)
            sqlite3_bind_double(stmt, 3, rating.score)
            sqlite3_bind_int(stmt, 4, Int32(rating.voteCount))
            bindText(stmt, 5, rating.syncedAt)
        }
    }

    private func upsertSourceInternal(_ src: MediaSource, mediaId: String) throws {
        try runPrepared("""
        INSERT INTO media_sources (id, media_id, source_type, display_name, uri, info_hash, file_index, file_size, resolution, dynamic_range, video_codec, audio_codec, has_zh_sub, peers_count, is_available)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            display_name=excluded.display_name,
            uri=excluded.uri,
            info_hash=excluded.info_hash,
            file_index=excluded.file_index,
            file_size=excluded.file_size,
            resolution=excluded.resolution,
            dynamic_range=excluded.dynamic_range,
            video_codec=excluded.video_codec,
            audio_codec=excluded.audio_codec,
            has_zh_sub=excluded.has_zh_sub,
            peers_count=excluded.peers_count,
            is_available=excluded.is_available;
        """) { stmt in
            bindText(stmt, 1, src.id)
            bindText(stmt, 2, mediaId)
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

    private func upsertEpisodeInternal(_ ep: Episode, mediaId: String) throws {
        try runPrepared("""
        INSERT INTO episodes (id, media_id, season_number, episode_number, title, source_type, uri, info_hash, file_index, file_size, progress_seconds, duration_seconds)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            title=excluded.title, uri=excluded.uri, file_size=excluded.file_size, progress_seconds=excluded.progress_seconds, duration_seconds=excluded.duration_seconds;
        """) { stmt in
            bindText(stmt, 1, ep.id)
            bindText(stmt, 2, mediaId)
            sqlite3_bind_int(stmt, 3, Int32(ep.seasonNumber))
            sqlite3_bind_int(stmt, 4, Int32(ep.episodeNumber))
            bindText(stmt, 5, ep.title)
            bindText(stmt, 6, ep.sourceType.rawValue)
            bindText(stmt, 7, ep.uri)
            bindOptionalText(stmt, 8, ep.infoHash)
            sqlite3_bind_int(stmt, 9, Int32(ep.fileIndex))
            sqlite3_bind_int64(stmt, 10, ep.fileSize)
            sqlite3_bind_double(stmt, 11, ep.progressSeconds)
            sqlite3_bind_double(stmt, 12, ep.durationSeconds)
        }
    }

    public func fetchEpisodes(mediaId: String) throws -> [Episode] {
        var stmt: OpaquePointer?
        let sql = "SELECT id, season_number, episode_number, title, source_type, uri, info_hash, file_index, file_size, progress_seconds, duration_seconds FROM episodes WHERE media_id = ? ORDER BY season_number ASC, episode_number ASC, file_index ASC;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, mediaId)
        var list: [Episode] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            list.append(Episode(
                id: colText(stmt, 0),
                mediaId: mediaId,
                seasonNumber: Int(sqlite3_column_int(stmt, 1)),
                episodeNumber: Int(sqlite3_column_int(stmt, 2)),
                title: colText(stmt, 3),
                sourceType: SourceType(rawValue: colText(stmt, 4)) ?? .localFile,
                uri: colText(stmt, 5),
                infoHash: sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : colText(stmt, 6),
                fileIndex: Int(sqlite3_column_int(stmt, 7)),
                fileSize: sqlite3_column_int64(stmt, 8),
                progressSeconds: sqlite3_column_double(stmt, 9),
                durationSeconds: sqlite3_column_double(stmt, 10)
            ))
        }
        return list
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
        guard sqlite3_prepare_v2(
            db,
            """
            SELECT id, source_type, display_name, uri, info_hash, file_index, file_size, resolution, dynamic_range, video_codec, audio_codec, has_zh_sub, peers_count, is_available
            FROM media_sources
            WHERE media_id = ?
            ORDER BY CASE source_type
                WHEN 'zip_comic' THEN 0
                WHEN 'local_file' THEN 0
                WHEN 'cloud_115' THEN 1
                WHEN 'hls_stream' THEN 2
                WHEN 'torrent' THEN 3
                ELSE 4
            END ASC, file_size DESC;
            """,
            -1,
            &stmt,
            nil
        ) == SQLITE_OK else {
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

    internal func runPrepared(_ sql: String, bind: (OpaquePointer?) -> Void) throws {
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

    internal func bindText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String) {
        sqlite3_bind_text(stmt, idx, (value as NSString).utf8String, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    internal func bindOptionalText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String?) {
        if let value { bindText(stmt, idx, value) } else { sqlite3_bind_null(stmt, idx) }
    }

    internal func colText(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: c)
    }

    internal func lastError() -> String {
        db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error"
    }
}
