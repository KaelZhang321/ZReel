import Foundation

public struct OMDbRatingsBundle: Equatable, Sendable {
    public let imdbId: String
    public let rottenTomatoesPercent: Double?
    public let metascore: Double?
    public let imdbScore: Double?
    public let imdbVotes: Int?
}

/// Fetches Rotten Tomatoes & Metascore supplementary ratings via OMDb API by `imdb_id`.
public struct OMDbClient: Sendable {
    public let apiKey: String

    public init(apiKey: String) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isConfigured: Bool { !apiKey.isEmpty }

    public func fetchRatings(imdbId: String) async throws -> OMDbRatingsBundle {
        guard isConfigured else {
            throw ZReelError.invalidParameter("尚未配置 OMDb API Key")
        }
        var comp = URLComponents(string: "https://www.omdbapi.com/")!
        comp.queryItems = [
            URLQueryItem(name: "apikey", value: apiKey),
            URLQueryItem(name: "i", value: imdbId)
        ]
        var req = URLRequest(url: comp.url!)
        req.timeoutInterval = 10.0

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw ZReelError.networkError("OMDb 评分请求失败")
        }
        return try Self.parseResponse(data, fallbackImdbId: imdbId)
    }

    public static func parseResponse(_ data: Data, fallbackImdbId: String) throws -> OMDbRatingsBundle {
        struct OMDbRatingEntry: Decodable {
            let Source: String
            let Value: String
        }
        struct OMDbPayload: Decodable {
            let Response: String?
            let imdbID: String?
            let imdbRating: String?
            let imdbVotes: String?
            let Metascore: String?
            let Ratings: [OMDbRatingEntry]?
        }
        let payload = try JSONDecoder().decode(OMDbPayload.self, from: data)
        var rtScore: Double? = nil
        if let rt = payload.Ratings?.first(where: { $0.Source.localizedCaseInsensitiveContains("Rotten Tomatoes") }) {
            let digits = rt.Value.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
            rtScore = Double(digits)
        }
        let meta = payload.Metascore.flatMap { Double($0) }
        let imdbScore = payload.imdbRating.flatMap { Double($0) }
        let imdbVotes = payload.imdbVotes.flatMap { Int($0.replacingOccurrences(of: ",", with: "")) }

        return OMDbRatingsBundle(
            imdbId: payload.imdbID ?? fallbackImdbId,
            rottenTomatoesPercent: rtScore,
            metascore: meta,
            imdbScore: imdbScore,
            imdbVotes: imdbVotes
        )
    }
}
