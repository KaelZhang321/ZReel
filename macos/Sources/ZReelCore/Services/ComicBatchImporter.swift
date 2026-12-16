import AppKit
import CryptoKit
import Foundation

/// Recursively discovers and batch-imports `.zip` / `.cbz` comics from mixed files and folders.
public enum ComicBatchImporter {
    private static let fallbackAccents = ["#C88B55", "#6E95B8", "#B9675B", "#7FA682", "#A983C2"]

    /// Discovers all candidate `.zip` / `.cbz` files from a mix of selected files and folders (recursively).
    public static func discoverArchives(in inputURLs: [URL]) -> (archives: [URL], errors: [String]) {
        let fm = FileManager.default
        var seenPaths = Set<String>()
        var archives: [URL] = []
        var errors: [String] = []

        for rawURL in inputURLs {
            let url = rawURL.standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
                errors.append("路径不存在：\(url.path)")
                continue
            }

            if isDir.boolValue {
                guard let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                    options: [.skipsHiddenFiles],
                    errorHandler: { failedURL, err in
                        errors.append("\(failedURL.lastPathComponent): \(err.localizedDescription)")
                        return true
                    }
                ) else {
                    errors.append("无法遍历目录：\(url.path)")
                    continue
                }

                for case let childURL as URL in enumerator {
                    if childURL.pathComponents.contains("__MACOSX") {
                        continue
                    }
                    let values = try? childURL.resourceValues(forKeys: [.isRegularFileKey])
                    guard values?.isRegularFile == true else { continue }

                    let ext = childURL.pathExtension.lowercased()
                    guard ZipComicArchive.supportedArchiveExtensions.contains(ext) else { continue }
                    let std = childURL.standardizedFileURL
                    if seenPaths.insert(std.path).inserted {
                        archives.append(std)
                    }
                }
            } else {
                let ext = url.pathExtension.lowercased()
                if ZipComicArchive.supportedArchiveExtensions.contains(ext), seenPaths.insert(url.path).inserted {
                    archives.append(url)
                }
            }
        }

        archives.sort { lhs, rhs in
            lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
        }
        return (archives, errors)
    }

    /// Batch imports discovered ZIP/CBZ comics into `LibraryDatabase`, extracting cover thumbnails & ambient colors.
    public static func importComics(
        from inputURLs: [URL],
        database: LibraryDatabase,
        coverCacheDirectory: URL? = nil
    ) throws -> ComicImportReport {
        let discovered = discoverArchives(in: inputURLs)
        var errors = discovered.errors
        let existingURIs = try database.existingSourceURIs()
        let existingCount = try database.fetchAllMedia(mediaType: .comic).count

        if let coverCacheDirectory {
            try FileManager.default.createDirectory(at: coverCacheDirectory, withIntermediateDirectories: true)
        }

        var imported: [MediaItem] = []
        var skippedDuplicates = 0
        var skippedNonComics = 0

        for archiveURL in discovered.archives {
            let path = archiveURL.path
            if existingURIs.contains(path) {
                skippedDuplicates += 1
                continue
            }

            do {
                let archive = try ZipComicArchive.open(at: archiveURL)
                guard !archive.pages.isEmpty else {
                    skippedNonComics += 1
                    continue
                }

                let stableId = "comic-\(sha1Prefix(path))"
                let title = cleanComicTitle(from: archiveURL)
                let folderName = archiveURL.deletingLastPathComponent().lastPathComponent
                let year = extractYear(from: archiveURL.lastPathComponent) ?? Calendar.current.component(.year, from: Date())
                let frameNumber = existingCount + imported.count + 1
                let frameCode = String(format: "C%02d", frameNumber)
                var accent = fallbackAccents[(frameNumber - 1) % fallbackAccents.count]

                var posterURLString: String? = nil
                if let coverCacheDirectory, let coverData = try? archive.extractCoverData() {
                    let coverExt = (archive.pages[0].fileName as NSString).pathExtension.lowercased()
                    let safeExt = coverExt.isEmpty ? "jpg" : coverExt
                    let target = coverCacheDirectory.appendingPathComponent("\(stableId).\(safeExt)")
                    try? coverData.write(to: target, options: .atomic)
                    posterURLString = target.absoluteString
                    if let nsImg = NSImage(data: coverData),
                       let extracted = PosterDiskCache.extractDominantAccentHex(from: nsImg) {
                        accent = extracted
                    }
                }

                let source = MediaSource(
                    id: "src-\(stableId)",
                    mediaId: stableId,
                    sourceType: .zipComic,
                    displayName: archiveURL.lastPathComponent,
                    uri: path,
                    fileIndex: 0,
                    fileSize: archive.fileSize,
                    resolution: "\(archive.pages.count) 页",
                    dynamicRange: "SDR",
                    videoCodec: "ZIP",
                    audioCodec: "",
                    hasZhSub: false,
                    peersCount: 0,
                    isAvailable: true
                )

                let overview = "本地 ZIP 漫画归档 · 共 \(archive.pages.count) 页（\(source.formattedSize)），所属目录：\(folderName)。支持单页/双页/条漫免解压直读与自动页码断点记忆。"

                let item = MediaItem(
                    id: stableId,
                    frameCode: frameCode,
                    mediaType: .comic,
                    title: title,
                    originalTitle: archiveURL.lastPathComponent,
                    releaseYear: year,
                    runtimeMinutes: 0,
                    director: folderName,
                    seriesName: folderName,
                    pageCount: archive.pages.count,
                    overview: overview,
                    accentHex: accent,
                    posterURL: posterURLString,
                    backdropURL: posterURLString,
                    matchConfidence: 100,
                    sources: [source],
                    activity: UserActivity(
                        mediaId: stableId,
                        isFavorite: false,
                        watchStatus: .none,
                        userRating: 0,
                        notes: "",
                        progressSeconds: 0,
                        durationSeconds: Double(archive.pages.count)
                    )
                )

                try database.upsertMediaItem(item)
                imported.append(item)
            } catch {
                errors.append("\(archiveURL.lastPathComponent): \(error.localizedDescription)")
            }
        }

        return ComicImportReport(
            scannedArchiveCount: discovered.archives.count,
            importedItems: imported,
            skippedDuplicateCount: skippedDuplicates,
            skippedNonComicCount: skippedNonComics,
            errors: errors
        )
    }

    private static func cleanComicTitle(from url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractYear(from text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"(?:^|[\.\s_\-\(\[【])((?:19|20)\d{2})(?:[\.\s_\-\)\]】]|$)"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text),
              let year = Int(text[range]),
              (1950...2035).contains(year)
        else { return nil }
        return year
    }

    private static func sha1Prefix(_ text: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(text.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
