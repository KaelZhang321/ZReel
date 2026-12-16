import Foundation

/// Identifies and orders TV episodes (`S01E02`, `EP03`, `第03集`, `1x02`) from multi-file torrents or local folders,
/// and resolves the next episode for seamless auto-play.
public enum EpisodeOrderingService {
    private static let genericContainerFolders: Set<String> = [
        "根目录", "云下载", "离线下载", "电影", "日本电影", "欧美电影", "华语电影", "韩国电影", "港台电影",
        "美剧", "英剧", "日剧", "韩剧", "国产剧", "电视剧", "剧集", "动漫", "番剧", "综艺", "纪录片",
        "影视", "视频", "movies", "tv", "tv shows", "series", "shows", "anime", "downloads",
        "video", "videos", "media", "115", "4k", "1080p", "2160p", "720p", "bluray", "bdremux",
        "remux", "h265", "h264", "hevc", "web-dl"
    ]

    private static func isGenericOrTechFolder(_ name: String) -> Bool {
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        if genericContainerFolders.contains(lower) { return true }
        // Skip subtitle/audio/edition-only subfolders like "中英双语字幕", "中英双语字幕二", "国语版", "4K HDR"
        let techPatterns = [
            #"^(?:特效)?(?:中英|中字|简繁|简体|繁体|双语|国语|英语|日语|粤语|外挂|内嵌|内封|无水印|高清|蓝光|原盘).{0,6}(?:字幕|版|音轨)?[一二三四五六七八九十\d]*$"#,
            #"^(?:4k|2160p|1080p|720p|480p|hdr|dv|hevc|h\.?265|h\.?264|x265|x264|bluray|bdrip|remux|web-dl)[\s._\-a-z0-9]*$"#
        ]
        for pat in techPatterns {
            if let regex = try? NSRegularExpression(pattern: pat, options: [.caseInsensitive]),
               regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)) != nil {
                return true
            }
        }
        return false
    }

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
        let inlineSeason = extractSeasonNumber(fromFolderName: filename)
        let resolvedSeason = inlineSeason ?? folderSeason ?? 1

        // S01E02 / S1E02
        if let groups = firstGroups(pattern: #"S(\d{1,2})[\.\s_-]?E(\d{1,3})"#, in: upper), groups.count >= 2,
           let s = Int(groups[0]), let e = Int(groups[1]) {
            return (s, e)
        }
        // SE04.24 / SE01.01 / SE07_10 (popular Chinese 115 release naming!)
        if let groups = firstGroups(pattern: #"(?:^|[\.\s_\-\[\(])SE(\d{1,2})[\.\s_-](\d{1,3})(?:[\.\s_\-\]\)]|$)"#, in: upper), groups.count >= 2,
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
            return (resolvedSeason, e)
        }
        // 第03集 / 第3话 / 第一季01集 / 01集
        if let groups = firstGroups(pattern: #"第\s*(\d{1,3})\s*[集话話]"#, in: filename),
           let eStr = groups.first, let e = Int(eStr) {
            return (resolvedSeason, e)
        }
        if let groups = firstGroups(pattern: #"(?<!\d)(\d{1,3})\s*[集话話]"#, in: filename),
           let eStr = groups.first, let e = Int(eStr), (1...500).contains(e) {
            return (resolvedSeason, e)
        }
        // Trailing zero-padded 2-digit episode attached to CJK title (e.g. `不死法医01.mp4`, `不死法医 01[中英双字].mp4`)
        let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        if let groups = firstGroups(pattern: #"[\p{Han}][\s._\-]*0([1-9])(?=[\.\s_\-\[\(【]|$)"#, in: stem),
           let eStr = groups.first, let e = Int(eStr) {
            return (resolvedSeason, e)
        }
        // Inside an explicit Season folder (e.g. `Game of Thrones/Season 2/05.mkv` or `权力的游戏 05.mkv`)
        if let season = folderSeason {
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

    /// Extracts `(stemTitle, episodeNumber)` from a trailing-number filename like `不死法医01.mp4` or `不死法医 12.mkv`.
    /// Used for folder-level sibling batch detection (only promotes to TV when >= 2 siblings share the same stem).
    public static func extractTrailingNumberStem(from filename: String) -> (stem: String, episode: Int)? {
        let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        let cleaned = stem
            .replacingOccurrences(of: #"^(?:\[[^\]]+\]|【[^】]+】)\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[\[\(【][^\]\)】]*[\]\)】]\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let groups = firstGroups(pattern: #"^(.+?[^\d])[\s._\-]*0?(\d{1,3})$"#, in: cleaned),
              groups.count >= 2,
              let ep = Int(groups[1]),
              (1...300).contains(ep) else {
            return nil
        }
        let rawBase = groups[0].trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".-_")))
        let parsedBase = MediaFilenameParser.parse(rawBase).cleanTitle
        let base = parsedBase.isEmpty ? rawBase : parsedBase
        guard base.count >= 2 else { return nil }
        return (base, ep)
    }

    private static let collectionFolderKeywords: [String] = [
        "合集", "系列", "全集", "精选", "佳片", "高分", "豆瓣", "top250", "top100", "top50",
        "排行", "榜单", "影史", "经典", "收藏", "必看", "片单", "打包", "整理", "备份",
        "collection", "collections", "pack", "anthology", "boxset", "box set", "backup",
        "directors", "导演", "获奖", "奥斯卡", "戛纳", "威尼斯", "柏林"
    ]

    /// Returns true if the folder looks like a broad category/collection container (e.g. `美剧`, `岩井俊二合集`, `4K备份`)
    /// rather than a single movie/TV show's dedicated folder.
    public static func isCollectionOrCategoryFolder(_ name: String) -> Bool {
        if isGenericOrTechFolder(name) { return true }
        if extractSeasonNumber(fromFolderName: name) != nil { return true }
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if collectionFolderKeywords.contains(where: { lower.contains($0) }) {
            return true
        }
        // Pure year folder like "2024" or "2020-2025"
        if matches(pattern: #"^(?:19|20)\d{2}(?:\s*[-~～]\s*(?:19|20)\d{2})?$"#, in: lower) {
            return true
        }
        return false
    }

    /// Extracts cleaned candidate titles from a 115/local folder path (deepest meaningful folder first),
    /// skipping root, category, season, tech, and collection folders.
    public static func candidateFolderTitles(from folderPath: [String]) -> [(raw: String, clean: String, year: Int?)] {
        var results: [(raw: String, clean: String, year: Int?)] = []
        var seen = Set<String>()
        for raw in folderPath.reversed() {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if isCollectionOrCategoryFolder(trimmed) { continue }
            let parsed = MediaFilenameParser.parse(trimmed)
            let cleaned = parsed.cleanTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalTitle = cleaned.isEmpty ? trimmed : cleaned
            let key = finalTitle.lowercased()
            if seen.insert(key).inserted {
                results.append((raw: trimmed, clean: finalTitle, year: parsed.releaseYear))
            }
        }
        return results
    }

    /// Infers the series/movie display title & optional year by combining filename parsing with parent folders.
    /// Properly skips season folders (`Season 1`, `第一季`), tech folders (`中英双语字幕二`), and generic/collection folders (`美剧`, `合集`).
    /// - Parameters:
    ///   - isEpisode: When true (TV episode), ALWAYS prioritizes the dedicated 115/local show folder name so heterogeneously named episodes unify under one show.
    ///   - preferFolderForSingleMovie: When true (leaf folder contains only one movie), prefers a cleaner Chinese/dedicated movie folder name over noisy or English-only filenames.
    public static func inferSeriesTitleAndYear(
        filename: String,
        folderPath: [String],
        isEpisode: Bool = false,
        preferFolderForSingleMovie: Bool = false
    ) -> (title: String, releaseYear: Int?) {
        let parsed = MediaFilenameParser.parse(filename)
        let candidateFolders = candidateFolderTitles(from: folderPath)

        let cleanedFileTitle = parsed.cleanTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let stem = URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
        let startsWithEpisodeCode = matches(
            pattern: #"^(?:\[[^\]]+\]|【[^】]+】|\s)*(?:S\d{1,2}[\.\s_-]?E\d{1,3}|SE\d{1,2}[\.\s_-]\d{1,3}|EP?\d{1,3}\b|第\s*\d{1,3}\s*[集话話]|\d{1,3}(?:[\.\s_\-]|$))"#,
            in: stem
        )
        let fileTitleLooksWeak = startsWithEpisodeCode
            || cleanedFileTitle.isEmpty
            || cleanedFileTitle.count <= 1
            || cleanedFileTitle.allSatisfy(\.isNumber)
            || cleanedFileTitle.lowercased().hasPrefix("ep")
            || cleanedFileTitle.lowercased().hasPrefix("e0")
            || matches(pattern: #"^S\d{1,2}E\d{1,3}"#, in: cleanedFileTitle)

        // 1. For TV episodes (or files inside a Season folder, or weak filenames):
        //    ALWAYS unify under the dedicated series folder name when present!
        let hasSeasonFolder = folderPath.contains { extractSeasonNumber(fromFolderName: $0) != nil }
        if (isEpisode || fileTitleLooksWeak || hasSeasonFolder), let seriesFolder = candidateFolders.first {
            return (seriesFolder.clean, seriesFolder.year ?? parsed.releaseYear)
        }

        // 2. For single-movie dedicated folders (e.g. `日本电影 / 花束般的恋爱 (2021) / We.Made.a.Beautiful.Bouquet.2021.mkv`),
        //    prefer the folder title when it provides a cleaner Chinese name or filename was noisy.
        if preferFolderForSingleMovie, let movieFolder = candidateFolders.first {
            let folderHasCJK = containsCJK(movieFolder.clean)
            let fileHasCJK = containsCJK(cleanedFileTitle)
            let rawHadSiteNoise = stem.contains("www.") || stem.contains(".org") || stem.contains(".com") || stem.contains("阳光电影") || stem.contains("电影天堂")
            if (folderHasCJK && !fileHasCJK) || rawHadSiteNoise || fileTitleLooksWeak {
                return (movieFolder.clean, movieFolder.year ?? parsed.releaseYear)
            }
        }

        if !cleanedFileTitle.isEmpty && !startsWithEpisodeCode {
            return (cleanedFileTitle, parsed.releaseYear)
        }
        if let fallbackFolder = candidateFolders.first {
            return (fallbackFolder.clean, fallbackFolder.year ?? parsed.releaseYear)
        }
        return (stem, parsed.releaseYear)
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { s in
            (0x4E00...0x9FFF).contains(s.value) || (0x3400...0x4DBF).contains(s.value)
        }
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

    private static func matches(pattern: String, in text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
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
