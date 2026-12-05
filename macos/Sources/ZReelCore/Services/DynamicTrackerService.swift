import Foundation

/// Fetches fresh public BitTorrent tracker lists (ngosang/trackerslist `trackers_best.txt`) with 24h in-memory cache
/// and safe built-in fallbacks to improve peer discovery on older/niche magnets.
public actor DynamicTrackerService {
    public static let shared = DynamicTrackerService()

    public static let fallbackTrackers: [String] = [
        "udp://tracker.opentrackr.org:1337/announce",
        "http://tracker.opentrackr.org:1337/announce",
        "udp://open.stealth.si:80/announce",
        "udp://tracker.torrent.eu.org:451/announce",
        "udp://exodus.desync.com:6969/announce",
        "udp://tracker.openbittorrent.com:6969/announce",
        "udp://open.demonii.com:1337/announce",
        "udp://explodie.org:6969/announce",
        "https://tracker.tamersunion.org:443/announce",
        "https://tracker.gbitt.info:443/announce",
        "https://tracker.lilithraws.org:443/announce",
        "http://tracker.bt4g.com:2095/announce"
    ]

    private var cachedTrackers: [String] = []
    private var lastFetchedAt: Date?

    public func activeTrackers() async -> [String] {
        if let last = lastFetchedAt,
           Date().timeIntervalSince(last) < 86_400,
           !cachedTrackers.isEmpty {
            return cachedTrackers
        }

        guard let url = URL(string: "https://raw.githubusercontent.com/ngosang/trackerslist/master/trackers_best.txt") else {
            return Self.fallbackTrackers
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 4.0
        if let (data, resp) = try? await URLSession.shared.data(for: req),
           let http = resp as? HTTPURLResponse,
           (200...299).contains(http.statusCode),
           let raw = String(data: data, encoding: .utf8) {
            let parsed = Self.parseTrackerList(raw)
            if !parsed.isEmpty {
                cachedTrackers = Array(parsed.prefix(20))
                lastFetchedAt = Date()
                return cachedTrackers
            }
        }
        return Self.fallbackTrackers
    }

    public static func parseTrackerList(_ raw: String) -> [String] {
        raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasPrefix("udp://") || $0.hasPrefix("http://") || $0.hasPrefix("https://") }
    }
}
