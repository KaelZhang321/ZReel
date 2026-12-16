import Foundation

/// Parses noisy movie/TV filenames and magnet display names into clean titles + technical badges.
public enum MediaFilenameParser {
    public static func parse(_ raw: String) -> ParsedMediaFilename {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip common video extensions
        text = replacing(pattern: #"\.(mkv|mp4|mov|avi|ts|m2ts|wmv|flv|webm|torrent)$"#, in: text, with: "")

        // Strip common unbracketed Chinese site/domain prefixes like:
        // "阳光电影dygod.org.", "阳光电影www.ygdy8.com.", "梦幻天堂·龙网(www.321n.net).", "电影天堂www.dy2018.com."
        text = replacing(
            pattern: #"^(?:阳光电影|电影天堂|最新电影|电影港|66影视|飘花电影|迅雷电影|梦幻天堂[^\s.\[]*|龙网[^\s.\[]*)[\s._\-]*(?:[\(\[【]?(?:https?://)?(?:www\.)?[a-z0-9\-]+\.[a-z]{2,6}[\)\]】]?)[\s._\-]*"#,
            in: text,
            with: ""
        )

        // Strip leading bracketed release-group / site tags like [4KHub], 【阳光电影】, [电影天堂www.dy2018.com], [DBD-Raws]
        // Handle multi-bracket fansub format `[DBD-Raws][花束般的恋爱][1080P]...` by unwrapping the title bracket!
        var strippedLeadingTag = false
        for _ in 0..<3 {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("[") || trimmed.hasPrefix("【") {
                if let groups = firstGroups(pattern: #"^(?:\[([^\]]+)\]|【([^】]+)】)\s*(.*)$"#, in: trimmed) {
                    let tagContent = groups[0]
                    let rest = groups.count > 1 ? groups[1] : ""
                    if !rest.isEmpty && isLeadingReleaseTag(tagContent) {
                        text = rest
                        strippedLeadingTag = true
                        continue
                    } else if strippedLeadingTag && !tagContent.isEmpty && !isLeadingReleaseTag(tagContent) {
                        // e.g. after stripping `[DBD-Raws]`, we now see `[花束般的恋爱][1080P]...` -> unwrap title!
                        text = tagContent + " " + rest
                        break
                    }
                }
            }
            if let parenMatch = firstMatchRange(pattern: #"^\([^\)]*\)\s*"#, in: trimmed),
               parenMatch.lowerBound == trimmed.startIndex,
               parenMatch.upperBound < trimmed.endIndex {
                let inner = String(trimmed[parenMatch])
                if isLeadingReleaseTag(inner) {
                    text = String(trimmed[parenMatch.upperBound...])
                    strippedLeadingTag = true
                    continue
                }
            }
            break
        }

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
        if let seMatch = firstGroups(pattern: #"S(\d{1,2})[\.\s_-]?E(\d{1,3})"#, in: upper), seMatch.count >= 2 {
            season = Int(seMatch[0])
            episode = Int(seMatch[1])
        } else if let seDotMatch = firstGroups(pattern: #"SE(\d{1,2})[\.\s_-](\d{1,3})"#, in: upper), seDotMatch.count >= 2 {
            season = Int(seDotMatch[0])
            episode = Int(seDotMatch[1])
        }

        var releaseYear: Int? = nil
        var yearCutRange: Range<String.Index>? = nil
        if let regex = try? NSRegularExpression(pattern: #"(?:^|[\.\s_\-\(\[一-龥])((?:19|20)\d{2})(?=[\.\s_\-\)\]一-龥]|$)"#, options: []) {
            let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for match in matches {
                if let r = Range(match.range(at: 1), in: text),
                   let fullR = Range(match.range, in: text),
                   let y = Int(text[r]),
                   (1920...2035).contains(y) {
                    // Only treat as release year when it isn't the entire title (e.g. `2049` in `Blade Runner 2049` if followed by another year)
                    releaseYear = y
                    yearCutRange = fullR
                }
            }
        }

        // Compute the EARLIEST cut boundary across release year, episode/season markers,
        // technical resolution/codec markers, and Chinese subtitle/site tags.
        var earliestCut: String.Index? = nil
        if let yr = yearCutRange, yr.lowerBound > text.startIndex {
            // If matched a CJK char before year (e.g. `日本2022`), cut at the year digit or CJK country prefix
            let beforeYear = String(text[..<yr.lowerBound])
            if !beforeYear.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                earliestCut = yr.lowerBound
            }
        }

        let cutPatterns = [
            // Season / Episode codes (S01E03, SE04.24, S01-S14, EP03, E07)
            #"(?i)(?:^|[\.\s_\-\[\(])S\d{1,2}[\.\s_-]?E\d{1,3}"#,
            #"(?i)(?:^|[\.\s_\-\[\(])SE\d{1,2}[\.\s_-]\d{1,3}"#,
            #"(?i)(?:^|[\.\s_\-\[\(])S\d{1,2}\s*[-~～至]\s*S?\d{1,2}"#,
            #"(?i)(?:^|[\.\s_\-\[\(])EP?\d{1,3}(?=[\.\s_\-\]\)]|$)"#,
            #"(?i)(?:^|[\.\s_\-])Season(?:\s*\d{1,2})?(?=[\.\s_\-\]\)]|$)"#,
            // Chinese season / episode / complete-box markers
            #"第\s*(?:\d{1,2}|[一二三四五六七八九十、，,]{1,20})\s*[季部]"#,
            #"第\s*\d{1,3}\s*[集话話]"#,
            #"(?<!\d)\d{1,3}\s*[集话話]"#,
            #"全\s*(?:\d{1,3}|[一二三四五六七八九十]{1,3})\s*[季集部话話]"#,
            // Technical video/audio/resolution markers
            #"(?i)(?:^|[\.\s_\-\[\(])(2160p|1080p|720p|480p|4K|UHD|BluRay|BDRip|BDRemux|BD\d{3,4}P?|HD\d{3,4}P?|WEB-DL|WEBRip|DVDRip|REMUX|H\.?265|H\.?264|HEVC|x265|x264)(?=[\.\s_\-\]\)\p{Han}]|$)"#,
            #"(?i)BD(?:国|日|粤|英|中|双语)"#,
            #"(?i)HD(?:国|日|粤|英|中|双语|\d{3,4})"#,
            // Chinese subtitle & release-site tags
            #"[\[\(【](?:特效)?(?:中英|中字|简繁|简体|繁体|双语|国语|日语|粤语|多版|最新电影|电影天堂|66影视|阳光电影)[^\]\)】]*[\]\)】]?"#,
            #"(?:[\.\s_\-]|^)(?:特效)?(?:中英双字|中英字幕|中文字幕|双语字幕|简英双语|国日三语|国日粤|日语中字|国语中字|中字)"#,
            #"(?:日本|韩国|美国|英国|香港|台湾)(?:19|20)\d{2}"#
        ]

        for pat in cutPatterns {
            if let range = firstMatchRange(pattern: pat, in: text) {
                if range.lowerBound == text.startIndex {
                    // Marker starts right at index 0 (e.g. `S02E01.The.North.Remembers.BDRemux`)
                    earliestCut = text.startIndex
                    break
                }
                if earliestCut == nil || range.lowerBound < earliestCut! {
                    earliestCut = range.lowerBound
                }
            }
        }

        var titleCut = text
        if let cut = earliestCut {
            titleCut = String(text[..<cut])
        }

        // Strip any trailing bracketed/parenthesized edition notes like `(多版)`, `（修正）`, `[1080P]`
        titleCut = replacing(pattern: #"[\[\(【][^\]\)】]*(?:多版|修正|未删减|蓝光|高清|中字|双语|字幕|www\.|\.com|\.net|\.org)[^\]\)】]*[\]\)】]?"#, in: titleCut, with: "")
        // Strip trailing standalone episode zero-padded index like `不死法医01` or `不死法医 01`
        titleCut = replacing(pattern: #"(?<=[\p{Han}])[\s._\-]*0[1-9]$"#, in: titleCut, with: "")

        let cleanTitle = titleCut
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-[]()【】·•")))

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

    private static func isLeadingReleaseTag(_ content: String) -> Bool {
        let lower = content.lowercased()
        let tagHints = [
            "www.", ".com", ".net", ".org", ".me", ".cc", ".cn", ".co", ".tv",
            "raws", "sub", "hub", "frds", "bdrip", "hdremux", "4k", "1080", "2160",
            "电影", "天堂", "阳光", "影视", "字幕", "压制", "人人", "远鉴", "梦幻", "龙网", "最新", "迅雷", "飘花"
        ]
        if tagHints.contains(where: { lower.contains($0) }) { return true }
        // Short ASCII group tag like `[FRDS]`, `[SubHD]`, `[CMCT]`
        if content.count <= 14 && content.unicodeScalars.allSatisfy({ $0.isASCII }) {
            return true
        }
        return false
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
