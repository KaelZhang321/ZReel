import Compression
import CoreFoundation
import Foundation

public struct ZipComicPageEntry: Identifiable, Hashable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let path: String
    public let fileName: String
    public let compressionMethod: UInt16
    public let compressedSize: UInt64
    public let uncompressedSize: UInt64
    public let localHeaderOffset: UInt64

    public init(
        index: Int,
        path: String,
        fileName: String,
        compressionMethod: UInt16,
        compressedSize: UInt64,
        uncompressedSize: UInt64,
        localHeaderOffset: UInt64
    ) {
        self.index = index
        self.path = path
        self.fileName = fileName
        self.compressionMethod = compressionMethod
        self.compressedSize = compressedSize
        self.uncompressedSize = uncompressedSize
        self.localHeaderOffset = localHeaderOffset
    }
}

/// Zero-dependency, random-access ZIP/CBZ comic reader using FileHandle + Apple Compression (raw deflate).
/// Reads only the Central Directory on open and extracts individual pages on demand without unpacking to disk.
public final class ZipComicArchive: Sendable {
    public static let supportedArchiveExtensions: Set<String> = ["zip", "cbz"]
    public static let supportedImageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "heic", "avif", "bmp"]

    public let fileURL: URL
    public let fileSize: Int64
    public let pages: [ZipComicPageEntry]

    private init(fileURL: URL, fileSize: Int64, pages: [ZipComicPageEntry]) {
        self.fileURL = fileURL
        self.fileSize = fileSize
        self.pages = pages
    }

    public static func open(at url: URL) throws -> ZipComicArchive {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ZReelError.fileNotFound(url.path)
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard fileSize >= 22 else {
            throw ZReelError.invalidParameter("无效的 ZIP 漫画归档（文件过小）：\(url.lastPathComponent)")
        }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let eocd = try locateEOCD(handle: handle, fileSize: UInt64(fileSize))
        try handle.seek(toOffset: eocd.cdOffset)
        guard let cdData = try handle.read(upToCount: Int(eocd.cdSize)), cdData.count == Int(eocd.cdSize) else {
            throw ZReelError.invalidParameter("无法读取 ZIP 中央目录：\(url.lastPathComponent)")
        }

        var rawEntries: [(path: String, fileName: String, method: UInt16, compSize: UInt64, uncompSize: UInt64, localOffset: UInt64)] = []
        var cursor = 0
        let bytes = [UInt8](cdData)

        while cursor + 46 <= bytes.count {
            let sig = readUInt32LE(bytes, offset: cursor)
            guard sig == 0x02014B50 else { break }

            let flags = readUInt16LE(bytes, offset: cursor + 8)
            let method = readUInt16LE(bytes, offset: cursor + 10)
            var compSize = UInt64(readUInt32LE(bytes, offset: cursor + 20))
            var uncompSize = UInt64(readUInt32LE(bytes, offset: cursor + 24))
            let nameLen = Int(readUInt16LE(bytes, offset: cursor + 28))
            let extraLen = Int(readUInt16LE(bytes, offset: cursor + 30))
            let commentLen = Int(readUInt16LE(bytes, offset: cursor + 32))
            var localOffset = UInt64(readUInt32LE(bytes, offset: cursor + 42))

            let nameStart = cursor + 46
            let extraStart = nameStart + nameLen
            let nextEntry = extraStart + extraLen + commentLen
            guard nextEntry <= bytes.count else { break }

            let nameData = Data(bytes[nameStart..<extraStart])
            let path = decodeEntryName(nameData, isUTF8: (flags & 0x0800) != 0)

            // Handle ZIP64 extended information extra field (header ID 0x0001)
            if compSize == 0xFFFF_FFFF || uncompSize == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF {
                parseZip64Extra(
                    bytes: bytes,
                    start: extraStart,
                    length: extraLen,
                    uncompSize: &uncompSize,
                    compSize: &compSize,
                    localOffset: &localOffset
                )
            }

            if isComicImagePath(path) && (method == 0 || method == 8) {
                let fileName = (path as NSString).lastPathComponent
                rawEntries.append((path, fileName, method, compSize, uncompSize, localOffset))
            }

            cursor = nextEntry
        }

        // Natural numeric sort so 2.jpg precedes 10.jpg, and chapter folders remain in natural order
        rawEntries.sort { lhs, rhs in
            lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
        }

        let pages = rawEntries.enumerated().map { idx, item in
            ZipComicPageEntry(
                index: idx,
                path: item.path,
                fileName: item.fileName,
                compressionMethod: item.method,
                compressedSize: item.compSize,
                uncompressedSize: item.uncompSize,
                localHeaderOffset: item.localOffset
            )
        }

        return ZipComicArchive(fileURL: url, fileSize: fileSize, pages: pages)
    }

    public func extractCoverData() throws -> Data? {
        guard !pages.isEmpty else { return nil }
        return try extractPageData(at: 0)
    }

    public func extractPageData(at index: Int) throws -> Data {
        guard index >= 0 && index < pages.count else {
            throw ZReelError.invalidParameter("漫画页码越界：\(index)")
        }
        let page = pages[index]
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        try handle.seek(toOffset: page.localHeaderOffset)
        guard let headerData = try handle.read(upToCount: 30), headerData.count == 30 else {
            throw ZReelError.invalidParameter("无法读取 ZIP 本地文件头")
        }
        let headerBytes = [UInt8](headerData)
        guard Self.readUInt32LE(headerBytes, offset: 0) == 0x04034B50 else {
            throw ZReelError.invalidParameter("ZIP 本地文件头签名损坏")
        }

        let nameLen = UInt64(Self.readUInt16LE(headerBytes, offset: 26))
        let extraLen = UInt64(Self.readUInt16LE(headerBytes, offset: 28))
        let payloadOffset = page.localHeaderOffset + 30 + nameLen + extraLen

        try handle.seek(toOffset: payloadOffset)
        guard let compressed = try handle.read(upToCount: Int(page.compressedSize)),
              compressed.count == Int(page.compressedSize)
        else {
            throw ZReelError.invalidParameter("读取漫画页压缩数据失败：\(page.fileName)")
        }

        switch page.compressionMethod {
        case 0:
            return compressed
        case 8:
            return try inflateRawDeflate(compressed, expectedSize: Int(page.uncompressedSize))
        default:
            throw ZReelError.invalidParameter("不支持的 ZIP 压缩算法（method=\(page.compressionMethod)）")
        }
    }

    // MARK: - Helpers

    private struct EOCDInfo {
        let cdOffset: UInt64
        let cdSize: UInt64
    }

    private static func locateEOCD(handle: FileHandle, fileSize: UInt64) throws -> EOCDInfo {
        let searchWindow = min(fileSize, 65_557)
        let windowStart = fileSize - searchWindow
        try handle.seek(toOffset: windowStart)
        guard let tail = try handle.read(upToCount: Int(searchWindow)) else {
            throw ZReelError.invalidParameter("无法读取 ZIP 尾部目录")
        }
        let bytes = [UInt8](tail)
        guard bytes.count >= 22 else {
            throw ZReelError.invalidParameter("ZIP 文件结构不完整")
        }

        var eocdPos: Int? = nil
        for pos in stride(from: bytes.count - 22, through: 0, by: -1) {
            if readUInt32LE(bytes, offset: pos) == 0x06054B50 {
                let commentLen = Int(readUInt16LE(bytes, offset: pos + 20))
                if pos + 22 + commentLen == bytes.count {
                    eocdPos = pos
                    break
                }
            }
        }

        guard let pos = eocdPos else {
            throw ZReelError.invalidParameter("未找到有效的 ZIP EOCD 记录")
        }

        let cdSize32 = UInt64(readUInt32LE(bytes, offset: pos + 12))
        let cdOffset32 = UInt64(readUInt32LE(bytes, offset: pos + 16))

        // Check ZIP64 EOCD Locator if 32-bit fields overflow
        if (cdSize32 == 0xFFFF_FFFF || cdOffset32 == 0xFFFF_FFFF), pos >= 20 {
            let locPos = pos - 20
            if readUInt32LE(bytes, offset: locPos) == 0x07064B50 {
                let zip64EocdOffset = readUInt64LE(bytes, offset: locPos + 8)
                try handle.seek(toOffset: zip64EocdOffset)
                if let z64Data = try handle.read(upToCount: 56), z64Data.count == 56 {
                    let z64Bytes = [UInt8](z64Data)
                    if readUInt32LE(z64Bytes, offset: 0) == 0x06064B50 {
                        let cdSize64 = readUInt64LE(z64Bytes, offset: 40)
                        let cdOffset64 = readUInt64LE(z64Bytes, offset: 48)
                        return EOCDInfo(cdOffset: cdOffset64, cdSize: cdSize64)
                    }
                }
            }
        }

        return EOCDInfo(cdOffset: cdOffset32, cdSize: cdSize32)
    }

    private static func parseZip64Extra(
        bytes: [UInt8],
        start: Int,
        length: Int,
        uncompSize: inout UInt64,
        compSize: inout UInt64,
        localOffset: inout UInt64
    ) {
        var pos = start
        let end = min(bytes.count, start + length)
        while pos + 4 <= end {
            let headerId = readUInt16LE(bytes, offset: pos)
            let dataSize = Int(readUInt16LE(bytes, offset: pos + 2))
            let fieldStart = pos + 4
            let fieldEnd = fieldStart + dataSize
            guard fieldEnd <= end else { break }

            if headerId == 0x0001 {
                var p = fieldStart
                if uncompSize == 0xFFFF_FFFF, p + 8 <= fieldEnd {
                    uncompSize = readUInt64LE(bytes, offset: p)
                    p += 8
                }
                if compSize == 0xFFFF_FFFF, p + 8 <= fieldEnd {
                    compSize = readUInt64LE(bytes, offset: p)
                    p += 8
                }
                if localOffset == 0xFFFF_FFFF, p + 8 <= fieldEnd {
                    localOffset = readUInt64LE(bytes, offset: p)
                }
                return
            }
            pos = fieldEnd
        }
    }

    private static func isComicImagePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasSuffix("/") else { return false }
        let components = path.split(separator: "/")
        for comp in components {
            let s = String(comp)
            if s == "__MACOSX" || s.hasPrefix(".") {
                return false
            }
        }
        let ext = (path as NSString).pathExtension.lowercased()
        return supportedImageExtensions.contains(ext)
    }

    private static func decodeEntryName(_ data: Data, isUTF8: Bool) -> String {
        if isUTF8, let s = String(data: data, encoding: .utf8) {
            return s
        }
        if let s = String(data: data, encoding: .utf8) {
            return s
        }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let s = String(data: data, encoding: gb18030) {
            return s
        }
        if let s = String(data: data, encoding: .shiftJIS) {
            return s
        }
        return String(data: data, encoding: .isoLatin1) ?? ""
    }

    private func inflateRawDeflate(_ compressed: Data, expectedSize: Int) throws -> Data {
        let bufferSize = max(65_536, min(expectedSize > 0 ? expectedSize + 1024 : 65_536, 4_194_304))
        var destinationBuffer = [UInt8](repeating: 0, count: bufferSize)
        var output = Data(capacity: max(expectedSize, 0))

        try compressed.withUnsafeBytes { rawSrc in
            guard let srcPtr = rawSrc.bindMemory(to: UInt8.self).baseAddress else { return }
            let dummyDst = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
            defer { dummyDst.deallocate() }

            var stream = compression_stream(
                dst_ptr: dummyDst,
                dst_size: 0,
                src_ptr: srcPtr,
                src_size: compressed.count,
                state: nil
            )
            let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
            guard initStatus != COMPRESSION_STATUS_ERROR else {
                throw ZReelError.invalidParameter("无法初始化 Deflate 解码器")
            }
            defer { compression_stream_destroy(&stream) }

            stream.src_ptr = srcPtr
            stream.src_size = compressed.count

            while true {
                let status: compression_status = destinationBuffer.withUnsafeMutableBytes { dstRaw in
                    let dstPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress!
                    stream.dst_ptr = dstPtr
                    stream.dst_size = bufferSize
                    let st = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    let produced = bufferSize - stream.dst_size
                    if produced > 0 {
                        output.append(dstPtr, count: produced)
                    }
                    return st
                }

                if status == COMPRESSION_STATUS_END {
                    break
                } else if status == COMPRESSION_STATUS_ERROR {
                    throw ZReelError.invalidParameter("Deflate 解压数据损坏")
                }
            }
        }
        return output
    }

    private static func readUInt16LE(_ b: [UInt8], offset: Int) -> UInt16 {
        UInt16(b[offset]) | (UInt16(b[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ b: [UInt8], offset: Int) -> UInt32 {
        UInt32(b[offset])
            | (UInt32(b[offset + 1]) << 8)
            | (UInt32(b[offset + 2]) << 16)
            | (UInt32(b[offset + 3]) << 24)
    }

    private static func readUInt64LE(_ b: [UInt8], offset: Int) -> UInt64 {
        UInt64(readUInt32LE(b, offset: offset))
            | (UInt64(readUInt32LE(b, offset: offset + 4)) << 32)
    }
}
