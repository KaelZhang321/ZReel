import Foundation
import XCTest
@testable import ZReelCore

final class ZReelCoreTests: XCTestCase {
    func testMediaFilenameParserExtractsTechnicalBadgesAndTitle() {
        let raw = "[4KHub] Dune.Part.Two.2024.2160p.UHD.BluRay.REMUX.DV.HEVC.TrueHD.Atmos.CHS.mkv"
        let parsed = MediaFilenameParser.parse(raw)

        XCTAssertEqual(parsed.cleanTitle, "Dune Part Two")
        XCTAssertEqual(parsed.releaseYear, 2024)
        XCTAssertEqual(parsed.resolution, "2160p")
        XCTAssertEqual(parsed.dynamicRange, "DV")
        XCTAssertEqual(parsed.videoCodec, "HEVC")
        XCTAssertEqual(parsed.audioCodec, "Atmos")
        XCTAssertTrue(parsed.hasZhSub)
    }

    func testMediaFilenameParserExtractsSeasonAndEpisode() {
        let raw = "Breaking.Bad.S03E07.1080p.BluRay.x264.DTS-HD.mkv"
        let parsed = MediaFilenameParser.parse(raw)

        XCTAssertEqual(parsed.cleanTitle, "Breaking Bad")
        XCTAssertEqual(parsed.season, 3)
        XCTAssertEqual(parsed.episode, 7)
        XCTAssertEqual(parsed.resolution, "1080p")
        XCTAssertEqual(parsed.videoCodec, "H264")
        XCTAssertEqual(parsed.audioCodec, "DTS-HD")
    }

    func testBencodeParserDecodesTorrentWithTrackers() throws {
        let sample = "d8:announce28:udp://tracker.opentrackr.org4:infod6:lengthi42000000e4:name16:Dune.2024.4K.mkv7:privatei0eee"
        let info = try BencodeParser.parseTorrent(data: Data(sample.utf8))

        XCTAssertEqual(info.name, "Dune.2024.4K.mkv")
        XCTAssertEqual(info.totalSize, 42_000_000)
        XCTAssertFalse(info.isPrivate)
        XCTAssertEqual(info.trackers, ["udp://tracker.opentrackr.org"])
        XCTAssertNotNil(info.infoHashHex)
        XCTAssertEqual(info.infoHashHex?.count, 40)
        XCTAssertEqual(info.primaryVideoFile?.path, "Dune.2024.4K.mkv")
    }

    func testLibraryDatabaseSeedAndFTS5Search() throws {
        let db = try LibraryDatabase(path: ":memory:")
        try db.seedDemoLibraryIfEmpty()

        let all = try db.fetchAllMedia()
        XCTAssertEqual(all.count, 4)

        let searchResult = try db.fetchAllMedia(searchQuery: "Interstellar")
        XCTAssertEqual(searchResult.count, 1)
        XCTAssertEqual(searchResult.first?.title, "星际穿越")
        XCTAssertEqual(searchResult.first?.doubanRating?.score, 9.4)
        XCTAssertEqual(searchResult.first?.sources.count, 2)
    }
}
