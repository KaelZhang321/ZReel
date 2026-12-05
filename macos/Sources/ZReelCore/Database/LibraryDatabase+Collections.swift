import Foundation
import SQLite3

extension LibraryDatabase {
    // MARK: - IMDb Offline Ratings Index

    public func upsertImdbOfflineRatings(_ ratings: [IMDbOfflineRating]) throws {
        guard !ratings.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        try exec("BEGIN IMMEDIATE TRANSACTION;")
        do {
            var stmt: OpaquePointer?
            let sql = """
            INSERT INTO imdb_offline_ratings (tconst, average_rating, num_votes)
            VALUES (?, ?, ?)
            ON CONFLICT(tconst) DO UPDATE SET
                average_rating=excluded.average_rating,
                num_votes=excluded.num_votes;
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw ZReelError.sqlExecutionFailed(lastError())
            }
            defer { sqlite3_finalize(stmt) }

            for r in ratings {
                sqlite3_reset(stmt)
                sqlite3_clear_bindings(stmt)
                bindText(stmt, 1, r.tconst)
                sqlite3_bind_double(stmt, 2, r.averageRating)
                sqlite3_bind_int(stmt, 3, Int32(r.numVotes))
                if sqlite3_step(stmt) != SQLITE_DONE {
                    throw ZReelError.sqlExecutionFailed(lastError())
                }
            }
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    public func lookupImdbOfflineRating(imdbId: String) throws -> IMDbOfflineRating? {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT tconst, average_rating, num_votes FROM imdb_offline_ratings WHERE tconst = ? LIMIT 1;", -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, imdbId)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return IMDbOfflineRating(
                tconst: colText(stmt, 0),
                averageRating: sqlite3_column_double(stmt, 1),
                numVotes: Int(sqlite3_column_int(stmt, 2))
            )
        }
        return nil
    }

    public func imdbOfflineRatingsCount() throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM imdb_offline_ratings;", -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
    }

    /// Joins `media_items.imdb_id` against local `imdb_offline_ratings` and refreshes `external_ratings` offline.
    @discardableResult
    public func syncLibraryImdbRatingsFromOfflineIndex() throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        let now = ISO8601DateFormatter().string(from: Date())
        let sql = """
        INSERT INTO external_ratings (media_id, source, score, vote_count, synced_at)
        SELECT m.id, 'imdb', r.average_rating, r.num_votes, ?
        FROM media_items m
        JOIN imdb_offline_ratings r ON m.imdb_id = r.tconst
        WHERE m.imdb_id IS NOT NULL AND m.imdb_id != ''
        ON CONFLICT(media_id, source) DO UPDATE SET
            score=excluded.score,
            vote_count=excluded.vote_count,
            synced_at=excluded.synced_at;
        """
        try runPrepared(sql) { stmt in
            bindText(stmt, 1, now)
        }
        return Int(sqlite3_changes(db))
    }

    // MARK: - Watched Local Directories

    public func upsertWatchedDirectory(_ dir: WatchedDirectory) throws {
        lock.lock()
        defer { lock.unlock() }
        try runPrepared("""
        INSERT INTO watched_directories (id, path, label, last_scanned_at)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(path) DO UPDATE SET
            label=excluded.label,
            last_scanned_at=excluded.last_scanned_at;
        """) { stmt in
            bindText(stmt, 1, dir.id)
            bindText(stmt, 2, dir.path)
            bindText(stmt, 3, dir.label)
            bindText(stmt, 4, dir.lastScannedAt)
        }
    }

    public func fetchWatchedDirectories() throws -> [WatchedDirectory] {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id, path, label, last_scanned_at FROM watched_directories ORDER BY label ASC;", -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        var dirs: [WatchedDirectory] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            dirs.append(WatchedDirectory(
                id: colText(stmt, 0),
                path: colText(stmt, 1),
                label: colText(stmt, 2),
                lastScannedAt: colText(stmt, 3)
            ))
        }
        return dirs
    }

    public func deleteWatchedDirectory(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try runPrepared("DELETE FROM watched_directories WHERE id = ?;") { stmt in
            bindText(stmt, 1, id)
        }
    }

    // MARK: - Aggregator Feed Plugins (Torznab / RSS / JSON)

    public func upsertFeedPlugin(_ plugin: FeedPluginConfig) throws {
        lock.lock()
        defer { lock.unlock() }
        try runPrepared("""
        INSERT INTO feed_plugins (id, name, kind, endpoint_url, api_key, is_enabled)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            name=excluded.name,
            kind=excluded.kind,
            endpoint_url=excluded.endpoint_url,
            api_key=excluded.api_key,
            is_enabled=excluded.is_enabled;
        """) { stmt in
            bindText(stmt, 1, plugin.id)
            bindText(stmt, 2, plugin.name)
            bindText(stmt, 3, plugin.kind.rawValue)
            bindText(stmt, 4, plugin.endpointURL)
            bindText(stmt, 5, plugin.apiKey)
            sqlite3_bind_int(stmt, 6, plugin.isEnabled ? 1 : 0)
        }
    }

    public func fetchFeedPlugins() throws -> [FeedPluginConfig] {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id, name, kind, endpoint_url, api_key, is_enabled FROM feed_plugins ORDER BY name ASC;", -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        var list: [FeedPluginConfig] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            list.append(FeedPluginConfig(
                id: colText(stmt, 0),
                name: colText(stmt, 1),
                kind: FeedPluginKind(rawValue: colText(stmt, 2)) ?? .rss,
                endpointURL: colText(stmt, 3),
                apiKey: colText(stmt, 4),
                isEnabled: sqlite3_column_int(stmt, 5) == 1
            ))
        }
        return list
    }

    public func deleteFeedPlugin(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try runPrepared("DELETE FROM feed_plugins WHERE id = ?;") { stmt in
            bindText(stmt, 1, id)
        }
    }

    // MARK: - Custom & Smart Dynamic Collections (片单)

    public func upsertCollection(_ collection: MediaCollection) throws {
        lock.lock()
        defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try runPrepared("""
            INSERT INTO collections (id, name, description, is_smart, smart_rule_json)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name=excluded.name,
                description=excluded.description,
                is_smart=excluded.is_smart,
                smart_rule_json=excluded.smart_rule_json;
            """) { stmt in
                bindText(stmt, 1, collection.id)
                bindText(stmt, 2, collection.name)
                bindText(stmt, 3, collection.description)
                sqlite3_bind_int(stmt, 4, collection.isSmart ? 1 : 0)
                bindOptionalText(stmt, 5, collection.smartRuleJSON)
            }
            for mediaId in collection.mediaIds {
                try runPrepared("INSERT OR IGNORE INTO collection_items (collection_id, media_id) VALUES (?, ?);") { stmt in
                    bindText(stmt, 1, collection.id)
                    bindText(stmt, 2, mediaId)
                }
            }
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    public func addMedia(_ mediaId: String, toCollection collectionId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try runPrepared("INSERT OR IGNORE INTO collection_items (collection_id, media_id) VALUES (?, ?);") { stmt in
            bindText(stmt, 1, collectionId)
            bindText(stmt, 2, mediaId)
        }
    }

    public func removeMedia(_ mediaId: String, fromCollection collectionId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try runPrepared("DELETE FROM collection_items WHERE collection_id = ? AND media_id = ?;") { stmt in
            bindText(stmt, 1, collectionId)
            bindText(stmt, 2, mediaId)
        }
    }

    public func fetchCollections() throws -> [MediaCollection] {
        lock.lock()
        defer { lock.unlock() }

        var itemsByCol: [String: [String]] = [:]
        var itemStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT collection_id, media_id FROM collection_items ORDER BY added_at ASC;", -1, &itemStmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(itemStmt) }
            while sqlite3_step(itemStmt) == SQLITE_ROW {
                itemsByCol[colText(itemStmt, 0), default: []].append(colText(itemStmt, 1))
            }
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id, name, description, is_smart, smart_rule_json FROM collections ORDER BY is_smart DESC, name ASC;", -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }

        var result: [MediaCollection] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = colText(stmt, 0)
            let rule = sqlite3_column_type(stmt, 4) == SQLITE_NULL ? nil : colText(stmt, 4)
            result.append(MediaCollection(
                id: id,
                name: colText(stmt, 1),
                description: colText(stmt, 2),
                isSmart: sqlite3_column_int(stmt, 3) == 1,
                smartRuleJSON: rule,
                mediaIds: itemsByCol[id] ?? []
            ))
        }
        return result
    }

    public func deleteCollection(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try runPrepared("DELETE FROM collections WHERE id = ?;") { stmt in
            bindText(stmt, 1, id)
        }
    }

    /// Seeds default dynamic smart collections if no smart collections exist yet.
    public func seedDefaultSmartCollectionsIfNeeded() throws {
        let existing = try fetchCollections()
        guard !existing.contains(where: { $0.isSmart }) else { return }

        let defaults: [MediaCollection] = [
            MediaCollection(
                id: "smart-high-score-4k",
                name: "高分 4K 珍藏",
                description: "豆瓣 ≥ 8.0 且拥有 2160p 片源",
                isSmart: true,
                smartRuleJSON: SmartCollectionRule(minDoubanScore: 8.0, resolution: "2160p").encodedJSON()
            ),
            MediaCollection(
                id: "smart-local-unwatched",
                name: "本地想看待播",
                description: "已存入本地硬盘且标记为想看",
                isSmart: true,
                smartRuleJSON: SmartCollectionRule(sourceType: .localFile, watchStatus: .wanted).encodedJSON()
            )
        ]

        for col in defaults {
            try upsertCollection(col)
        }
    }
}
