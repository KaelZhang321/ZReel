import Foundation

/// Identifies and orders TV episodes (`S01E02`, `EP03`, `第03集`, `1x02`) from multi-file torrents or local folders,
/// and resolves the next episode for seamless auto-play.
public enum EpisodeOrderingService {
    public static func extractSeasonAndEpisode(from filename: String) -> (season: Int, episode: Int)? {
        let upper = filename.uppercased()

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
            return (1, e)
        }
        // 第03集 / 第3话
        if let groups = firstGroups(pattern: #"第\s*(\d{1,3})\s*[集话話]"#, in: filename),
           let eStr = groups.first, let e = Int(eStr) {
            return (1, e)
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
