import CryptoKit
import Foundation

public indirect enum BencodeValue: Equatable, Sendable {
    case integer(Int64)
    case bytes(Data)
    case list([BencodeValue])
    case dictionary([String: BencodeValue])

    public var stringValue: String? {
        guard case .bytes(let data) = self else { return nil }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    public var dataValue: Data? {
        guard case .bytes(let data) = self else { return nil }
        return data
    }

    public var intValue: Int64? {
        guard case .integer(let v) = self else { return nil }
        return v
    }

    public var listValue: [BencodeValue]? {
        guard case .list(let l) = self else { return nil }
        return l
    }

    public var dictValue: [String: BencodeValue]? {
        guard case .dictionary(let d) = self else { return nil }
        return d
    }
}

public struct TorrentFileEntry: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let index: Int
    public let path: String
    public let length: Int64

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: length, countStyle: .file)
    }

    public var isVideoCandidate: Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        let videoExts: Set<String> = ["mkv", "mp4", "mov", "avi", "ts", "m2ts", "webm", "wmv", "flv"]
        let lowered = path.lowercased()
        return videoExts.contains(ext) && !lowered.contains("sample") && length >= 10_000_000
    }
}

public struct TorrentInfo: Sendable {
    public let name: String
    public let infoHashHex: String?
    public let infoHashV2Hex: String?
    public let magnetURI: String?
    public let trackers: [String]
    public let isPrivate: Bool
    public let totalSize: Int64
    public let files: [TorrentFileEntry]

    public var formattedTotalSize: String {
        ByteCountFormatter.string(fromByteCount: totalSize, countStyle: .file)
    }

    public var primaryVideoFile: TorrentFileEntry? {
        files.filter(\.isVideoCandidate).max(by: { $0.length < $1.length }) ?? files.max(by: { $0.length < $1.length })
    }
}

public enum BencodeParser {
    public static func decode(_ data: Data) throws -> BencodeValue {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else {
            throw ZReelError.bencodeInvalid("种子数据为空")
        }
        var offset = 0
        var infoRange: Range<Int>? = nil
        return try decodeAt(bytes: bytes, offset: &offset, infoRange: &infoRange)
    }

    public static func parseTorrent(at url: URL) throws -> TorrentInfo {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ZReelError.fileNotFound(url.path)
        }
        let data = try Data(contentsOf: url)
        return try parseTorrent(data: data)
    }

    public static func parseTorrent(data: Data) throws -> TorrentInfo {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else {
            throw ZReelError.bencodeInvalid("种子文件为空")
        }
        var offset = 0
        var infoRange: Range<Int>? = nil
        let root = try decodeAt(bytes: bytes, offset: &offset, infoRange: &infoRange)

        guard let rootDict = root.dictValue, let infoDict = rootDict["info"]?.dictValue else {
            throw ZReelError.bencodeInvalid("缺少有效的 info 字典")
        }

        let name = infoDict["name.utf-8"]?.stringValue
            ?? infoDict["name"]?.stringValue
            ?? "Unnamed Torrent"
        let isPrivate = (infoDict["private"]?.intValue ?? 0) == 1

        var trackers: [String] = []
        var seenTrackers = Set<String>()
        if let announce = rootDict["announce"]?.stringValue, seenTrackers.insert(announce).inserted {
            trackers.append(announce)
        }
        if let announceList = rootDict["announce-list"]?.listValue {
            for tier in announceList {
                for item in tier.listValue ?? [] {
                    if let tr = item.stringValue, seenTrackers.insert(tr).inserted {
                        trackers.append(tr)
                    }
                }
            }
        }

        var infoHashHex: String? = nil
        var infoHashV2Hex: String? = nil
        var magnetURI: String? = nil
        let isV2 = (infoDict["meta version"]?.intValue == 2) || (infoDict["file tree"] != nil)
        if let range = infoRange {
            let infoBytes = Data(bytes[range])
            let sha1 = Insecure.SHA1.hash(data: infoBytes)
            let hex1 = sha1.map { String(format: "%02x", $0) }.joined()
            infoHashHex = hex1

            if isV2 {
                let sha256 = SHA256.hash(data: infoBytes)
                infoHashV2Hex = sha256.map { String(format: "%02x", $0) }.joined()
            }

            let encodedName = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
            var uri = "magnet:?xt=urn:btih:\(hex1)"
            if let hex2 = infoHashV2Hex {
                uri += "&xt=urn:btmh:1220\(hex2)"
            }
            uri += "&dn=\(encodedName)"
            for tr in trackers.prefix(5) {
                if let enc = tr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                    uri += "&tr=\(enc)"
                }
            }
            magnetURI = uri
        }

        var entries: [TorrentFileEntry] = []
        var totalSize: Int64 = 0

        if let filesList = infoDict["files"]?.listValue {
            for (idx, item) in filesList.enumerated() {
                guard let fileDict = item.dictValue else { continue }
                let length = fileDict["length"]?.intValue ?? 0
                let pathParts = (fileDict["path.utf-8"]?.listValue ?? fileDict["path"]?.listValue ?? [])
                    .compactMap(\.stringValue)
                let joinedPath = pathParts.isEmpty ? name : pathParts.joined(separator: "/")
                totalSize += length
                entries.append(TorrentFileEntry(index: idx, path: joinedPath, length: length))
            }
        } else {
            let length = infoDict["length"]?.intValue ?? 0
            totalSize = length
            entries.append(TorrentFileEntry(index: 0, path: name, length: length))
        }

        return TorrentInfo(
            name: name,
            infoHashHex: infoHashHex,
            infoHashV2Hex: infoHashV2Hex,
            magnetURI: magnetURI,
            trackers: trackers,
            isPrivate: isPrivate,
            totalSize: totalSize,
            files: entries
        )
    }

    private static func decodeAt(bytes: [UInt8], offset: inout Int, infoRange: inout Range<Int>?) throws -> BencodeValue {
        guard offset < bytes.count else {
            throw ZReelError.bencodeInvalid("数据意外截断")
        }

        let token = bytes[offset]
        switch token {
        case UInt8(ascii: "i"):
            offset += 1
            let start = offset
            while offset < bytes.count && bytes[offset] != UInt8(ascii: "e") { offset += 1 }
            guard offset < bytes.count else { throw ZReelError.bencodeInvalid("整数缺少结束符 e") }
            let numStr = String(bytes: bytes[start..<offset], encoding: .ascii) ?? ""
            guard let val = Int64(numStr) else { throw ZReelError.bencodeInvalid("非法整数：\(numStr)") }
            offset += 1
            return .integer(val)

        case UInt8(ascii: "l"):
            offset += 1
            var list: [BencodeValue] = []
            while offset < bytes.count && bytes[offset] != UInt8(ascii: "e") {
                list.append(try decodeAt(bytes: bytes, offset: &offset, infoRange: &infoRange))
            }
            guard offset < bytes.count else { throw ZReelError.bencodeInvalid("列表缺少结束符 e") }
            offset += 1
            return .list(list)

        case UInt8(ascii: "d"):
            offset += 1
            var dict: [String: BencodeValue] = [:]
            while offset < bytes.count && bytes[offset] != UInt8(ascii: "e") {
                let keyVal = try decodeAt(bytes: bytes, offset: &offset, infoRange: &infoRange)
                guard let key = keyVal.stringValue else { throw ZReelError.bencodeInvalid("字典键必须为字符串") }
                let valueStart = offset
                let value = try decodeAt(bytes: bytes, offset: &offset, infoRange: &infoRange)
                let valueEnd = offset
                if key == "info" && infoRange == nil {
                    infoRange = valueStart..<valueEnd
                }
                dict[key] = value
            }
            guard offset < bytes.count else { throw ZReelError.bencodeInvalid("字典缺少结束符 e") }
            offset += 1
            return .dictionary(dict)

        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            let lenStart = offset
            while offset < bytes.count && bytes[offset] != UInt8(ascii: ":") { offset += 1 }
            guard offset < bytes.count else { throw ZReelError.bencodeInvalid("字符串长度缺少冒号") }
            let lenStr = String(bytes: bytes[lenStart..<offset], encoding: .ascii) ?? ""
            guard let strLen = Int(lenStr), strLen >= 0 else { throw ZReelError.bencodeInvalid("非法字符串长度：\(lenStr)") }
            offset += 1
            guard offset + strLen <= bytes.count else { throw ZReelError.bencodeInvalid("字符串长度越界") }
            let slice = Data(bytes[offset..<(offset + strLen)])
            offset += strLen
            return .bytes(slice)

        default:
            throw ZReelError.bencodeInvalid("偏移 \(offset) 处遇到非法字符 \(token)")
        }
    }
}
