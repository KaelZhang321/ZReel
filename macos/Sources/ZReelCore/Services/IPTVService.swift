import Foundation

/// Standard M3U/M3U8 IPTV playlist parser + XMLTV EPG guide parser.
/// Copyright-neutral: ships with zero hardcoded channels; users import their own M3U/XMLTV subscriptions.
public enum IPTVService {
    public static func fetchM3UChannels(from urlString: String) async throws -> [IPTVChannel] {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw ZReelError.invalidParameter("IPTV 订阅地址必须为有效的 http(s):// M3U 链接")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15.0
        req.setValue("ZReel/1.6", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("拉取 IPTV M3U 列表失败（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw ZReelError.invalidParameter("M3U 文件编码无法解析")
        }
        let channels = parseM3U(text)
        guard !channels.isEmpty else {
            throw ZReelError.invalidParameter("M3U 列表中未解析到有效直播频道")
        }
        return channels
    }

    public static func fetchXMLTV(from urlString: String) async throws -> [String: [EPGProgram]] {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw ZReelError.invalidParameter("EPG 地址必须为有效的 http(s):// XMLTV 链接")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20.0
        req.setValue("ZReel/1.6", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("拉取 XMLTV EPG 节目单失败（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）")
        }
        return parseXMLTV(data)
    }

    // MARK: - Pure M3U / M3U8 Parser

    public static func parseM3U(_ content: String) -> [IPTVChannel] {
        var channels: [IPTVChannel] = []
        var seenIds = Set<String>()

        var pendingName: String?
        var pendingGroup = "未分组"
        var pendingLogo: String?
        var pendingTvgId = ""

        let lines = content.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line.uppercased().hasPrefix("#EXTINF:") {
                pendingTvgId = extractAttribute("tvg-id", from: line)
                    ?? extractAttribute("tvg-name", from: line)
                    ?? ""
                pendingLogo = extractAttribute("tvg-logo", from: line)
                let grp = extractAttribute("group-title", from: line)?.trimmingCharacters(in: .whitespacesAndNewlines)
                pendingGroup = (grp?.isEmpty == false) ? grp! : "未分组"

                if let commaIdx = line.lastIndex(of: ",") {
                    let after = String(line[line.index(after: commaIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    pendingName = after.isEmpty ? nil : after
                } else {
                    pendingName = nil
                }
            } else if line.hasPrefix("#") {
                continue
            } else if let lower = line.lowercased() as String?,
                      lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("rtmp://") || lower.hasPrefix("rtsp://") {
                let name = pendingName ?? URL(string: line)?.deletingPathExtension().lastPathComponent ?? "直播频道"
                let ch = IPTVChannel(
                    name: name,
                    groupTitle: pendingGroup,
                    logoURL: pendingLogo,
                    tvgId: pendingTvgId,
                    streamURL: line,
                    isFavorite: false
                )
                if seenIds.insert(ch.id).inserted {
                    channels.append(ch)
                }
                pendingName = nil
                pendingGroup = "未分组"
                pendingLogo = nil
                pendingTvgId = ""
            }
        }
        return channels
    }

    private static func extractAttribute(_ key: String, from line: String) -> String? {
        let pattern = #"(?i)\#(key)\s*=\s*"([^"]*)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(line.startIndex..., in: line)
        guard let match = regex.firstMatch(in: line, range: range),
              let valRange = Range(match.range(at: 1), in: line) else {
            return nil
        }
        let value = String(line[valRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    // MARK: - Pure XMLTV EPG Parser

    public static func parseXMLTV(_ data: Data) -> [String: [EPGProgram]] {
        let delegate = XMLTVParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.programsByChannel
    }

    /// Parses standard XMLTV timestamps such as `20260401190000 +0800` or `20260401190000`.
    public static func parseXMLTVTimestamp(_ raw: String) -> TimeInterval? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 14 else { return nil }

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        if trimmed.contains("+") || trimmed.contains("-") {
            df.dateFormat = "yyyyMMddHHmmss Z"
            if let d = df.date(from: trimmed) {
                return d.timeIntervalSince1970
            }
            df.dateFormat = "yyyyMMddHHmmssZ"
            if let d = df.date(from: trimmed.replacingOccurrences(of: " ", with: "")) {
                return d.timeIntervalSince1970
            }
        }
        df.timeZone = TimeZone.current
        df.dateFormat = "yyyyMMddHHmmss"
        return df.date(from: String(trimmed.prefix(14)))?.timeIntervalSince1970
    }

    /// Returns the currently airing program and next upcoming program for a channel at `now`.
    public static func currentAndNextProgram(
        for channel: IPTVChannel,
        in epgMap: [String: [EPGProgram]],
        at now: Date = Date()
    ) -> (current: EPGProgram?, next: EPGProgram?) {
        let ts = now.timeIntervalSince1970
        let candidates = epgMap[channel.tvgId]
            ?? epgMap[channel.name]
            ?? epgMap[channel.tvgId.lowercased()]
            ?? epgMap[channel.name.lowercased()]
            ?? []
        guard !candidates.isEmpty else { return (nil, nil) }

        let sorted = candidates.sorted { $0.startTimestamp < $1.startTimestamp }
        let current = sorted.first { $0.startTimestamp <= ts && ts < $0.endTimestamp }
        let next = sorted.first { $0.startTimestamp > ts }
        return (current, next)
    }
}

private final class XMLTVParserDelegate: NSObject, XMLParserDelegate {
    var programsByChannel: [String: [EPGProgram]] = [:]

    private var inProgramme = false
    private var inTitle = false
    private var currentChannel = ""
    private var currentStart: TimeInterval = 0
    private var currentStop: TimeInterval = 0
    private var currentTitle = ""

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let lower = elementName.lowercased()
        if lower == "programme" {
            inProgramme = true
            inTitle = false
            currentChannel = (attributeDict["channel"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            currentStart = IPTVService.parseXMLTVTimestamp(attributeDict["start"] ?? "") ?? 0
            currentStop = IPTVService.parseXMLTVTimestamp(attributeDict["stop"] ?? "") ?? 0
            currentTitle = ""
        } else if inProgramme && lower == "title" {
            inTitle = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inProgramme && inTitle {
            currentTitle += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let lower = elementName.lowercased()
        if lower == "title" {
            inTitle = false
        } else if lower == "programme" {
            inProgramme = false
            let cleanTitle = currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !currentChannel.isEmpty && !cleanTitle.isEmpty && currentStart > 0 && currentStop > currentStart {
                let prog = EPGProgram(
                    channelId: currentChannel,
                    title: cleanTitle,
                    startTimestamp: currentStart,
                    endTimestamp: currentStop
                )
                programsByChannel[currentChannel, default: []].append(prog)
                let loweredKey = currentChannel.lowercased()
                if loweredKey != currentChannel {
                    programsByChannel[loweredKey, default: []].append(prog)
                }
            }
        }
    }
}
