import Foundation

/// Parsed classification of a 115 Cloud Drive link pasted by the user.
public enum Cloud115LinkKind: Equatable, Sendable {
    /// A 115 file pick_code (e.g. `115://pickcode/abc123...` or `https://115.com/?...pickcode=...`)
    case pickCode(String)
    /// A direct HTTP/HTTPS playable video or HLS `.m3u8` URL (e.g. `115cdn.com`, Alist/OpenList/CloudDrive 115 link)
    case directStream(URL, suggestedFilename: String?)
    /// A 115 share link (`https://115.com/s/<shareCode>?password=<pwd>`)
    case shareLink(shareCode: String, receiveCode: String?)
}

public struct Cloud115AccountInfo: Equatable, Sendable {
    public let uid: String
    public let displayName: String
    public let isVIP: Bool

    public init(uid: String, displayName: String, isVIP: Bool = false) {
        self.uid = uid
        self.displayName = displayName
        self.isVIP = isVIP
    }
}

public struct Cloud115OfflineSign: Equatable, Sendable {
    public let uid: String
    public let sign: String
    public let time: Int64

    public init(uid: String, sign: String, time: Int64) {
        self.uid = uid
        self.sign = sign
        self.time = time
    }
}

public struct Cloud115OfflineAddResult: Equatable, Sendable {
    public let infoHash: String?
    public let name: String
    public let alreadyExisted: Bool
    public let message: String

    public init(infoHash: String?, name: String, alreadyExisted: Bool = false, message: String) {
        self.infoHash = infoHash
        self.name = name
        self.alreadyExisted = alreadyExisted
        self.message = message
    }
}

public struct Cloud115OfflineTask: Identifiable, Equatable, Sendable {
    public var id: String { infoHash.isEmpty ? "\(name)-\(addTime)" : infoHash }
    public let infoHash: String
    public let name: String
    public let sizeBytes: Int64
    public let percentDone: Double
    /// 115 status codes: 0 = downloading, 1 = failed/illegal, 2 = completed
    public let status: Int
    public let fileId: String
    public let wpPathId: String
    public let deleteFileId: String
    public let addTime: Int64

    public var isCompleted: Bool {
        status == 2 || percentDone >= 99.9
    }

    public var statusLabel: String {
        if isCompleted { return "已完成" }
        if status == 1 { return "失败" }
        return String(format: "离线中 %.0f%%", percentDone)
    }

    public var formattedSize: String {
        sizeBytes > 0 ? ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file) : "计算中"
    }

    public init(
        infoHash: String,
        name: String,
        sizeBytes: Int64,
        percentDone: Double,
        status: Int,
        fileId: String,
        wpPathId: String = "",
        deleteFileId: String = "",
        addTime: Int64 = 0
    ) {
        self.infoHash = infoHash
        self.name = name
        self.sizeBytes = sizeBytes
        self.percentDone = percentDone
        self.status = status
        self.fileId = fileId
        self.wpPathId = wpPathId
        self.deleteFileId = deleteFileId
        self.addTime = addTime
    }
}

public struct Cloud115FileItem: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { pickCode.isEmpty ? fileId : pickCode }
    public let fileId: String
    public let categoryId: String
    public let pickCode: String
    public let name: String
    public let sizeBytes: Int64
    public let isDirectory: Bool
    public let isVideo: Bool

    public var formattedSize: String {
        sizeBytes > 0 ? ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file) : ""
    }

    public init(
        fileId: String,
        categoryId: String,
        pickCode: String,
        name: String,
        sizeBytes: Int64,
        isDirectory: Bool,
        isVideo: Bool
    ) {
        self.fileId = fileId
        self.categoryId = categoryId
        self.pickCode = pickCode
        self.name = name
        self.sizeBytes = sizeBytes
        self.isDirectory = isDirectory
        self.isVideo = isVideo
    }
}

public struct Cloud115ResolvedStream: Equatable, Sendable {
    public let streamURL: URL
    public let headers: [String: String]
    public let fileName: String
    public let durationSeconds: Double?
    public let qualityLabel: String

    public init(
        streamURL: URL,
        headers: [String: String],
        fileName: String,
        durationSeconds: Double? = nil,
        qualityLabel: String = "115 云端直链"
    ) {
        self.streamURL = streamURL
        self.headers = headers
        self.fileName = fileName
        self.durationSeconds = durationSeconds
        self.qualityLabel = qualityLabel
    }
}

public struct Cloud115ScannedVideo: Equatable, Hashable, Sendable {
    public let file: Cloud115FileItem
    public let folderPath: [String]

    public init(file: Cloud115FileItem, folderPath: [String]) {
        self.file = file
        self.folderPath = folderPath
    }
}

public struct Cloud115GroupedEpisode: Equatable, Hashable, Sendable {
    public let seasonNumber: Int
    public let episodeNumber: Int
    public let file: Cloud115FileItem

    public init(seasonNumber: Int, episodeNumber: Int, file: Cloud115FileItem) {
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.file = file
    }
}

public struct Cloud115GroupedIngestEntry: Equatable, Hashable, Sendable {
    public let title: String
    public let releaseYear: Int?
    public let mediaType: MediaType
    public let primaryFile: Cloud115FileItem
    public let episodes: [Cloud115GroupedEpisode]

    public var seasonCount: Int {
        Set(episodes.map(\.seasonNumber)).count
    }

    public init(
        title: String,
        releaseYear: Int?,
        mediaType: MediaType,
        primaryFile: Cloud115FileItem,
        episodes: [Cloud115GroupedEpisode]
    ) {
        self.title = title
        self.releaseYear = releaseYear
        self.mediaType = mediaType
        self.primaryFile = primaryFile
        self.episodes = episodes
    }
}

/// 115 Cloud Drive integration service:
/// - Syncs `magnet:?` URIs to 115 Cloud Offline Download (`add_task_url`)
/// - Queries 115 offline task lists & cloud directory video files
/// - Resolves playable HLS/HTTPS streams from 115 `pickcode` or direct 115 CDN / WebDAV links
public actor Cloud115Service {
    public static let shared = Cloud115Service()

    public static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private static let videoExtensions: Set<String> = [
        "mp4", "mkv", "mov", "m4v", "avi", "ts", "m2ts", "webm", "flv", "wmv", "rmvb", "m3u8"
    ]

    public init() {}

    // MARK: - Pure Parsers (Unit-Testable)

    /// Extracts numeric UID prefix from a 115 Cookie string (`UID=12345678_A1_...`).
    public static func extractUID(from cookie: String) -> String? {
        for part in cookie.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("uid=") {
                let rawVal = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
                let digits = rawVal.split(separator: "_").first.map(String.init) ?? rawVal
                if !digits.isEmpty, digits.allSatisfy(\.isNumber) {
                    return digits
                }
            }
        }
        return nil
    }

    /// Returns true if the string looks like a 115 link, pickcode URI, or 115 CDN direct media URL.
    public static func isRecognized115Input(_ input: String) -> Bool {
        parse115Link(input) != nil
    }

    /// Parses user input into a structured `Cloud115LinkKind`:
    /// - `115://pickcode/<pc>`
    /// - `https://115.com/...?pickcode=<pc>` or `https://v.anxia.com/?pickcode=<pc>`
    /// - `https://115.com/s/<shareCode>?password=<pwd>` / `https://115cdn.com/s/<shareCode>`
    /// - Direct playable HTTP/HTTPS URLs (`115cdn.com`, `cdnfdfs.115.com`, `.m3u8`, `.mp4`, `.mkv`, Alist/CloudDrive links)
    public static func parse115Link(_ rawInput: String) -> Cloud115LinkKind? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        // 1. Internal canonical scheme: 115://pickcode/<pc>
        if lower.hasPrefix("115://pickcode/") {
            let pc = String(trimmed.dropFirst("115://pickcode/".count))
                .split(separator: "?").first.map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !pc.isEmpty {
                return .pickCode(pc)
            }
        }

        // 2. HTTP(S) URLs
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https") {
            let host = (url.host ?? "").lowercased()
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)

            // Check explicit pickcode query parameter
            if let pc = comps?.queryItems?.first(where: {
                let n = $0.name.lowercased()
                return n == "pickcode" || n == "pick_code"
            })?.value, !pc.isEmpty {
                return .pickCode(pc)
            }

            // 115 share link: https://115.com/s/<code > or https://115cdn.com/s/<code > or anxia.com/s/<code >
            if (host.contains("115.com") || host.contains("115cdn.com") || host.contains("anxia.com")),
               url.path.hasPrefix("/s/") {
                let shareCode = String(url.path.dropFirst(3))
                    .split(separator: "/").first.map(String.init) ?? ""
                if !shareCode.isEmpty {
                    let pwd = comps?.queryItems?.first(where: {
                        let n = $0.name.lowercased()
                        return n == "password" || n == "receive_code" || n == "pwd"
                    })?.value
                    return .shareLink(shareCode: shareCode, receiveCode: pwd)
                }
            }

            // Direct playable media / 115 CDN / Alist / OpenList stream URL
            let ext = url.pathExtension.lowercased()
            let is115CDN = host.contains("115cdn") || host.contains("cdnfdfs.115.com") || host.contains("115.com")
            let looksPlayable = videoExtensions.contains(ext) || lower.contains(".m3u8") || lower.contains("/d/") || is115CDN
            if looksPlayable && !(host == "115.com" && url.path.count <= 1) {
                let suggested = url.lastPathComponent.isEmpty ? nil : url.lastPathComponent.removingPercentEncoding
                return .directStream(url, suggestedFilename: suggested)
            }
        }

        // 3. Bare pickcode (15-24 lowercase/alphanumeric chars, not a 40-char hex InfoHash)
        if trimmed.count >= 15 && trimmed.count <= 24,
           trimmed.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
           !trimmed.allSatisfy({ $0.isHexDigit }) {
            return .pickCode(trimmed)
        }

        return nil
    }

    public static func canonicalPickCodeURI(_ pickCode: String) -> String {
        "115://pickcode/\(pickCode)"
    }

    // MARK: - JSON Response Parsers (Unit-Testable)

    public static func parseOfflineSignResponse(_ data: Data, fallbackUID: String?) throws -> Cloud115OfflineSign {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ZReelError.networkError("115 离线签名响应格式异常（请检查 Cookie 是否有效）")
        }
        if let state = obj["state"] as? Bool, !state {
            let msg = (obj["error_msg"] as? String) ?? (obj["errMsg"] as? String) ?? "115 登录态已失效，请重新粘贴 Cookie"
            throw ZReelError.networkError(msg)
        }
        let sign = (obj["sign"] as? String) ?? ""
        let timeVal: Int64
        if let n = obj["time"] as? Int64 {
            timeVal = n
        } else if let n = obj["time"] as? Int {
            timeVal = Int64(n)
        } else if let s = obj["time"] as? String, let parsed = Int64(s) {
            timeVal = parsed
        } else {
            timeVal = Int64(Date().timeIntervalSince1970)
        }
        let uid = (obj["uid"] as? String)
            ?? (obj["uid"] as? Int).map(String.init)
            ?? fallbackUID
            ?? ""
        guard !sign.isEmpty, !uid.isEmpty else {
            throw ZReelError.networkError("未获取到 115 离线签名或 UID，请确认 Cookie 包含有效的 UID / CID / SEID")
        }
        return Cloud115OfflineSign(uid: uid, sign: sign, time: timeVal)
    }

    public static func parseOfflineAddResponse(_ data: Data, fallbackName: String) throws -> Cloud115OfflineAddResult {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ZReelError.networkError("115 离线响应解析失败")
        }
        let state = (obj["state"] as? Bool) ?? false
        let errCode = (obj["errcode"] as? Int) ?? (obj["errno"] as? Int) ?? 0
        let errMsg = (obj["error_msg"] as? String) ?? (obj["errMsg"] as? String) ?? ""
        let infoHash = obj["info_hash"] as? String
        let name = (obj["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackName

        if state {
            return Cloud115OfflineAddResult(
                infoHash: infoHash,
                name: name,
                alreadyExisted: false,
                message: "已同步至 115 网盘离线下载：\(name)"
            )
        }
        // 10008 = task already exists in 115 offline list (treat as synced!)
        if errCode == 10008 || errMsg.contains("已存在") {
            return Cloud115OfflineAddResult(
                infoHash: infoHash,
                name: name,
                alreadyExisted: true,
                message: "115 离线列表中已存在该任务，正在检查云端文件..."
            )
        }
        if errCode == 911 {
            throw ZReelError.networkError("115 触发风控验证（911），请先在内置浏览器或 115 App 完成一次账号验证后重试")
        }
        throw ZReelError.networkError(errMsg.isEmpty ? "115 添加离线失败（错误码 \(errCode)）" : "115 离线失败：\(errMsg)")
    }

    public static func parseOfflineTasksResponse(_ data: Data) throws -> [Cloud115OfflineTask] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ZReelError.networkError("115 离线任务列表响应异常")
        }
        if let state = obj["state"] as? Bool, !state {
            let msg = (obj["error_msg"] as? String) ?? "获取 115 离线列表失败（请检查 Cookie）"
            throw ZReelError.networkError(msg)
        }
        let rawTasks = (obj["tasks"] as? [[String: Any]]) ?? []
        return rawTasks.compactMap { item in
            let name = (item["name"] as? String) ?? ""
            guard !name.isEmpty else { return nil }
            let hash = ((item["info_hash"] as? String) ?? "").lowercased()
            let size = int64Value(item["size"])
            let pct = doubleValue(item["percentDone"])
            let status = Int(int64Value(item["status"]))
            let fileId = stringValue(item["file_id"])
            let wpPathId = stringValue(item["wp_path_id"])
            let delId = stringValue(item["delete_file_id"])
            let addTime = int64Value(item["add_time"])
            return Cloud115OfflineTask(
                infoHash: hash,
                name: name,
                sizeBytes: size,
                percentDone: pct,
                status: status,
                fileId: fileId,
                wpPathId: wpPathId,
                deleteFileId: delId,
                addTime: addTime
            )
        }
    }

    public static func parseFilesResponse(_ data: Data) throws -> [Cloud115FileItem] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ZReelError.networkError("115 目录文件响应异常")
        }
        if let state = obj["state"] as? Bool, !state {
            let msg = (obj["error"] as? String) ?? (obj["error_msg"] as? String) ?? "读取 115 文件列表失败"
            throw ZReelError.networkError(msg)
        }
        let rows = (obj["data"] as? [[String: Any]]) ?? []
        return rows.compactMap { row in
            let name = (row["n"] as? String) ?? ""
            guard !name.isEmpty else { return nil }
            let fid = stringValue(row["fid"])
            let cid = stringValue(row["cid"])
            let pc = (row["pc"] as? String) ?? ""
            let size = int64Value(row["s"])
            let isDir = fid.isEmpty
            let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
            let isVideo = !isDir && (videoExtensions.contains(ext) || int64Value(row["iv"]) == 1)
            return Cloud115FileItem(
                fileId: isDir ? cid : fid,
                categoryId: cid,
                pickCode: pc,
                name: name,
                sizeBytes: size,
                isDirectory: isDir,
                isVideo: isVideo
            )
        }
    }

    public static func parseVideoStreamResponse(
        _ data: Data,
        cookie: String,
        userAgent: String
    ) throws -> Cloud115ResolvedStream {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ZReelError.networkError("115 视频播放接口响应格式异常")
        }
        if let state = obj["state"] as? Bool, !state {
            let msg = (obj["error_msg"] as? String) ?? (obj["msg"] as? String) ?? "115 视频流尚未就绪或 Cookie 已失效"
            throw ZReelError.networkError(msg)
        }
        let fileName = (obj["file_name"] as? String) ?? "115 云端影片.mp4"
        let duration = doubleValue(obj["play_long"])

        // Prefer highest-quality HLS URL in `video_url` (or `definition_list` / `file_url` fallback)
        var urlString = (obj["video_url"] as? String) ?? ""
        var quality = "115 原画 HLS"
        if urlString.isEmpty, let fileURL = obj["file_url"] as? String {
            urlString = fileURL
            quality = "115 源文件直链"
        }
        if urlString.isEmpty, let dataObj = obj["data"] as? [String: Any], let fileURL = dataObj["file_url"] as? String {
            urlString = fileURL
            quality = "115 源文件直链"
        }
        guard let streamURL = URL(string: urlString), !urlString.isEmpty else {
            throw ZReelError.networkError("该 115 视频正在云端转码或未返回可用播放地址")
        }

        let headers = buildPlaybackHeaders(cookie: cookie, userAgent: userAgent)
        return Cloud115ResolvedStream(
            streamURL: streamURL,
            headers: headers,
            fileName: fileName,
            durationSeconds: duration > 0 ? duration : nil,
            qualityLabel: quality
        )
    }

    public static func buildPlaybackHeaders(cookie: String, userAgent: String) -> [String: String] {
        var headers: [String: String] = [
            "User-Agent": userAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? defaultUserAgent : userAgent,
            "Referer": "https://115.com/"
        ]
        let cleanedCookie = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedCookie.isEmpty {
            headers["Cookie"] = cleanedCookie
        }
        return headers
    }

    // MARK: - Live Network API Calls

    public func verifyAccount(cookie: String, userAgent: String = Cloud115Service.defaultUserAgent) async throws -> Cloud115AccountInfo {
        let cleaned = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw ZReelError.invalidParameter("请先填写 115 网盘 Cookie（含 UID / CID / SEID）")
        }
        // 1. Validate offline sign endpoint (proves offline API access works!)
        let sign = try await fetchOfflineSign(cookie: cleaned, userAgent: userAgent)

        // 2. Fetch display name from my.115.com nav endpoint (best-effort)
        var displayName = "115 用户 \(sign.uid)"
        var isVIP = false
        if let url = URL(string: "https://my.115.com/?ct=ajax&ac=nav") {
            var req = makeRequest(url: url, cookie: cleaned, userAgent: userAgent)
            req.timeoutInterval = 8.0
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let info = obj["data"] as? [String: Any] {
                if let name = info["user_name"] as? String, !name.isEmpty {
                    displayName = name
                }
                if let vip = info["vip"] as? Int, vip > 0 {
                    isVIP = true
                }
            }
        }
        return Cloud115AccountInfo(uid: sign.uid, displayName: displayName, isVIP: isVIP)
    }

    public func fetchOfflineSign(cookie: String, userAgent: String = Cloud115Service.defaultUserAgent) async throws -> Cloud115OfflineSign {
        guard let url = URL(string: "https://115.com/?ct=offline&ac=space&_=\(Int(Date().timeIntervalSince1970))") else {
            throw ZReelError.invalidParameter("无效的 115 签名地址")
        }
        var req = makeRequest(url: url, cookie: cookie, userAgent: userAgent)
        req.timeoutInterval = 12.0
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("无法连接 115 离线签名接口")
        }
        return try Self.parseOfflineSignResponse(data, fallbackUID: Self.extractUID(from: cookie))
    }

    public func addOfflineMagnet(
        _ magnetURI: String,
        cookie: String,
        targetCID: String = "",
        userAgent: String = Cloud115Service.defaultUserAgent
    ) async throws -> Cloud115OfflineAddResult {
        let cleanedCookie = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedCookie.isEmpty else {
            throw ZReelError.invalidParameter("请先在设置中配置 115 网盘 Cookie")
        }
        let sign = try await fetchOfflineSign(cookie: cleanedCookie, userAgent: userAgent)
        guard let url = URL(string: "https://115.com/web/lixian/?ct=lixian&ac=add_task_url") else {
            throw ZReelError.invalidParameter("无效的 115 离线提交地址")
        }

        var params: [(String, String)] = [
            ("url", magnetURI),
            ("uid", sign.uid),
            ("sign", sign.sign),
            ("time", "\(sign.time)")
        ]
        let trimmedCID = targetCID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCID.isEmpty && trimmedCID != "0" {
            params.append(("wp_path_id", trimmedCID))
        }

        var req = makeRequest(url: url, cookie: cleanedCookie, userAgent: userAgent)
        req.httpMethod = "POST"
        req.timeoutInterval = 15.0
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = formEncode(params).data(using: .utf8)

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("提交 115 离线任务请求失败")
        }
        let fallbackName = MediaFilenameParser.parse(magnetURI).cleanTitle
        return try Self.parseOfflineAddResponse(data, fallbackName: fallbackName)
    }

    public func fetchOfflineTasks(
        cookie: String,
        page: Int = 1,
        userAgent: String = Cloud115Service.defaultUserAgent
    ) async throws -> [Cloud115OfflineTask] {
        let cleanedCookie = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedCookie.isEmpty else {
            throw ZReelError.invalidParameter("请先在设置中配置 115 网盘 Cookie")
        }
        let sign = try await fetchOfflineSign(cookie: cleanedCookie, userAgent: userAgent)
        guard let url = URL(string: "https://115.com/web/lixian/?ct=lixian&ac=task_lists") else {
            throw ZReelError.invalidParameter("无效的 115 离线列表地址")
        }
        var req = makeRequest(url: url, cookie: cleanedCookie, userAgent: userAgent)
        req.httpMethod = "POST"
        req.timeoutInterval = 15.0
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = formEncode([
            ("page", "\(max(1, page))"),
            ("uid", sign.uid),
            ("sign", sign.sign),
            ("time", "\(sign.time)")
        ]).data(using: .utf8)

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("获取 115 离线列表失败")
        }
        return try Self.parseOfflineTasksResponse(data)
    }

    public func listFiles(
        inFolderCID cid: String = "0",
        offset: Int = 0,
        limit: Int = 100,
        cookie: String,
        userAgent: String = Cloud115Service.defaultUserAgent
    ) async throws -> [Cloud115FileItem] {
        let cleanedCookie = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedCookie.isEmpty else {
            throw ZReelError.invalidParameter("请先在设置中配置 115 网盘 Cookie")
        }
        let safeCID = cid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "0" : cid
        var comps = URLComponents(string: "https://webapi.115.com/files")!
        comps.queryItems = [
            URLQueryItem(name: "aid", value: "1"),
            URLQueryItem(name: "cid", value: safeCID),
            URLQueryItem(name: "o", value: "user_ptime"),
            URLQueryItem(name: "asc", value: "0"),
            URLQueryItem(name: "offset", value: "\(max(0, offset))"),
            URLQueryItem(name: "show_dir", value: "1"),
            URLQueryItem(name: "limit", value: "\(min(1150, max(1, limit)))"),
            URLQueryItem(name: "snap", value: "0"),
            URLQueryItem(name: "natsort", value: "1"),
            URLQueryItem(name: "record_open_time", value: "1"),
            URLQueryItem(name: "format", value: "json")
        ]
        var req = makeRequest(url: comps.url!, cookie: cleanedCookie, userAgent: userAgent)
        req.timeoutInterval = 15.0
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("读取 115 网盘目录失败")
        }
        return try Self.parseFilesResponse(data)
    }

    /// Lists all items in a single 115 folder using automatic pagination (`offset += 100`).
    public func listAllFilesInFolder(
        cid: String,
        cookie: String,
        userAgent: String = Cloud115Service.defaultUserAgent
    ) async throws -> [Cloud115FileItem] {
        var all: [Cloud115FileItem] = []
        var offset = 0
        let pageSize = 100
        for _ in 0..<25 {
            try Task.checkCancellation()
            let batch = try await listFiles(
                inFolderCID: cid,
                offset: offset,
                limit: pageSize,
                cookie: cookie,
                userAgent: userAgent
            )
            all.append(contentsOf: batch)
            if batch.count < pageSize { break }
            offset += pageSize
            try? await Task.sleep(for: .milliseconds(160))
        }
        return all
    }

    /// Recursively scans a 115 Cloud Drive folder (BFS up to `maxDepth`) and collects all playable video files
    /// along with their ancestor folder names for accurate multi-season TV & movie grouping.
    public func scanFolderVideosRecursive(
        rootCID: String,
        rootName: String,
        maxDepth: Int = 6,
        maxVideos: Int = 2000,
        cookie: String,
        userAgent: String = Cloud115Service.defaultUserAgent,
        onProgress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async throws -> [Cloud115ScannedVideo] {
        var queue: [(cid: String, path: [String], depth: Int)] = [
            (rootCID, rootName.isEmpty ? [] : [rootName], 0)
        ]
        var visitedCIDs = Set<String>([rootCID])
        var collected: [Cloud115ScannedVideo] = []
        var foldersScanned = 0

        while !queue.isEmpty && collected.count < maxVideos {
            try Task.checkCancellation()
            let current = queue.removeFirst()
            foldersScanned += 1
            let folderLabel = current.path.last ?? "根目录"
            onProgress?(foldersScanned, collected.count, folderLabel)

            let items = try await listAllFilesInFolder(
                cid: current.cid,
                cookie: cookie,
                userAgent: userAgent
            )

            for item in items {
                if item.isDirectory {
                    if current.depth < maxDepth,
                       !item.fileId.isEmpty,
                       visitedCIDs.insert(item.fileId).inserted {
                        queue.append((item.fileId, current.path + [item.name], current.depth + 1))
                    }
                } else if item.isVideo && !item.pickCode.isEmpty {
                    let lower = item.name.lowercased()
                    if lower.contains("sample") || lower.contains("trailer") { continue }
                    if item.sizeBytes > 0 && item.sizeBytes < 5_000_000 { continue }
                    collected.append(Cloud115ScannedVideo(file: item, folderPath: current.path))
                    if collected.count >= maxVideos { break }
                }
            }

            if !queue.isEmpty {
                try? await Task.sleep(for: .milliseconds(180))
            }
        }
        onProgress?(foldersScanned, collected.count, rootName)
        return collected
    }

    /// Pure grouper: aggregates multi-season TV episodes into ONE series entry per show while keeping standalone movies separate.
    public static func groupScannedVideos(_ scanned: [Cloud115ScannedVideo]) -> [Cloud115GroupedIngestEntry] {
        var tvBuckets: [String: (title: String, year: Int?, episodes: [Cloud115GroupedEpisode])] = [:]
        var tvOrder: [String] = []
        var movieEntries: [Cloud115GroupedIngestEntry] = []

        for item in scanned {
            let file = item.file
            let parsed = MediaFilenameParser.parse(file.name)
            let se = EpisodeOrderingService.extractSeasonAndEpisode(from: file.name, folderPath: item.folderPath)
            let inferred = EpisodeOrderingService.inferSeriesTitleAndYear(filename: file.name, folderPath: item.folderPath)
            let displayTitle = inferred.title.isEmpty ? (parsed.cleanTitle.isEmpty ? file.name : parsed.cleanTitle) : inferred.title
            let year = inferred.releaseYear ?? parsed.releaseYear

            if let se {
                let key = normalizeGroupKey(displayTitle)
                if tvBuckets[key] == nil {
                    tvOrder.append(key)
                    tvBuckets[key] = (title: displayTitle, year: year, episodes: [])
                } else if tvBuckets[key]?.year == nil, let year {
                    tvBuckets[key]?.year = year
                }
                let ep = Cloud115GroupedEpisode(seasonNumber: se.season, episodeNumber: se.episode, file: file)
                // Deduplicate identical pickCode or exact (season, episode) keeping larger file
                if let existingIdx = tvBuckets[key]?.episodes.firstIndex(where: {
                    $0.file.pickCode == file.pickCode || ($0.seasonNumber == se.season && $0.episodeNumber == se.episode)
                }) {
                    if let existing = tvBuckets[key]?.episodes[existingIdx], file.sizeBytes > existing.file.sizeBytes {
                        tvBuckets[key]?.episodes[existingIdx] = ep
                    }
                } else {
                    tvBuckets[key]?.episodes.append(ep)
                }
            } else {
                movieEntries.append(Cloud115GroupedIngestEntry(
                    title: displayTitle,
                    releaseYear: year,
                    mediaType: .movie,
                    primaryFile: file,
                    episodes: []
                ))
            }
        }

        var result: [Cloud115GroupedIngestEntry] = []
        for key in tvOrder {
            guard let bucket = tvBuckets[key], !bucket.episodes.isEmpty else { continue }
            let sortedEps = bucket.episodes.sorted {
                if $0.seasonNumber != $1.seasonNumber { return $0.seasonNumber < $1.seasonNumber }
                if $0.episodeNumber != $1.episodeNumber { return $0.episodeNumber < $1.episodeNumber }
                return $0.file.name.localizedStandardCompare($1.file.name) == .orderedAscending
            }
            result.append(Cloud115GroupedIngestEntry(
                title: bucket.title,
                releaseYear: bucket.year,
                mediaType: .tv,
                primaryFile: sortedEps[0].file,
                episodes: sortedEps
            ))
        }
        result.append(contentsOf: movieEntries)
        return result
    }

    private static func normalizeGroupKey(_ raw: String) -> String {
        raw.lowercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func searchFiles(
        keyword: String,
        cookie: String,
        userAgent: String = Cloud115Service.defaultUserAgent
    ) async throws -> [Cloud115FileItem] {
        let cleanedCookie = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedCookie.isEmpty, !q.isEmpty else { return [] }
        var comps = URLComponents(string: "https://webapi.115.com/files/search")!
        comps.queryItems = [
            URLQueryItem(name: "search_value", value: q),
            URLQueryItem(name: "fc_mix", value: "0"),
            URLQueryItem(name: "limit", value: "30"),
            URLQueryItem(name: "offset", value: "0"),
            URLQueryItem(name: "format", value: "json")
        ]
        var req = makeRequest(url: comps.url!, cookie: cleanedCookie, userAgent: userAgent)
        req.timeoutInterval = 12.0
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return []
        }
        return (try? Self.parseFilesResponse(data)) ?? []
    }

    /// Finds the largest playable video file for a completed 115 offline task.
    /// Supports both multi-file folder torrents (`file_id` is a folder CID) AND single-file torrents
    /// (`file_id` is the file's own FID inside `wp_path_id` / 云下载).
    public func findPrimaryVideoFile(
        forTask task: Cloud115OfflineTask,
        cookie: String,
        userAgent: String = Cloud115Service.defaultUserAgent
    ) async throws -> Cloud115FileItem? {
        // Tier 1: Treat task.fileId as a folder CID (multi-file torrent)
        if !task.fileId.isEmpty,
           let topFiles = try? await listFiles(inFolderCID: task.fileId, cookie: cookie, userAgent: userAgent),
           !topFiles.isEmpty {
            if let best = topFiles.filter(\.isVideo).max(by: { $0.sizeBytes < $1.sizeBytes }) {
                return best
            }
            for subDir in topFiles.filter(\.isDirectory).prefix(3) {
                if let nested = try? await listFiles(inFolderCID: subDir.fileId, cookie: cookie, userAgent: userAgent),
                   let best = nested.filter(\.isVideo).max(by: { $0.sizeBytes < $1.sizeBytes }) {
                    return best
                }
            }
        }

        // Tier 2: Single-file torrent where task.fileId is a file FID inside task.wpPathId (e.g. 云下载)
        let parentCID = task.wpPathId.isEmpty ? "0" : task.wpPathId
        if let parentFiles = try? await listFiles(inFolderCID: parentCID, cookie: cookie, userAgent: userAgent) {
            if !task.fileId.isEmpty,
               let exact = parentFiles.first(where: { !$0.isDirectory && $0.fileId == task.fileId }) {
                return exact
            }
            if let byName = parentFiles.first(where: { $0.isVideo && $0.name.localizedCaseInsensitiveContains(task.name) }) {
                return byName
            }
            // If task landed in a subfolder with matching name inside wpPathId
            if let matchedDir = parentFiles.first(where: { $0.isDirectory && ($0.fileId == task.fileId || $0.name == task.name) }),
               let dirFiles = try? await listFiles(inFolderCID: matchedDir.fileId, cookie: cookie, userAgent: userAgent),
               let best = dirFiles.filter(\.isVideo).max(by: { $0.sizeBytes < $1.sizeBytes }) {
                return best
            }
        }

        // Tier 3: Search by filename / parsed clean title in 115 drive
        let searchTerms = [
            URL(fileURLWithPath: task.name).deletingPathExtension().lastPathComponent,
            MediaFilenameParser.parse(task.name).cleanTitle
        ].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        for term in searchTerms {
            if let hits = try? await searchFiles(keyword: term, cookie: cookie, userAgent: userAgent) {
                if !task.fileId.isEmpty,
                   let exact = hits.first(where: { $0.isVideo && $0.fileId == task.fileId }) {
                    return exact
                }
                if let best = hits.filter(\.isVideo).max(by: { $0.sizeBytes < $1.sizeBytes }) {
                    return best
                }
            }
        }
        return nil
    }

    /// Resolves a playable HLS/HTTPS stream URL for a 115 `pickCode`.
    /// Tries 115's native HLS video endpoint first (`webapi.115.com/files/video`), then falls back to
    /// direct file download URL (`webapi.115.com/files/download`).
    public func resolvePlayableStream(
        pickCode: String,
        cookie: String,
        userAgent: String = Cloud115Service.defaultUserAgent
    ) async throws -> Cloud115ResolvedStream {
        let cleanedCookie = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedCookie.isEmpty else {
            throw ZReelError.invalidParameter("通过 115 PickCode 播放需要先在设置中配置 115 Cookie")
        }

        // Channel A: 115 Web Video HLS stream (native AVPlayer hardware decoding + instant seek!)
        if let videoEndpoint = URL(string: "https://webapi.115.com/files/video?pickcode=\(pickCode)&share_id=0&local=1") {
            var req = makeRequest(url: videoEndpoint, cookie: cleanedCookie, userAgent: userAgent)
            req.timeoutInterval = 15.0
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let resolved = try? Self.parseVideoStreamResponse(data, cookie: cleanedCookie, userAgent: userAgent) {
                return resolved
            }
        }

        // Channel B: Direct original file URL fallback (works with FFmpegRemuxStreamBridge for 4K MKV!)
        guard let dlEndpoint = URL(string: "https://webapi.115.com/files/download?pickcode=\(pickCode)") else {
            throw ZReelError.invalidParameter("无效的 115 pickcode")
        }
        var dlReq = makeRequest(url: dlEndpoint, cookie: cleanedCookie, userAgent: userAgent)
        dlReq.timeoutInterval = 15.0
        let (data, resp) = try await URLSession.shared.data(for: dlReq)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("无法获取 115 播放直链，请检查 Cookie 是否有效")
        }
        return try Self.parseVideoStreamResponse(data, cookie: cleanedCookie, userAgent: userAgent)
    }

    // MARK: - Helpers

    private func makeRequest(url: URL, cookie: String, userAgent: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue(userAgent.isEmpty ? Self.defaultUserAgent : userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://115.com/", forHTTPHeaderField: "Referer")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        return req
    }

    private func formEncode(_ items: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return items.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
    }

    private static func int64Value(_ raw: Any?) -> Int64 {
        if let v = raw as? Int64 { return v }
        if let v = raw as? Int { return Int64(v) }
        if let v = raw as? Double { return Int64(v) }
        if let s = raw as? String, let v = Int64(s) { return v }
        return 0
    }

    private static func doubleValue(_ raw: Any?) -> Double {
        if let v = raw as? Double { return v }
        if let v = raw as? Int { return Double(v) }
        if let s = raw as? String, let v = Double(s) { return v }
        return 0
    }

    private static func stringValue(_ raw: Any?) -> String {
        if let s = raw as? String { return s }
        if let n = raw as? Int64 { return String(n) }
        if let n = raw as? Int { return String(n) }
        return ""
    }
}
