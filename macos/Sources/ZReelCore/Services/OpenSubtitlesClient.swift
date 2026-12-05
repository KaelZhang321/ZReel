import Foundation

public struct OnlineSubtitleResult: Identifiable, Hashable, Sendable {
    public let id: String
    public let fileId: Int
    public let fileName: String
    public let language: String
    public let downloadCount: Int
    public let isFromTrusted: Bool
    public let hearingImpaired: Bool

    public init(
        id: String,
        fileId: Int,
        fileName: String,
        language: String,
        downloadCount: Int,
        isFromTrusted: Bool = false,
        hearingImpaired: Bool = false
    ) {
        self.id = id
        self.fileId = fileId
        self.fileName = fileName
        self.language = language
        self.downloadCount = downloadCount
        self.isFromTrusted = isFromTrusted
        self.hearingImpaired = hearingImpaired
    }
}

/// Online subtitle matching client supporting OpenSubtitles REST API v1 and official 64-bit file hashing.
public struct OpenSubtitlesClient: Sendable {
    public static let apiBase = URL(string: "https://api.opensubtitles.com/api/v1")!

    public let apiKey: String

    public init(apiKey: String) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isConfigured: Bool { !apiKey.isEmpty }

    /// Official OpenSubtitles 64-bit hash: fileSize + sum(first 64KB LE u64) + sum(last 64KB LE u64).
    public static func computeOpenSubtitlesHash(for fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let chunkSize = 65_536
        guard fileSize >= UInt64(chunkSize) else {
            // For tiny test fixtures, hash full file deterministically
            let data = try Data(contentsOf: fileURL)
            let sum = sumLittleEndianUInt64Chunks(data)
            return String(format: "%016llx", fileSize &+ sum)
        }

        let headData = try handle.read(upToCount: chunkSize) ?? Data()
        try handle.seek(toOffset: fileSize - UInt64(chunkSize))
        let tailData = try handle.read(upToCount: chunkSize) ?? Data()

        let hash = fileSize &+ sumLittleEndianUInt64Chunks(headData) &+ sumLittleEndianUInt64Chunks(tailData)
        return String(format: "%016llx", hash)
    }

    private static func sumLittleEndianUInt64Chunks(_ data: Data) -> UInt64 {
        var total: UInt64 = 0
        let count = data.count / 8
        data.withUnsafeBytes { raw in
            for i in 0..<count {
                let offset = i * 8
                var word: UInt64 = 0
                for b in 0..<8 {
                    word |= UInt64(raw[offset + b]) << (UInt64(b) * 8)
                }
                total = total &+ word
            }
        }
        return total
    }

    public func search(
        query: String? = nil,
        imdbId: String? = nil,
        movieHash: String? = nil,
        languages: String = "zh-cn,zh-tw,en"
    ) async throws -> [OnlineSubtitleResult] {
        guard isConfigured else {
            throw ZReelError.invalidParameter("尚未配置 OpenSubtitles API Key（可在暗房设置中填写免费 Key）")
        }

        var items: [URLQueryItem] = [
            URLQueryItem(name: "languages", value: languages)
        ]
        if let movieHash, !movieHash.isEmpty {
            items.append(URLQueryItem(name: "moviehash", value: movieHash))
        }
        if let imdbId, !imdbId.isEmpty {
            let numeric = imdbId.replacingOccurrences(of: "tt", with: "")
            items.append(URLQueryItem(name: "imdb_id", value: numeric))
        }
        if let query, !query.trimmingCharacters(in: .whitespaces).isEmpty {
            items.append(URLQueryItem(name: "query", value: query))
        }

        var comp = URLComponents(url: Self.apiBase.appendingPathComponent("subtitles"), resolvingAgainstBaseURL: false)!
        comp.queryItems = items

        var req = URLRequest(url: comp.url!)
        req.timeoutInterval = 12.0
        req.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        req.setValue("ZReel v1.0", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw ZReelError.networkError("在线字幕搜索失败（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）")
        }

        return try Self.parseSearchResponse(data)
    }

    public func downloadSubtitle(fileId: Int, suggestedFileName: String) async throws -> URL {
        guard isConfigured else {
            throw ZReelError.invalidParameter("尚未配置 OpenSubtitles API Key")
        }

        var req = URLRequest(url: Self.apiBase.appendingPathComponent("download"))
        req.httpMethod = "POST"
        req.timeoutInterval = 15.0
        req.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        req.setValue("ZReel v1.0", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["file_id": fileId])

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw ZReelError.networkError("获取字幕下载链接失败")
        }

        struct DownloadResponse: Decodable {
            let link: String
            let file_name: String?
        }
        let dl = try JSONDecoder().decode(DownloadResponse.self, from: data)
        guard let linkURL = URL(string: dl.link) else {
            throw ZReelError.networkError("字幕下载链接无效")
        }

        let (subData, _) = try await URLSession.shared.data(from: linkURL)
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ZReel/subtitles", isDirectory: true)
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let finalName = dl.file_name ?? (suggestedFileName.hasSuffix(".srt") ? suggestedFileName : "\(suggestedFileName).srt")
        let target = dir.appendingPathComponent(finalName)
        try subData.write(to: target)
        return target
    }

    public static func parseSearchResponse(_ data: Data) throws -> [OnlineSubtitleResult] {
        struct SubFile: Decodable {
            let file_id: Int
            let file_name: String?
        }
        struct SubAttrs: Decodable {
            let language: String?
            let download_count: Int?
            let from_trusted: Bool?
            let hearing_impaired: Bool?
            let release: String?
            let files: [SubFile]?
        }
        struct SubEntry: Decodable {
            let id: String
            let attributes: SubAttrs
        }
        struct Wrapper: Decodable {
            let data: [SubEntry]
        }

        let decoded = try JSONDecoder().decode(Wrapper.self, from: data)
        return decoded.data.compactMap { entry in
            guard let firstFile = entry.attributes.files?.first else { return nil }
            return OnlineSubtitleResult(
                id: entry.id,
                fileId: firstFile.file_id,
                fileName: firstFile.file_name ?? entry.attributes.release ?? "subtitle-\(firstFile.file_id).srt",
                language: entry.attributes.language ?? "zh",
                downloadCount: entry.attributes.download_count ?? 0,
                isFromTrusted: entry.attributes.from_trusted ?? false,
                hearingImpaired: entry.attributes.hearing_impaired ?? false
            )
        }
    }
}
