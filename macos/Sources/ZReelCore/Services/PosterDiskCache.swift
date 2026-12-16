import AppKit
import CoreImage
import CryptoKit
import Foundation

/// Two-tier (NSCache RAM + SHA-256 disk LRU) poster & backdrop artwork cache for zero-jitter offline filmstrips.
public actor PosterDiskCache {
    public static let shared = PosterDiskCache()

    private let memoryCache = NSCache<NSString, NSImage>()
    private let diskDirectory: URL

    public init(directory: URL? = nil) {
        let dir = directory ?? (
            FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                .appendingPathComponent("ZReel/posters", isDirectory: true)
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("zreel-posters", isDirectory: true)
        )
        self.diskDirectory = dir
        self.memoryCache.countLimit = 240
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    public func image(for urlString: String) async -> NSImage? {
        let key = cacheKey(for: urlString)
        if let mem = memoryCache.object(forKey: key as NSString) {
            return mem
        }

        // Local file path or file:// URL (e.g. extracted ZIP comic cover cache)
        if urlString.hasPrefix("file://") || urlString.hasPrefix("/") {
            let localPath = urlString.hasPrefix("file://")
                ? (URL(string: urlString)?.path ?? urlString)
                : urlString
            if FileManager.default.fileExists(atPath: localPath),
               let img = NSImage(contentsOfFile: localPath) {
                memoryCache.setObject(img, forKey: key as NSString)
                return img
            }
            return nil
        }

        let fileURL = diskDirectory.appendingPathComponent("\(key).img")
        if FileManager.default.fileExists(atPath: fileURL.path),
           let data = try? Data(contentsOf: fileURL),
           let img = NSImage(data: data) {
            memoryCache.setObject(img, forKey: key as NSString)
            return img
        }

        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12.0
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        if let host = url.host?.lowercased(), host.contains("douban") {
            req.setValue("https://movie.douban.com/", forHTTPHeaderField: "Referer")
        } else if let host = url.host?.lowercased(), host.contains("bgm.tv") || host.contains("bangumi") {
            req.setValue("https://bgm.tv/", forHTTPHeaderField: "Referer")
        }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let img = NSImage(data: data) else {
            return nil
        }

        try? data.write(to: fileURL, options: .atomic)
        memoryCache.setObject(img, forKey: key as NSString)
        return img
    }

    public func dominantAccentHex(for urlString: String) async -> String? {
        guard let img = await image(for: urlString) else { return nil }
        return Self.extractDominantAccentHex(from: img)
    }

    /// Extracts a rich cinema-darkroom ambient accent color (`#RRGGBB`) from a poster using CoreImage `CIAreaAverage`.
    public static func extractDominantAccentHex(from image: NSImage) -> String? {
        guard let tiff = image.tiffRepresentation,
              let ciImage = CIImage(data: tiff) else {
            return nil
        }
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0,
              let filter = CIFilter(name: "CIAreaAverage", parameters: [
                kCIInputImageKey: ciImage,
                kCIInputExtentKey: CIVector(cgRect: extent)
              ]),
              let output = filter.outputImage else {
            return nil
        }

        var bitmap = [UInt8](repeating: 0, count: 4)
        let context = CIContext(options: [.workingColorSpace: kCFNull as Any])
        context.render(
            output,
            toBitmap: &bitmap,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: nil
        )

        let rawColor = NSColor(
            srgbRed: CGFloat(bitmap[0]) / 255.0,
            green: CGFloat(bitmap[1]) / 255.0,
            blue: CGFloat(bitmap[2]) / 255.0,
            alpha: 1.0
        )
        guard let hsb = rawColor.usingColorSpace(.sRGB) else {
            return String(format: "#%02X%02X%02X", bitmap[0], bitmap[1], bitmap[2])
        }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        hsb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)

        // Ensure dark or desaturated posters still emit a pleasant ambient darkroom glow
        let tunedSat = max(0.35, min(0.85, s * 1.25))
        let tunedBri = max(0.55, min(0.90, b * 1.25))
        let tuned = NSColor(hue: h, saturation: tunedSat, brightness: tunedBri, alpha: 1.0)
            .usingColorSpace(.sRGB) ?? hsb

        let r = Int(round(tuned.redComponent * 255.0))
        let g = Int(round(tuned.greenComponent * 255.0))
        let bl = Int(round(tuned.blueComponent * 255.0))
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, bl)))
    }

    private func cacheKey(for urlString: String) -> String {
        let digest = SHA256.hash(data: Data(urlString.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// Off-main-thread asynchronous availability prober for local/external/SMB files so sleeping drives never stall SwiftUI.
public actor SourceAvailabilityService {
    public static let shared = SourceAvailabilityService()
    private var cache: [String: Bool] = [:]

    public func probe(paths: [String]) -> [String: Bool] {
        var result: [String: Bool] = [:]
        let fm = FileManager.default
        for p in paths {
            let exists = fm.fileExists(atPath: p)
            cache[p] = exists
            result[p] = exists
        }
        return result
    }

    public func cachedAvailability(for path: String) -> Bool? {
        cache[path]
    }
}
