import Foundation
import zlib

public struct IMDbSyncReport: Equatable, Sendable {
    public let importedRecords: Int
    public let updatedLibraryItems: Int

    public init(importedRecords: Int, updatedLibraryItems: Int) {
        self.importedRecords = importedRecords
        self.updatedLibraryItems = updatedLibraryItems
    }
}

/// Streaming IMDb `title.ratings.tsv.gz` importer:
/// Decompresses in 64KB zlib chunks and flushes 10,000-row batches directly to SQLite,
/// keeping peak RAM under ~15 MB even across >1.5M records.
public enum IMDbOfflineRatingsService {
    public static let officialDatasetURL = URL(string: "https://datasets.imdbws.com/title.ratings.tsv.gz")!

    public static func downloadAndSync(
        into database: LibraryDatabase,
        datasetURL: URL = officialDatasetURL,
        onProgress: (@Sendable (Int) -> Void)? = nil
    ) async throws -> IMDbSyncReport {
        let (tempFileURL, response) = try await URLSession.shared.download(from: datasetURL)
        defer { try? FileManager.default.removeItem(at: tempFileURL) }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ZReelError.networkError("下载 IMDb 离线评分集失败（HTTP \(http.statusCode)）")
        }

        return try importDatasetFile(at: tempFileURL, isGzipped: true, into: database, onProgress: onProgress)
    }

    /// Streams a local `.tsv` or `.tsv.gz` file chunk-by-chunk directly into SQLite.
    public static func importDatasetFile(
        at fileURL: URL,
        isGzipped: Bool,
        into database: LibraryDatabase,
        batchSize: Int = 10_000,
        onProgress: (@Sendable (Int) -> Void)? = nil
    ) throws -> IMDbSyncReport {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var lineAccumulator = Data()
        var batch: [IMDbOfflineRating] = []
        batch.reserveCapacity(batchSize)
        var totalImported = 0
        var sawHeader = false

        func flushLine(_ lineData: Data) throws {
            guard !lineData.isEmpty,
                  let line = String(data: lineData, encoding: .utf8) else { return }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sawHeader {
                sawHeader = true
                if trimmed.hasPrefix("tconst\t") { return }
            }
            guard let row = parseTSVLine(trimmed) else { return }
            batch.append(row)
            if batch.count >= batchSize {
                try database.upsertImdbOfflineRatings(batch)
                totalImported += batch.count
                batch.removeAll(keepingCapacity: true)
                onProgress?(totalImported)
            }
        }

        func consumeChunk(_ bytes: UnsafeBufferPointer<UInt8>) throws {
            var cursor = 0
            while cursor < bytes.count {
                if let nl = bytes[cursor...].firstIndex(of: UInt8(ascii: "\n")) {
                    lineAccumulator.append(contentsOf: bytes[cursor..<nl])
                    try flushLine(lineAccumulator)
                    lineAccumulator.removeAll(keepingCapacity: true)
                    cursor = nl + 1
                } else {
                    lineAccumulator.append(contentsOf: bytes[cursor..<bytes.count])
                    break
                }
            }
        }

        if isGzipped {
            var stream = z_stream()
            let initStatus = inflateInit2_(
                &stream,
                MAX_WBITS + 32,
                ZLIB_VERSION,
                Int32(MemoryLayout<z_stream>.size)
            )
            guard initStatus == Z_OK else {
                throw ZReelError.invalidParameter("zlib inflateInit2 失败 (\(initStatus))")
            }
            defer { inflateEnd(&stream) }

            let outChunkSize = 65_536
            var outBuf = [UInt8](repeating: 0, count: outChunkSize)
            var zlibStatus: Int32 = Z_OK

            while zlibStatus != Z_STREAM_END {
                let inChunk = try handle.read(upToCount: 65_536) ?? Data()
                if inChunk.isEmpty { break }

                try inChunk.withUnsafeBytes { rawIn in
                    guard let inBase = rawIn.bindMemory(to: Bytef.self).baseAddress else { return }
                    stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBase)
                    stream.avail_in = uInt(inChunk.count)

                    while stream.avail_in > 0 && zlibStatus != Z_STREAM_END {
                        var produced = 0
                        outBuf.withUnsafeMutableBytes { rawOut in
                            stream.next_out = rawOut.bindMemory(to: Bytef.self).baseAddress
                            stream.avail_out = uInt(outChunkSize)
                            zlibStatus = inflate(&stream, Z_NO_FLUSH)
                            produced = outChunkSize - Int(stream.avail_out)
                        }
                        if zlibStatus != Z_OK && zlibStatus != Z_STREAM_END && zlibStatus != Z_BUF_ERROR {
                            throw ZReelError.invalidParameter("gzip 流式解压失败（zlib 状态码 \(zlibStatus)）")
                        }
                        if produced > 0 {
                            try outBuf.withUnsafeBufferPointer { bufPtr in
                                let slice = UnsafeBufferPointer(start: bufPtr.baseAddress, count: produced)
                                try consumeChunk(slice)
                            }
                        }
                    }
                }
            }
        } else {
            while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
                try chunk.withUnsafeBytes { raw in
                    let ptr = raw.bindMemory(to: UInt8.self)
                    try consumeChunk(ptr)
                }
            }
        }

        if !lineAccumulator.isEmpty {
            try flushLine(lineAccumulator)
        }
        if !batch.isEmpty {
            try database.upsertImdbOfflineRatings(batch)
            totalImported += batch.count
            onProgress?(totalImported)
        }

        let updated = try database.syncLibraryImdbRatingsFromOfflineIndex()
        return IMDbSyncReport(importedRecords: totalImported, updatedLibraryItems: updated)
    }

    /// Convenience in-memory entrypoint (writes to temp file and runs streaming importer).
    public static func importDatasetData(
        _ data: Data,
        isGzipped: Bool,
        into database: LibraryDatabase,
        batchSize: Int = 10_000,
        onProgress: (@Sendable (Int) -> Void)? = nil
    ) throws -> IMDbSyncReport {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("zreel-imdb-\(UUID().uuidString).\(isGzipped ? "tsv.gz" : "tsv")")
        try data.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        return try importDatasetFile(at: tmp, isGzipped: isGzipped, into: database, batchSize: batchSize, onProgress: onProgress)
    }

    public static func parseTSVLine(_ line: String) -> IMDbOfflineRating? {
        let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return nil }
        let tconst = String(parts[0])
        guard tconst.hasPrefix("tt"),
              let rating = Double(parts[1]),
              let votes = Int(parts[2]) else { return nil }
        return IMDbOfflineRating(tconst: tconst, averageRating: rating, numVotes: votes)
    }
}
