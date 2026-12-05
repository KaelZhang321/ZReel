import Foundation

public struct EngineHealth: Codable, Equatable, Sendable {
    public let status: String
    public let engine: String
    public let version: String
    public let activeStreams: Int

    enum CodingKeys: String, CodingKey {
        case status
        case engine
        case version
        case activeStreams = "active_streams"
    }
}

public struct EngineTorrentResponse: Codable, Equatable, Sendable {
    public let infoHash: String
    public let name: String
    public let streamURL: String
    public let peers: Int
    public let downloadBytesPerSec: Int64

    enum CodingKeys: String, CodingKey {
        case infoHash = "info_hash"
        case name
        case streamURL = "stream_url"
        case peers
        case downloadBytesPerSec = "download_bytes_per_sec"
    }
}

/// HTTP client talking to the local Rust `zreel-engine` sidecar bound strictly to 127.0.0.1.
public struct SidecarClient: Sendable {
    public let baseURL: URL
    public let bearerToken: String

    public init(port: Int = 19527, bearerToken: String = "") {
        self.baseURL = URL(string: "http://127.0.0.1:\(port)")!
        self.bearerToken = bearerToken
    }

    public func streamURL(infoHash: String, fileIndex: Int = 0) -> URL {
        baseURL.appendingPathComponent("stream/\(infoHash)/\(fileIndex)")
    }

    public func checkHealth() async throws -> EngineHealth {
        var req = URLRequest(url: baseURL.appendingPathComponent("health"))
        req.timeoutInterval = 2.0
        applyAuth(to: &req)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw ZReelError.sidecarUnavailable("Sidecar 健康检查未通过")
        }
        return try JSONDecoder().decode(EngineHealth.self, from: data)
    }

    public func submitMagnet(_ magnetURI: String) async throws -> EngineTorrentResponse {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/v1/torrents"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        applyAuth(to: &req)
        req.httpBody = try JSONEncoder().encode(["magnet": magnetURI])

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.sidecarUnavailable("无法提交磁力任务至 Rust 引擎")
        }
        return try JSONDecoder().decode(EngineTorrentResponse.self, from: data)
    }

    private func applyAuth(to request: inout URLRequest) {
        if !bearerToken.isEmpty {
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        }
    }
}
