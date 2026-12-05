import Foundation

public struct ResolvedMagnetMetadata: Equatable, Sendable {
    public let infoHash: String
    public let displayName: String
    public let fileSizeBytes: Int64
    public let primaryFileIndex: Int
    public let sourceLabel: String

    public init(
        infoHash: String,
        displayName: String,
        fileSizeBytes: Int64 = 0,
        primaryFileIndex: Int = 0,
        sourceLabel: String
    ) {
        self.infoHash = infoHash
        self.displayName = displayName
        self.fileSizeBytes = fileSizeBytes
        self.primaryFileIndex = primaryFileIndex
        self.sourceLabel = sourceLabel
    }
}

/// Dual-channel metadata resolver for bare magnets lacking `&dn=` display names:
/// 1) Fast HTTPS DHT metadata index lookup (automatically inherits macOS system proxy, works even when UDP is blocked, < 1s).
/// 2) Live Rust `librqbit` BEP 9 peer probe (`POST /api/v1/torrents/probe`) via ephemeral UDP DHT + live trackers.
public enum MagnetMetadataResolver {
    public static func resolveBareMagnet(
        magnetURI: String,
        infoHash: String,
        sidecarClient: SidecarClient?,
        trackers: [String] = []
    ) async -> ResolvedMagnetMetadata? {
        let lowerHash = infoHash.lowercased()

        // Fast Channel 1: HTTPS public DHT metadata archive (< 1s, works behind HTTP/SOCKS system proxy)
        if let fast = await lookupPublicDHTArchive(infoHash: lowerHash) {
            return fast
        }

        // Channel 2: Live P2P BEP 9 probe via Rust librqbit sidecar
        if let client = sidecarClient,
           let probed = try? await client.probeMagnet(magnetURI, trackers: trackers, timeoutSeconds: 18) {
            let candidateName = probed.primaryFileName ?? probed.name
            let resolvedName = (!candidateName.isEmpty && !candidateName.lowercased().hasPrefix("torrent-"))
                ? candidateName
                : probed.name
            if !resolvedName.isEmpty && !resolvedName.lowercased().hasPrefix("torrent-") {
                return ResolvedMagnetMetadata(
                    infoHash: lowerHash,
                    displayName: resolvedName,
                    fileSizeBytes: probed.totalBytes,
                    primaryFileIndex: probed.primaryFileIndex,
                    sourceLabel: "librqbit P2P"
                )
            }
        }

        return nil
    }

    public static func lookupPublicDHTArchive(infoHash: String) async -> ResolvedMagnetMetadata? {
        let clean = infoHash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard clean.count == 40 || clean.count == 32 else { return nil }
        guard let url = URL(string: "https://zh.btdig.com/\(clean)") else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 8.0
        req.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15", forHTTPHeaderField: "User-Agent")

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8) else {
            return nil
        }

        return parseBTDigHTML(html, infoHash: clean)
    }

    /// Deterministic HTML parser for public DHT archive metadata pages (`btdig.com/<hash>`).
    /// Prefers the primary video file (`fa-file-video-o`) over noisy torrent folder names.
    public static func parseBTDigHTML(_ html: String, infoHash: String) -> ResolvedMagnetMetadata? {
        var displayName: String? = nil

        // 1. Prefer actual video filename entry (`fa fa-file-video-o`)
        let videoPattern = #"fa-file-video-o[^>]*>\s*<span[^>]*>([^<]+)</span>"#
        if let match = firstGroup(pattern: videoPattern, in: html) {
            let trimmed = decodeEntities(match).trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                displayName = trimmed
            }
        }

        // 2. Fallback to folder name (`fa fa-folder-open`)
        if displayName == nil {
            let folderPattern = #"fa-folder-open[^>]*>\s*<span[^>]*>([^<]+)</span>"#
            if let match = firstGroup(pattern: folderPattern, in: html) {
                let trimmed = decodeEntities(match).trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    displayName = trimmed
                }
            }
        }

        // 3. Fallback to <title> tag (stripping site suffix)
        if displayName == nil, let titleRaw = firstGroup(pattern: #"<title>([^<]+)</title>"#, in: html) {
            var cleaned = decodeEntities(titleRaw).trimmingCharacters(in: .whitespacesAndNewlines)
            for suffix in [" 种子", " Torrent", " torrent", " 토렌트", " - BTDig"] {
                if cleaned.hasSuffix(suffix) {
                    cleaned = String(cleaned.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            if !cleaned.isEmpty && !cleaned.lowercased().contains("btdig") {
                displayName = cleaned
            }
        }

        guard let finalName = displayName, !finalName.isEmpty else { return nil }

        // Extract human-readable size (e.g. "5.78 GB" or "5.78&#xA0;GB")
        let normalizedHTML = html
            .replacingOccurrences(of: "&#xA0;", with: " ")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        let sizeBytes = extractFileSizeBytes(from: normalizedHTML)

        return ResolvedMagnetMetadata(
            infoHash: infoHash,
            displayName: finalName,
            fileSizeBytes: sizeBytes,
            primaryFileIndex: 0,
            sourceLabel: "DHT 公共索引"
        )
    }

    public static func extractFileSizeBytes(from text: String) -> Int64 {
        let pattern = #"(\d+(?:\.\d+)?)\s*(TB|TiB|GB|GiB|MB|MiB|KB|KiB)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let valR = Range(match.range(at: 1), in: text),
              let unitR = Range(match.range(at: 2), in: text),
              let value = Double(text[valR]) else {
            return 0
        }
        let unit = text[unitR].uppercased()
        let multiplier: Double
        switch unit {
        case "TB", "TIB": multiplier = 1_099_511_627_776
        case "GB", "GIB": multiplier = 1_073_741_824
        case "MB", "MIB": multiplier = 1_048_576
        case "KB", "KIB": multiplier = 1_024
        default: multiplier = 1
        }
        return Int64(value * multiplier)
    }

    private static func firstGroup(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let r = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r])
    }

    private static func decodeEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}
