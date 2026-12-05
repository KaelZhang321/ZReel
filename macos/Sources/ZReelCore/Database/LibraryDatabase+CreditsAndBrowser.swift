import Foundation
import SQLite3

extension LibraryDatabase {
    // MARK: - Cast & Crew Credits (people + media_credits)

    public func upsertCast(_ names: [String], forMediaId mediaId: String, role: String = "cast") throws {
        lock.lock()
        defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try upsertCastInternal(names, forMediaId: mediaId, role: role)
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    internal func upsertCastInternal(_ names: [String], forMediaId mediaId: String, role: String = "cast") throws {
        try runPrepared("DELETE FROM media_credits WHERE media_id = ? AND role = ?;") { stmt in
            bindText(stmt, 1, mediaId)
            bindText(stmt, 2, role)
        }
        var seen: Set<String> = []
        for raw in names {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            let personId = "person-" + trimmed.lowercased()
                .replacingOccurrences(of: " ", with: "-")
            try runPrepared("INSERT OR IGNORE INTO people (id, name) VALUES (?, ?);") { stmt in
                bindText(stmt, 1, personId)
                bindText(stmt, 2, trimmed)
            }
            try runPrepared("INSERT OR IGNORE INTO media_credits (media_id, person_id, role) VALUES (?, ?, ?);") { stmt in
                bindText(stmt, 1, mediaId)
                bindText(stmt, 2, personId)
                bindText(stmt, 3, role)
            }
        }
    }

    public func fetchCast(mediaId: String) throws -> [String] {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        let sql = """
        SELECT p.name
        FROM media_credits mc
        JOIN people p ON p.id = mc.person_id
        WHERE mc.media_id = ? AND mc.role = 'cast'
        ORDER BY mc.rowid ASC;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, mediaId)
        var list: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            list.append(colText(stmt, 0))
        }
        return list
    }

    internal func fetchAllCastMap() throws -> [String: [String]] {
        var stmt: OpaquePointer?
        let sql = """
        SELECT mc.media_id, p.name
        FROM media_credits mc
        JOIN people p ON p.id = mc.person_id
        WHERE mc.role = 'cast'
        ORDER BY mc.rowid ASC;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        var map: [String: [String]] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            map[colText(stmt, 0), default: []].append(colText(stmt, 1))
        }
        return map
    }

    /// Reverse lookup: returns all media IDs where the given director or cast member appears.
    public func fetchMediaIds(byPersonName name: String) throws -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var stmt: OpaquePointer?
        let sql = """
        SELECT DISTINCT m.id
        FROM media_items m
        LEFT JOIN media_credits mc ON m.id = mc.media_id
        LEFT JOIN people p ON p.id = mc.person_id
        WHERE lower(m.director) LIKE lower(?) OR lower(p.name) LIKE lower(?);
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        let pattern = "%\(trimmed)%"
        bindText(stmt, 1, pattern)
        bindText(stmt, 2, pattern)
        var ids: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            ids.append(colText(stmt, 0))
        }
        return ids
    }

    // MARK: - Browser Bookmarks

    public func upsertBookmark(_ bookmark: BrowserBookmark) throws {
        lock.lock()
        defer { lock.unlock() }
        try runPrepared("""
        INSERT INTO browser_bookmarks (id, title, url, created_at)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(url) DO UPDATE SET
            title=excluded.title;
        """) { stmt in
            bindText(stmt, 1, bookmark.id)
            bindText(stmt, 2, bookmark.title)
            bindText(stmt, 3, bookmark.url)
            bindText(stmt, 4, bookmark.createdAt)
        }
    }

    public func fetchBookmarks() throws -> [BrowserBookmark] {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id, title, url, created_at FROM browser_bookmarks ORDER BY created_at DESC;", -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        var list: [BrowserBookmark] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            list.append(BrowserBookmark(
                id: colText(stmt, 0),
                title: colText(stmt, 1),
                url: colText(stmt, 2),
                createdAt: colText(stmt, 3)
            ))
        }
        return list
    }

    public func deleteBookmark(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try runPrepared("DELETE FROM browser_bookmarks WHERE id = ?;") { stmt in
            bindText(stmt, 1, id)
        }
    }

    // MARK: - Browser History (capped to latest 200 entries)

    public func recordBrowserHistory(title: String, url: String) throws {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty, trimmedURL != "about:blank" else { return }
        lock.lock()
        defer { lock.unlock() }
        let now = ISO8601DateFormatter().string(from: Date())
        let displayTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? trimmedURL : title
        try runPrepared("DELETE FROM browser_history WHERE url = ?;") { stmt in
            bindText(stmt, 1, trimmedURL)
        }
        try runPrepared("INSERT INTO browser_history (id, title, url, visited_at) VALUES (?, ?, ?, ?);") { stmt in
            bindText(stmt, 1, UUID().uuidString)
            bindText(stmt, 2, displayTitle)
            bindText(stmt, 3, trimmedURL)
            bindText(stmt, 4, now)
        }
        try exec("""
        DELETE FROM browser_history
        WHERE id NOT IN (
            SELECT id FROM browser_history ORDER BY visited_at DESC LIMIT 200
        );
        """)
    }

    public func fetchBrowserHistory(limit: Int = 50) throws -> [BrowserHistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id, title, url, visited_at FROM browser_history ORDER BY visited_at DESC LIMIT ?;", -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))
        var list: [BrowserHistoryEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            list.append(BrowserHistoryEntry(
                id: colText(stmt, 0),
                title: colText(stmt, 1),
                url: colText(stmt, 2),
                visitedAt: colText(stmt, 3)
            ))
        }
        return list
    }

    public func clearBrowserHistory() throws {
        lock.lock()
        defer { lock.unlock() }
        try exec("DELETE FROM browser_history;")
    }

    // MARK: - Custom Ad-Block / EasyList Domains

    public func replaceAdblockDomains(_ domains: [String]) throws {
        lock.lock()
        defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try exec("DELETE FROM adblock_domains;")
            for raw in domains {
                let cleaned = raw
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                    .replacingOccurrences(of: "||", with: "")
                    .replacingOccurrences(of: "^", with: "")
                guard !cleaned.isEmpty, cleaned.contains("."), !cleaned.hasPrefix("!"), !cleaned.hasPrefix("#") else {
                    continue
                }
                try runPrepared("INSERT OR IGNORE INTO adblock_domains (domain) VALUES (?);") { stmt in
                    bindText(stmt, 1, cleaned)
                }
            }
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    public func fetchAdblockDomains() throws -> [String] {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT domain FROM adblock_domains ORDER BY domain ASC;", -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        var domains: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            domains.append(colText(stmt, 0))
        }
        return domains
    }

    // MARK: - Per-Source Playback Progress & Track Memory (PLAYBACK_PROGRESS)

    public func upsertSourceProgress(_ progress: SourcePlaybackProgress) throws {
        lock.lock()
        defer { lock.unlock() }
        try runPrepared("""
        INSERT INTO playback_progress (source_id, media_id, position_seconds, duration_seconds, audio_track_id, subtitle_track_id, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(source_id) DO UPDATE SET
            position_seconds=excluded.position_seconds,
            duration_seconds=excluded.duration_seconds,
            audio_track_id=COALESCE(excluded.audio_track_id, playback_progress.audio_track_id),
            subtitle_track_id=COALESCE(excluded.subtitle_track_id, playback_progress.subtitle_track_id),
            updated_at=excluded.updated_at;
        """) { stmt in
            bindText(stmt, 1, progress.sourceId)
            bindText(stmt, 2, progress.mediaId)
            sqlite3_bind_double(stmt, 3, progress.positionSeconds)
            sqlite3_bind_double(stmt, 4, progress.durationSeconds)
            bindOptionalText(stmt, 5, progress.audioTrackId)
            bindOptionalText(stmt, 6, progress.subtitleTrackId)
            bindText(stmt, 7, progress.updatedAt)
        }
    }

    public func fetchSourceProgress(sourceId: String) throws -> SourcePlaybackProgress? {
        lock.lock()
        defer { lock.unlock() }
        var stmt: OpaquePointer?
        let sql = "SELECT source_id, media_id, position_seconds, duration_seconds, audio_track_id, subtitle_track_id, updated_at FROM playback_progress WHERE source_id = ? LIMIT 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw ZReelError.sqlExecutionFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, sourceId)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return SourcePlaybackProgress(
            sourceId: colText(stmt, 0),
            mediaId: colText(stmt, 1),
            positionSeconds: sqlite3_column_double(stmt, 2),
            durationSeconds: sqlite3_column_double(stmt, 3),
            audioTrackId: sqlite3_column_type(stmt, 4) == SQLITE_NULL ? nil : colText(stmt, 4),
            subtitleTrackId: sqlite3_column_type(stmt, 5) == SQLITE_NULL ? nil : colText(stmt, 5),
            updatedAt: colText(stmt, 6)
        )
    }
}
