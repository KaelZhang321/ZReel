import Foundation

public struct SubtitleCue: Equatable, Hashable, Sendable {
    public let startTime: Double
    public let endTime: Double
    public let primaryText: String
    public let secondaryText: String?

    public init(startTime: Double, endTime: Double, primaryText: String, secondaryText: String? = nil) {
        self.startTime = startTime
        self.endTime = endTime
        self.primaryText = primaryText
        self.secondaryText = secondaryText
    }
}

public struct SubtitleTrackDocument: Sendable {
    public let name: String
    public let sourceURL: URL?
    public let cues: [SubtitleCue]

    public init(name: String, sourceURL: URL? = nil, cues: [SubtitleCue]) {
        self.name = name
        self.sourceURL = sourceURL
        self.cues = cues.sorted { $0.startTime < $1.startTime }
    }

    /// Binary-search active cue at a given playback timestamp (seconds).
    public func cue(at time: Double, offsetSeconds: Double = 0) -> SubtitleCue? {
        let target = time + offsetSeconds
        guard !cues.isEmpty else { return nil }
        var low = 0
        var high = cues.count - 1
        var candidate: Int? = nil

        while low <= high {
            let mid = (low + high) / 2
            if cues[mid].startTime <= target {
                candidate = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }

        if let idx = candidate {
            // Walk back slightly in case of overlapping cues
            var cursor = idx
            while cursor >= 0 && target - cues[cursor].startTime < 30.0 {
                let c = cues[cursor]
                if target >= c.startTime && target <= c.endTime {
                    return c
                }
                cursor -= 1
            }
        }
        return nil
    }
}

/// Parses .srt, .vtt, and .ass/.ssa subtitles with UTF-8 / GB18030 / Big5 auto-decoding.
public enum SubtitleParser {
    public static let supportedExtensions: Set<String> = ["srt", "vtt", "ass", "ssa"]

    public static func load(from url: URL) throws -> SubtitleTrackDocument {
        let data = try Data(contentsOf: url)
        let text = decodeText(data)
        let ext = url.pathExtension.lowercased()
        let cues: [SubtitleCue]
        switch ext {
        case "ass", "ssa":
            cues = parseASS(text)
        case "vtt":
            cues = parseVTT(text)
        default:
            cues = parseSRT(text)
        }
        return SubtitleTrackDocument(name: url.lastPathComponent, sourceURL: url, cues: cues)
    }

    public static func parse(content: String, format: String) -> [SubtitleCue] {
        switch format.lowercased() {
        case "ass", "ssa": return parseASS(content)
        case "vtt": return parseVTT(content)
        default: return parseSRT(content)
        }
    }

    /// Discovers external subtitle files sitting next to a local video file.
    public static func discoverAdjacentSubtitles(for videoURL: URL) -> [URL] {
        let dir = videoURL.deletingLastPathComponent()
        let stem = videoURL.deletingPathExtension().lastPathComponent.lowercased()
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return entries.filter { url in
            let ext = url.pathExtension.lowercased()
            guard supportedExtensions.contains(ext) else { return false }
            let name = url.deletingPathExtension().lastPathComponent.lowercased()
            return name == stem || name.hasPrefix(stem + ".") || name.hasPrefix(stem + "_")
        }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    public static func decodeText(_ data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8.replacingOccurrences(of: "\u{FEFF}", with: "")
        }
        if let utf16 = String(data: data, encoding: .utf16) {
            return utf16.replacingOccurrences(of: "\u{FEFF}", with: "")
        }
        // Fallback to GB18030 (common for Chinese .srt/.ass fansubs)
        let gbEncoding = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        if let gb = String(data: data, encoding: gbEncoding) {
            return gb
        }
        let big5Encoding = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.big5.rawValue)
            )
        )
        if let big5 = String(data: data, encoding: big5Encoding) {
            return big5
        }
        return String(decoding: data, as: UTF8.self)
    }

    public static func parseSRT(_ raw: String) -> [SubtitleCue] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [SubtitleCue] = []

        for block in blocks {
            let lines = block
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
            guard let timingIdx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            guard let (start, end) = parseTimingLine(lines[timingIdx]) else { continue }
            let textLines = lines[(timingIdx + 1)...].map(stripHTMLTags).filter { !$0.isEmpty }
            guard !textLines.isEmpty else { continue }

            let (primary, secondary) = splitBilingualLines(textLines)
            cues.append(SubtitleCue(startTime: start, endTime: end, primaryText: primary, secondaryText: secondary))
        }
        return cues
    }

    public static func parseVTT(_ raw: String) -> [SubtitleCue] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let body: String
        if normalized.uppercased().hasPrefix("WEBVTT") {
            if let range = normalized.range(of: "\n\n") {
                body = String(normalized[range.upperBound...])
            } else {
                body = normalized
            }
        } else {
            body = normalized
        }
        return parseSRT(body)
    }

    public static func parseASS(_ raw: String) -> [SubtitleCue] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var inEvents = false
        var startIdx = 1
        var endIdx = 2
        var textIdx = 9
        var cues: [SubtitleCue] = []

        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") && line.hasSuffix("]") {
                inEvents = line.caseInsensitiveCompare("[Events]") == .orderedSame
                continue
            }
            guard inEvents else { continue }
            if line.lowercased().hasPrefix("format:") {
                let cols = line.dropFirst("format:".count)
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                if let s = cols.firstIndex(of: "start") { startIdx = s }
                if let e = cols.firstIndex(of: "end") { endIdx = e }
                if let t = cols.firstIndex(of: "text") { textIdx = t }
                continue
            }
            guard line.lowercased().hasPrefix("dialogue:") else { continue }
            let payload = String(line.dropFirst("dialogue:".count)).trimmingCharacters(in: .whitespaces)
            let parts = splitCommaPreservingTail(payload, maxFields: textIdx + 1)
            guard parts.count > max(startIdx, endIdx, textIdx) else { continue }
            guard let start = parseTimestamp(parts[startIdx]),
                  let end = parseTimestamp(parts[endIdx]) else { continue }

            let cleaned = stripASSTags(parts[textIdx])
            let lines = cleaned
                .replacingOccurrences(of: "\\N", with: "\n")
                .replacingOccurrences(of: "\\n", with: "\n")
                .split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }
            let (primary, secondary) = splitBilingualLines(lines)
            cues.append(SubtitleCue(startTime: start, endTime: end, primaryText: primary, secondaryText: secondary))
        }
        return cues
    }

    private static func splitBilingualLines(_ lines: [String]) -> (String, String?) {
        if lines.count >= 2 {
            return (lines[0], lines[1...].joined(separator: " "))
        }
        return (lines[0], nil)
    }

    private static func parseTimingLine(_ line: String) -> (Double, Double)? {
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2 else { return nil }
        let startStr = parts[0].trimmingCharacters(in: .whitespaces)
        let endStr = parts[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        guard let start = parseTimestamp(startStr), let end = parseTimestamp(endStr), end >= start else {
            return nil
        }
        return (start, end)
    }

    private static func parseTimestamp(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let comps = cleaned.split(separator: ":")
        if comps.count == 3 {
            guard let h = Double(comps[0]), let m = Double(comps[1]), let s = Double(comps[2]) else { return nil }
            return h * 3600 + m * 60 + s
        } else if comps.count == 2 {
            guard let m = Double(comps[0]), let s = Double(comps[1]) else { return nil }
            return m * 60 + s
        }
        return nil
    }

    private static func stripHTMLTags(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"<[^>]+>"#) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func stripASSTags(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\{[^}]*\}"#) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func splitCommaPreservingTail(_ input: String, maxFields: Int) -> [String] {
        guard maxFields > 1 else { return [input] }
        var result: [String] = []
        var currentStart = input.startIndex
        var idx = input.startIndex

        while idx < input.endIndex && result.count < maxFields - 1 {
            if input[idx] == "," {
                result.append(String(input[currentStart..<idx]).trimmingCharacters(in: .whitespaces))
                currentStart = input.index(after: idx)
            }
            idx = input.index(after: idx)
        }
        result.append(String(input[currentStart...]).trimmingCharacters(in: .whitespaces))
        return result
    }
}
