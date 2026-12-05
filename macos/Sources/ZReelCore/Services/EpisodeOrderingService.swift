import Foundation

/// Identifies and orders TV episodes (`S01E02`, `EP03`, `第03集`, `1x02`) from multi-file torrents or local folders,
/// and resolves the next episode for seamless auto-play.
public enum EpisodeOrderingService {
    private static let genericContainerFolders: Set<String> = [
        "根目录", "云下载", "离线下载", "电影", "美剧", "英剧", "日剧", "韩剧", "国产剧", "电视剧",
        "剧集", "动漫", "番剧", "综艺", "纪录片", "影视", "视频", "movies", "tv", "tv shows",
        "series", "shows", "anime", "downloads", "video", "videos", "media", "115"
    ]

    /// Extracts season number from a folder name like `Season 2`, `S02`, `第二季`, `第2季`, `Season.01`.
    public static func extractSeasonNumber(fromFolderName folder: String) -> Int? {
        let trimmed = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Season 01 / Season.2 / Season_3
        if let groups = firstGroups(pattern: #"(?:^|[\s._\-\[\(])SEASON[\s._\-]*0?(\d{1,2})(?:$|[\s._\-\]\)])"#, in: trimmed),
           let s = groups.first.flatMap(Int.init), s > 0 {
            return s
        }
        // Standalone S01 / S1 (avoid matching S01E02)
        if !trimmed.uppercased().contains("E"),
           let groups = firstGroups(pattern: #"(?:^|[\s._\-\[\(])S0?(\d{1,2})(?:$|[\s._\-\]\)])"#, in: trimmed),
           let s = groups.first.flatMap(Int.init), s > 0 {
            return s
        }
        // 第1季 / 第02季
        if let groups = firstGroups(pattern: #"第\s*0?(\d{1,2})\s*[季部]"#, in: trimmed),
           let s = groups.first.flatMap(Int.init), s > 0 {
            return s
        }
        // 第一季 ~ 第二十季
        if let groups = firstGroups(pattern: #"第\s*([一二三四五六七八九十]{1,3})\s*[季部]"#, in: trimmed),
           let cn = groups.first,
           let s = parseChineseNumeral(cn), s > 0 {
            return s
        }
        return nil
    }

    /// Extracts `(season, episode)` from a filename, optionally using parent folder names (e.g. `Season 2` + `05.mkv`).
    public static func extractSeasonAndEpisode(
        from filename: String,
        folderPath: [String] = []
    ) -> (season: Int, episode: Int)? {
        let upper = filename.uppercased()
        let folderSeason = folderPath.reversed().compactMap { extractSeasonNumber(fromFolderName: $0) }.first

        // S01E02 / S1E02
        if let groups = firstGroups(pattern: #"S(\d{1,2})[\.\s_-]?E(\d{1,3})"#, in: upper), groups.count >= 2,
           let s = Int(groups[0]), let e = Int(groups[1]) {
            return (s, e)
        }
        // 1x02
        if let groups = firstGroups(pattern: #"\b(\d{1,2})X(\d{1,3})\b"#, in: upper), groups.count >= 2,
           let s = Int(groups[0]), let e = Int(groups[1]) {
            return (s, e)
        }
        // EP03 / E03
        if let groups = firstGroups(pattern: #"(?:^|[\.\s_\-\[\(])EP?(\d{1,3})(?:[\.\s_\-\]\)]|$)"#, in: upper),
           let eStr = groups.first, let e = Int(eStr) {
            return (folderSeason ?? 1, e)
        }
        // 第03集 / 第3话
        if let groups = firstGroups(pattern: #"第\s*(\d{1,3})\s*[集话話]"#, in: filename),
           let eStr = groups.first, let e = Int(eStr) {
            return (folderSeason ?? 1, e)
        }
        // Inside an explicit Season folder (e.g. `Game of Thrones/Season 2/05.mkv` or `权力的游戏 05.mkv`)
        if let season = folderSeason {
            let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
            // Avoid mistaking resolution (1080/2160/720) or years (1990-2099) for episode numbers
            let stripped = stem
                .replacingOccurrences(of: #"(?i)(2160p|1080p|720p|480p|4k|x264|x265|h264|h265|10bit|8bit)"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"\b(19|20)\d{2}\b"#, with: " ", options: .regularExpression)
            if let groups = firstGroups(pattern: #"(?:^|[\.\s_\-\[\(])0?(\d{1,3})(?:[\.\s_\-\]\)]|$)"#, in: stripped),
               let epStr = groups.first, let ep = Int(epStr), (1...500).contains(ep) {
                return (season, ep)
            }
        }
        return nil
    }

    /// Infers the series/movie display title & optional year by combining filename parsing with parent folders.
    /// Properly skips season folders (`Season 1`, `第一季`) and generic root folders (`美剧`, `云下载`).
    public static func inferSeriesTitleAndYear(
        filename: String,
        folderPath: [String]
    ) -> (title: String, releaseYear: Int?) {
        let parsed = MediaFilenameParser.parse(filename)
        let candidateFolders = folderPath.reversed().compactMap { raw -> String? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if extractSeasonNumber(fromFolderName: trimmed) != nil { return nil }
            if genericContainerFolders.contains(trimmed.lowercased()) { return nil }
            return trimmed
        }

        let cleanedFileTitle = parsed.cleanTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileTitleLooksWeak = cleanedFileTitle.isEmpty
            || cleanedFileTitle.count <= 1
            || cleanedFileTitle.allSatisfy(\.isNumber)
            || cleanedFileTitle.lowercased().hasPrefix("ep")
            || cleanedFileTitle.lowercased().hasPrefix("e0")

        // If the file is inside a Season folder, prefer the series folder name so all seasons aggregate cleanly under one show
        let hasSeasonFolder = folderPath.contains { extractSeasonNumber(fromFolderName: $0) != nil }
        if (fileTitleLooksWeak || hasSeasonFolder), let seriesFolder = candidateFolders.first {
            let folderParsed = MediaFilenameParser.parse(seriesFolder)
            let title = folderParsed.cleanTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                return (title, folderParsed.releaseYear ?? parsed.releaseYear)
            }
        }

        if !cleanedFileTitle.isEmpty {
            return (cleanedFileTitle, parsed.releaseYear)
        }
        if let fallbackFolder = candidateFolders.first {
            let folderParsed = MediaFilenameParser.parse(fallbackFolder)
            return (folderParsed.cleanTitle.isEmpty ? fallbackFolder : folderParsed.cleanTitle, folderParsed.releaseYear ?? parsed.releaseYear)
        }
        return (URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent, parsed.releaseYear)
    }

    /// Groups episodes by ascending season number for multi-season TV UI tabs.
    public static func groupBySeason(_ episodes: [Episode]) -> [(season: Int, episodes: [Episode])] {
        let sorted = sortEpisodes(episodes)
        var dict: [Int: [Episode]] = [:]
        for ep in sorted {
            dict[ep.seasonNumber, default: []].append(ep)
        }
        return dict.keys.sorted().map { season in
            (season: season, episodes: dict[season] ?? [])
        }
    }

    private static func parseChineseNumeral(_ text: String) -> Int? {
        let map: [Character: Int] = [
            "一": 1, "二": 2, "三": 3, "四": 4, "五": 5,
            "六": 6, "七": 7, "八": 8, "九": 9, "十": 10
        ]
        let chars = Array(text)
        if chars.count == 1 { return map[chars[0]] }
        if chars.count == 2 {
            if chars[0] == "十", let ones = map[chars[1]] { return 10 + ones }
            if chars[1] == "十", let tens = map[chars[0]] { return tens * 10 }
        }
        if chars.count == 3, chars[1] == "十", let tens = map[chars[0]], let ones = map[chars[2]] {
            return tens * 10 + ones
        }
        return nil
    }

    public static func buildEpisodes(
        from torrentFiles: [EngineTorrentFile],
        mediaId: String,
        infoHash: String,
        magnetURI: String
    ) -> [Episode] {
        let videoFiles = torrentFiles.filter(\.isVideo)
        var episodes: [Episode] = []
        for (fallbackIdx, file) in videoFiles.enumerated() {
            let se = extractSeasonAndEpisode(from: file.name) ?? (1, fallbackIdx + 1)
            let parsed = MediaFilenameParser.parse(file.name)
            episodes.append(Episode(
                id: "\(mediaId)-s\(se.season)e\(se.episode)-f\(file.index)",
                mediaId: mediaId,
                seasonNumber: se.season,
                episodeNumber: se.episode,
                title: parsed.cleanTitle.isEmpty ? file.name : parsed.cleanTitle,
                sourceType: .magnet,
                uri: magnetURI,
                infoHash: infoHash,
                fileIndex: file.index,
                fileSize: file.length
            ))
        }
        return sortEpisodes(episodes)
    }

    public static func sortEpisodes(_ episodes: [Episode]) -> [Episode] {
        episodes.sorted {
            if $0.seasonNumber != $1.seasonNumber {
                return $0.seasonNumber < $1.seasonNumber
            }
            if $0.episodeNumber != $1.episodeNumber {
                return $0.episodeNumber < $1.episodeNumber
            }
            return $0.fileIndex < $1.fileIndex
        }
    }

    public static func nextEpisode(after current: Episode, in list: [Episode]) -> Episode? {
        let ordered = sortEpisodes(list)
        guard let idx = ordered.firstIndex(where: { $0.id == current.id }), idx + 1 < ordered.count else {
            return nil
        }
        return ordered[idx + 1]
    }

    private static func firstGroups(pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        var out: [String] = []
        for i in 1..<match.numberOfRanges {
            if let r = Range(match.range(at: i), in: text) {
                out.append(String(text[r]))
            }
        }
        return out.isEmpty ? nil : out
    }
}
