import Foundation

public struct EngineHealth: Codable, Equatable, Sendable {
    public let status: String
    public let engine: String
    public let version: String
    public let librqbitVersion: String?
    public let activeStreams: Int
    public let totalDownloadBytesPerSec: Int64?
    public let cacheDir: String?

    enum CodingKeys: String, CodingKey {
        case status
        case engine
        case version
        case librqbitVersion = "librqbit_version"
        case activeStreams = "active_streams"
        case totalDownloadBytesPerSec = "total_download_bytes_per_sec"
        case cacheDir = "cache_dir"
    }
}

public struct EngineTorrentFile: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let name: String
    public let length: Int64
    public let isVideo: Bool
    public let isSubtitle: Bool

    enum CodingKeys: String, CodingKey {
        case index
        case name
        case length
        case isVideo = "is_video"
        case isSubtitle = "is_subtitle"
    }

    public init(index: Int, name: String, length: Int64, isVideo: Bool, isSubtitle: Bool = false) {
        self.index = index
        self.name = name
        self.length = length
        self.isVideo = isVideo
        self.isSubtitle = isSubtitle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.index = try c.decode(Int.self, forKey: .index)
        self.name = try c.decode(String.self, forKey: .name)
        self.length = try c.decode(Int64.self, forKey: .length)
        self.isVideo = try c.decode(Bool.self, forKey: .isVideo)
        self.isSubtitle = try c.decodeIfPresent(Bool.self, forKey: .isSubtitle) ?? false
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: length, countStyle: .file)
    }
}

public struct CacheStatsResponse: Codable, Equatable, Sendable {
    public let cacheDir: String
    public let usedBytes: Int64
    public let fileCount: Int
    public let torrentCount: Int

    enum CodingKeys: String, CodingKey {
        case cacheDir = "cache_dir"
        case usedBytes = "used_bytes"
        case fileCount = "file_count"
        case torrentCount = "torrent_count"
    }

    public var formattedUsedSize: String {
        ByteCountFormatter.string(fromByteCount: usedBytes, countStyle: .file)
    }
}

public struct CachePruneResponse: Codable, Equatable, Sendable {
    public let freedBytes: Int64
    public let remainingBytes: Int64
    public let removedFiles: Int

    enum CodingKeys: String, CodingKey {
        case freedBytes = "freed_bytes"
        case remainingBytes = "remaining_bytes"
        case removedFiles = "removed_files"
    }

    public var formattedFreedSize: String {
        ByteCountFormatter.string(fromByteCount: freedBytes, countStyle: .file)
    }
}

public struct SaveTorrentFileResponse: Codable, Equatable, Sendable {
    public let savedPath: String
    public let sizeBytes: Int64
    public let linkMode: String

    enum CodingKeys: String, CodingKey {
        case savedPath = "saved_path"
        case sizeBytes = "size_bytes"
        case linkMode = "link_mode"
    }
}

public struct CastGrantResponse: Codable, Equatable, Sendable {
    public let castToken: String
    public let lanPort: Int
    public let streamPath: String
    public let infoHash: String
    public let fileIndex: Int

    enum CodingKeys: String, CodingKey {
        case castToken = "cast_token"
        case lanPort = "lan_port"
        case streamPath = "stream_path"
        case infoHash = "info_hash"
        case fileIndex = "file_index"
    }
}

public struct ProbeTorrentResponse: Codable, Equatable, Sendable {
    public let infoHash: String
    public let name: String
    public let totalBytes: Int64
    public let primaryFileIndex: Int
    public let primaryFileName: String?
    public let files: [EngineTorrentFile]

    enum CodingKeys: String, CodingKey {
        case infoHash = "info_hash"
        case name
        case totalBytes = "total_bytes"
        case primaryFileIndex = "primary_file_index"
        case primaryFileName = "primary_file_name"
        case files
    }
}

public struct EngineTorrentResponse: Codable, Equatable, Sendable {
    public let id: Int?
    public let infoHash: String
    public let name: String
    public let state: String
    public let streamURL: String
    public let primaryFileIndex: Int
    public let peers: Int
    public let seeders: Int
    public let downloadBytesPerSec: Int64
    public let uploadBytesPerSec: Int64
    public let progressBytes: Int64
    public let totalBytes: Int64
    public let finished: Bool
    public let bufferedRanges: [[Double]]
    public let files: [EngineTorrentFile]
    public let statusMessage: String?
    public let errorMessage: String?
    public let trackersCount: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case infoHash = "info_hash"
        case name
        case state
        case streamURL = "stream_url"
        case primaryFileIndex = "primary_file_index"
        case peers
        case seeders
        case downloadBytesPerSec = "download_bytes_per_sec"
        case uploadBytesPerSec = "upload_bytes_per_sec"
        case progressBytes = "progress_bytes"
        case totalBytes = "total_bytes"
        case finished
        case bufferedRanges = "buffered_ranges"
        case files
        case statusMessage = "status_message"
        case errorMessage = "error_message"
        case trackersCount = "trackers_count"
    }

    public var formattedDownloadSpeed: String {
        Self.formatSpeed(downloadBytesPerSec)
    }

    public var formattedUploadSpeed: String {
        Self.formatSpeed(uploadBytesPerSec)
    }

    public var progressRatio: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(progressBytes) / Double(totalBytes)))
    }

    public static func formatSpeed(_ bytesPerSec: Int64) -> String {
        let kb = Double(bytesPerSec) / 1024.0
        if kb >= 1024.0 {
            return String(format: "%.1f MB/s", kb / 1024.0)
        } else if kb >= 1.0 {
            return String(format: "%.0f KB/s", kb)
        } else {
            return "\(bytesPerSec) B/s"
        }
    }
}

/// HTTP client talking to the local Rust `zreel-engine` (librqbit) sidecar bound strictly to 127.0.0.1.
public struct SidecarClient: Sendable {
    /// Dedicated proxy-free session so localhost 127.0.0.1 traffic never touches macOS HTTP/SOCKS proxy rules.
    private static let localSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForResource = 300
        return URLSession(configuration: cfg)
    }()

    public let port: Int
    public let baseURL: URL
    public let bearerToken: String

    public init(port: Int = 19527, bearerToken: String = "") {
        self.port = port
        self.baseURL = URL(string: "http://127.0.0.1:\(port)")!
        self.bearerToken = bearerToken
    }

    public func streamURL(infoHash: String, fileIndex: Int = 0) -> URL {
        var components = URLComponents(url: baseURL.appendingPathComponent("stream/\(infoHash)/\(fileIndex)"), resolvingAgainstBaseURL: false)!
        if !bearerToken.isEmpty {
            components.queryItems = [URLQueryItem(name: "token", value: bearerToken)]
        }
        return components.url!
    }

    /// Builds a localhost Rust HLS M3U8 ad-stripping & header-injecting proxy URL for AVPlayer.
    public func hlsProxyURL(
        for upstreamURL: URL,
        adFilter: Bool = true,
        referer: String? = nil,
        userAgent: String? = nil
    ) -> URL {
        var components = URLComponents(url: baseURL.appendingPathComponent("api/v1/hls/proxy"), resolvingAgainstBaseURL: false)!
        var items: [URLQueryItem] = [
            URLQueryItem(name: "url", value: upstreamURL.absoluteString),
            URLQueryItem(name: "ad_filter", value: adFilter ? "true" : "false")
        ]
        if let referer, !referer.isEmpty {
            items.append(URLQueryItem(name: "referer", value: referer))
        }
        if let userAgent, !userAgent.isEmpty {
            items.append(URLQueryItem(name: "ua", value: userAgent))
        }
        if !bearerToken.isEmpty {
            items.append(URLQueryItem(name: "token", value: bearerToken))
        }
        components.queryItems = items
        return components.url ?? upstreamURL
    }

    public func checkHealth() async throws -> EngineHealth {
        var req = URLRequest(url: baseURL.appendingPathComponent("health"))
        req.timeoutInterval = 2.5
        applyAuth(to: &req)
        let (data, resp) = try await Self.localSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw ZReelError.sidecarUnavailable("Sidecar 健康检查未通过")
        }
        return try JSONDecoder().decode(EngineHealth.self, from: data)
    }

    public func listTorrents() async throws -> [EngineTorrentResponse] {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/v1/torrents"))
        req.timeoutInterval = 4.0
        applyAuth(to: &req)
        let (data, resp) = try await Self.localSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw ZReelError.sidecarUnavailable("无法拉取任务列表")
        }
        return try JSONDecoder().decode([EngineTorrentResponse].self, from: data)
    }

    public func getTorrent(idOrHash: String) async throws -> EngineTorrentResponse {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/v1/torrents/\(idOrHash)"))
        req.timeoutInterval = 4.0
        applyAuth(to: &req)
        let (data, resp) = try await Self.localSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw ZReelError.sidecarUnavailable("无法获取种子实时状态")
        }
        return try JSONDecoder().decode(EngineTorrentResponse.self, from: data)
    }

    public func submitMagnet(
        _ magnetURI: String,
        trackers: [String] = [],
        asyncInit: Bool = false
    ) async throws -> EngineTorrentResponse {
        struct Payload: Encodable {
            let magnet: String
            let trackers: [String]?
            let async_init: Bool
        }
        var req = URLRequest(url: baseURL.appendingPathComponent("api/v1/torrents"))
        req.httpMethod = "POST"
        req.timeoutInterval = asyncInit ? 15.0 : 55.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(to: &req)
        req.httpBody = try JSONEncoder().encode(
            Payload(
                magnet: magnetURI,
                trackers: trackers.isEmpty ? nil : trackers,
                async_init: asyncInit
            )
        )

        let (data, resp) = try await Self.localSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP 错误"
            throw ZReelError.sidecarUnavailable("无法提交磁力任务至 Rust 引擎：\(msg)")
        }
        return try JSONDecoder().decode(EngineTorrentResponse.self, from: data)
    }

    /// Downloads a small subtitle file from an active torrent stream to a temporary local file for bilingual rendering.
    public func downloadSubtitleFile(
        infoHash: String,
        fileIndex: Int,
        suggestedFilename: String
    ) async throws -> URL {
        var req = URLRequest(url: streamURL(infoHash: infoHash, fileIndex: fileIndex))
        req.timeoutInterval = 25.0
        applyAuth(to: &req)
        let (data, resp) = try await Self.localSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode), !data.isEmpty else {
            throw ZReelError.sidecarUnavailable("无法从种子流提取外挂字幕")
        }
        let safeName = URL(fileURLWithPath: suggestedFilename).lastPathComponent
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ZReelSubtitles", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let outURL = dir.appendingPathComponent("\(infoHash.prefix(8))-\(fileIndex)-\(safeName)")
        try data.write(to: outURL, options: .atomic)
        return outURL
    }

    /// Pure BEP 9 metadata probe (`POST /api/v1/torrents/probe`) via DHT + UDP/HTTP/HTTPS trackers
    /// without downloading video bytes to disk. Ideal for resolving bare magnets lacking `&dn=`.
    public func probeMagnet(
        _ magnetURI: String,
        trackers: [String] = [],
        timeoutSeconds: Int = 18
    ) async throws -> ProbeTorrentResponse {
        struct Payload: Encodable {
            let magnet: String
            let trackers: [String]?
            let timeout_secs: Int
        }
        var req = URLRequest(url: baseURL.appendingPathComponent("api/v1/torrents/probe"))
        req.httpMethod = "POST"
        req.timeoutInterval = TimeInterval(timeoutSeconds + 6)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(to: &req)
        req.httpBody = try JSONEncoder().encode(
            Payload(
                magnet: magnetURI,
                trackers: trackers.isEmpty ? nil : trackers,
                timeout_secs: timeoutSeconds
            )
        )

        let (data, resp) = try await Self.localSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "探测超时"
            throw ZReelError.sidecarUnavailable(msg)
        }
        return try JSONDecoder().decode(ProbeTorrentResponse.self, from: data)
    }

    public func submitTorrentData(_ torrentData: Data, trackers: [String] = []) async throws -> EngineTorrentResponse {
        struct Payload: Encodable {
            let torrent_base64: String
            let trackers: [String]?
        }
        var req = URLRequest(url: baseURL.appendingPathComponent("api/v1/torrents"))
        req.httpMethod = "POST"
        req.timeoutInterval = 55.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(to: &req)
        req.httpBody = try JSONEncoder().encode(
            Payload(
                torrent_base64: torrentData.base64EncodedString(),
                trackers: trackers.isEmpty ? nil : trackers
            )
        )

        let (data, resp) = try await Self.localSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP 错误"
            throw ZReelError.sidecarUnavailable("无法提交种子文件至 Rust 引擎：\(msg)")
        }
        return try JSONDecoder().decode(EngineTorrentResponse.self, from: data)
    }

    public func deleteTorrent(idOrHash: String, deleteFiles: Bool = false) async throws {
        var components = URLComponents(url: baseURL.appendingPathComponent("api/v1/torrents/\(idOrHash)"), resolvingAgainstBaseURL: false)!
        if deleteFiles {
            components.queryItems = [URLQueryItem(name: "delete_files", value: "true")]
        }
        var req = URLRequest(url: components.url!)
        req.httpMethod = "DELETE"
        req.timeoutInterval = 5.0
        applyAuth(to: &req)
        let (_, resp) = try await Self.localSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.sidecarUnavailable("移除种子任务失败")
        }
    }

    public func fetchCacheStats() async throws -> CacheStatsResponse {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/v1/cache/stats"))
        req.timeoutInterval = 4.0
        applyAuth(to: &req)
        let (data, resp) = try await Self.localSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw ZReelError.sidecarUnavailable("无法读取缓存统计")
        }
        return try JSONDecoder().decode(CacheStatsResponse.self, from: data)
    }

    public func pruneCache(maxBytes: Int64) async throws -> CachePruneResponse {
        struct Payload: Encodable { let max_bytes: Int64 }
        var req = URLRequest(url: baseURL.appendingPathComponent("api/v1/cache/prune"))
        req.httpMethod = "POST"
        req.timeoutInterval = 15.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(to: &req)
        req.httpBody = try JSONEncoder().encode(Payload(max_bytes: maxBytes))
        let (data, resp) = try await Self.localSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw ZReelError.sidecarUnavailable("执行 LRU 缓存清理失败")
        }
        return try JSONDecoder().decode(CachePruneResponse.self, from: data)
    }

    public func saveTorrentFileToLibrary(
        idOrHash: String,
        fileIndex: Int,
        destinationDir: String
    ) async throws -> SaveTorrentFileResponse {
        struct Payload: Encodable {
            let file_index: Int
            let destination_dir: String
        }
        var req = URLRequest(url: baseURL.appendingPathComponent("api/v1/torrents/\(idOrHash)/save"))
        req.httpMethod = "POST"
        req.timeoutInterval = 60.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(to: &req)
        req.httpBody = try JSONEncoder().encode(Payload(file_index: fileIndex, destination_dir: destinationDir))
        let (data, resp) = try await Self.localSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "保存失败"
            throw ZReelError.sidecarUnavailable("保存到本地片库失败：\(msg)")
        }
        return try JSONDecoder().decode(SaveTorrentFileResponse.self, from: data)
    }

    public func grantLanCast(infoHash: String, fileIndex: Int) async throws -> CastGrantResponse {
        struct Payload: Encodable {
            let info_hash: String
            let file_index: Int
        }
        var req = URLRequest(url: baseURL.appendingPathComponent("api/v1/cast/grant"))
        req.httpMethod = "POST"
        req.timeoutInterval = 5.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(to: &req)
        req.httpBody = try JSONEncoder().encode(Payload(info_hash: infoHash, file_index: fileIndex))
        let (data, resp) = try await Self.localSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw ZReelError.sidecarUnavailable("无法开启局域网投屏只读通道")
        }
        return try JSONDecoder().decode(CastGrantResponse.self, from: data)
    }

    public func grantLanFileCast(filePath: String) async throws -> CastGrantResponse {
        struct Payload: Encodable {
            let file_path: String
        }
        var req = URLRequest(url: baseURL.appendingPathComponent("api/v1/cast/grant-file"))
        req.httpMethod = "POST"
        req.timeoutInterval = 5.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(to: &req)
        req.httpBody = try JSONEncoder().encode(Payload(file_path: filePath))
        let (data, resp) = try await Self.localSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP 错误"
            throw ZReelError.sidecarUnavailable("无法开启本地文件局域网投屏通道：\(msg)")
        }
        return try JSONDecoder().decode(CastGrantResponse.self, from: data)
    }

    /// Consumes real-time Server-Sent Events (`GET /api/v1/events`) pushed by the Rust sidecar.
    public func streamEvents() -> AsyncThrowingStream<[EngineTorrentResponse], Error> {
        let baseURL = self.baseURL
        let token = self.bearerToken
        return AsyncThrowingStream { continuation in
            let task = Task {
                var req = URLRequest(url: baseURL.appendingPathComponent("api/v1/events"))
                req.timeoutInterval = 300
                req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                if !token.isEmpty {
                    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                }
                do {
                    let (bytes, resp) = try await Self.localSession.bytes(for: req)
                    guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                        throw ZReelError.sidecarUnavailable("SSE 实时事件流握手失败")
                    }
                    let decoder = JSONDecoder()
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        if line.hasPrefix("data:") {
                            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                            if let data = payload.data(using: .utf8),
                               let list = try? decoder.decode([EngineTorrentResponse].self, from: data) {
                                continuation.yield(list)
                            }
                        }
                    }
                    continuation.finish()
                } catch {
                    if !Task.isCancelled {
                        continuation.finish(throwing: error)
                    } else {
                        continuation.finish()
                    }
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func revokeLanCast() async throws {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/v1/cast/revoke"))
        req.httpMethod = "DELETE"
        req.timeoutInterval = 4.0
        applyAuth(to: &req)
        let (_, resp) = try await Self.localSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.sidecarUnavailable("关闭局域网投屏通道失败")
        }
    }

    private func applyAuth(to request: inout URLRequest) {
        if !bearerToken.isEmpty {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
    }
}
