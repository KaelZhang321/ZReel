import Foundation

/// Parses noisy movie/TV filenames and magnet display names into clean titles + technical badges.
public enum MediaFilenameParser {
    public static func parse(_ raw: String) -> ParsedMediaFilename {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip common video extensions
        text = replacing(pattern: #"\.(mkv|mp4|mov|avi|ts|m2ts|wmv|flv|webm|torrent)$"#, in: text, with: "")
        // Strip leading site tags like [4KHub] or 【阳光电影】
        text = replacing(pattern: #"^(\[[^\]]+\]|【[^】]+】|\([^\)]*\))\s*"#, in: text, with: "")

        let upper = text.uppercased()

        let resolution: String
        if upper.contains("2160P") || upper.contains("4K") || upper.contains("UHD") {
            resolution = "2160p"
        } else if upper.contains("1080P") {
            resolution = "1080p"
        } else if upper.contains("720P") {
            resolution = "720p"
        } else {
            resolution = "1080p"
        }

        let dynamicRange: String
        if matches(pattern: #"\b(DV|DOVI|DOLBY[\.\s]?VISION)\b"#, in: upper) {
            dynamicRange = "DV"
        } else if upper.contains("HDR10+") {
            dynamicRange = "HDR10+"
        } else if matches(pattern: #"\bHDR(10)?\b"#, in: upper) {
            dynamicRange = "HDR10"
        } else if upper.contains("HLG") {
            dynamicRange = "HLG"
        } else {
            dynamicRange = "SDR"
        }

        let videoCodec: String
        if upper.contains("AV1") {
            videoCodec = "AV1"
        } else if upper.contains("HEVC") || upper.contains("H265") || upper.contains("H.265") || upper.contains("X265") {
            videoCodec = "HEVC"
        } else if upper.contains("X264") || upper.contains("H264") || upper.contains("H.264") || upper.contains("AVC") {
            videoCodec = "H264"
        } else {
            videoCodec = "HEVC"
        }

        let audioCodec: String
        if upper.contains("ATMOS") {
            audioCodec = "Atmos"
        } else if upper.contains("TRUEHD") {
            audioCodec = "TrueHD"
        } else if upper.contains("DTS-HD") || upper.contains("DTS.HD") {
            audioCodec = "DTS-HD"
        } else if upper.contains("DTS") {
            audioCodec = "DTS"
        } else if upper.contains("DDP") || upper.contains("EAC3") || upper.contains("DD+") {
            audioCodec = "EAC3"
        } else if upper.contains("FLAC") {
            audioCodec = "FLAC"
        } else {
            audioCodec = "AAC"
        }

        let hasZhSub = matches(pattern: #"(中字|中英|简繁|简体|繁体|双语|\bCHS\b|\bCHT\b|\bCHI\b)"#, in: upper)

        var season: Int? = nil
        var episode: Int? = nil
        if let seMatch = firstGroups(pattern: #"S(\d{1,2})E(\d{1,3})"#, in: upper), seMatch.count >= 2 {
            season = Int(seMatch[0])
            episode = Int(seMatch[1])
        }

        var releaseYear: Int? = nil
        var yearCutRange: Range<String.Index>? = nil
        if let regex = try? NSRegularExpression(pattern: #"(?:^|[\.\s_\-\(\[])((?:19|20)\d{2})(?=[\.\s_\-\)\]]|$)"#, options: []) {
            let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for match in matches {
                if let r = Range(match.range(at: 1), in: text),
                   let fullR = Range(match.range, in: text),
                   let y = Int(text[r]),
                   (1920...2035).contains(y) {
                    releaseYear = y
                    yearCutRange = fullR
                }
            }
        }

        // Cut title before the resolved release year, SxxExx, or technical resolution markers
        var titleCut = text
        if let yr = yearCutRange, yr.lowerBound > titleCut.startIndex {
            titleCut = String(titleCut[..<yr.lowerBound])
        } else {
            let cutPatterns = [
                #"(?i)S\d{1,2}E\d{1,3}"#,
                #"(?i)(2160p|1080p|720p|4K|UHD|BluRay|WEB-DL|REMUX)"#
            ]
            for pat in cutPatterns {
                if let range = firstMatchRange(pattern: pat, in: titleCut), range.lowerBound > titleCut.startIndex {
                    titleCut = String(titleCut[..<range.lowerBound])
                    break
                }
            }
        }

        let cleanTitle = titleCut
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-[]()")))

        return ParsedMediaFilename(
            cleanTitle: cleanTitle.isEmpty ? raw : cleanTitle,
            releaseYear: releaseYear,
            season: season,
            episode: episode,
            resolution: resolution,
            dynamicRange: dynamicRange,
            videoCodec: videoCodec,
            audioCodec: audioCodec,
            hasZhSub: hasZhSub
        )
    }

    public static func extractInfoHash(from magnetURI: String) -> String? {
        firstGroups(pattern: #"(?i)xt=urn:btih:([a-f0-9]{40}|[a-z2-7]{32})"#, in: magnetURI)?.first?.lowercased()
    }

    /// Detects a bare 40-char hex InfoHash and expands it to a valid `magnet:?` URI.
    public static func expandBareInfoHashIfNeeded(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("magnet:?") { return trimmed }
        if trimmed.count == 40 && trimmed.allSatisfy(\.isHexDigit) {
            return "magnet:?xt=urn:btih:\(trimmed.lowercased())"
        }
        return nil
    }

    private static func replacing(pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func matches(pattern: String, in text: String) -> Bool {
        firstMatchRange(pattern: pattern, in: text) != nil
    }

    private static func firstMatchRange(pattern: String, in text: String) -> Range<String.Index>? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return Range(match.range, in: text)
    }

    private static func firstGroups(pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        var groups: [String] = []
        for idx in 1..<match.numberOfRanges {
            if let r = Range(match.range(at: idx), in: text) {
                groups.append(String(text[r]))
            }
        }
        return groups.isEmpty ? nil : groups
    }
}
