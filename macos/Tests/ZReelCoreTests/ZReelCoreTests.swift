import AppKit
import Foundation
import XCTest
import zlib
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

    func testSubtitleParserSRTVTTAndASSBilingualLookup() {
        let srt = """
        1
        00:00:01,500 --> 00:00:04,000
        恐惧是思维的杀手。
        Fear is the mind-killer.

        2
        00:00:05,000 --> 00:00:08,500
        <i>我必须直面恐惧。</i>
        """
        let srtCues = SubtitleParser.parseSRT(srt)
        XCTAssertEqual(srtCues.count, 2)
        XCTAssertEqual(srtCues[0].primaryText, "恐惧是思维的杀手。")
        XCTAssertEqual(srtCues[0].secondaryText, "Fear is the mind-killer.")
        XCTAssertEqual(srtCues[1].primaryText, "我必须直面恐惧。")

        let doc = SubtitleTrackDocument(name: "dune.srt", cues: srtCues)
        XCTAssertEqual(doc.cue(at: 2.0)?.primaryText, "恐惧是思维的杀手。")
        XCTAssertNil(doc.cue(at: 4.5))
        XCTAssertEqual(doc.cue(at: 4.5, offsetSeconds: 1.0)?.primaryText, "我必须直面恐惧。")

        let ass = """
        [Script Info]
        Title: Test

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:10.00,0:00:14.50,Default,,0,0,0,,{\\an2\\fs22}第一行中文\\NSecond line English
        """
        let assCues = SubtitleParser.parseASS(ass)
        XCTAssertEqual(assCues.count, 1)
        XCTAssertEqual(assCues[0].primaryText, "第一行中文")
        XCTAssertEqual(assCues[0].secondaryText, "Second line English")
        XCTAssertEqual(assCues[0].startTime, 10.0, accuracy: 0.01)
    }

    func testIMDbOfflineTSVAndGzipImportSyncsLibraryRatings() throws {
        let db = try LibraryDatabase(path: ":memory:")
        try db.seedDemoLibraryIfEmpty()

        let tsv = """
        tconst\taverageRating\tnumVotes
        tt15239678\t8.6\t615000
        tt0816692\t8.8\t2300000
        tt9999999\t7.1\t1200
        """
        let gzData = gzipCompress(Data(tsv.utf8))
        let report = try IMDbOfflineRatingsService.importDatasetData(gzData, isGzipped: true, into: db)

        XCTAssertEqual(report.importedRecords, 3)
        XCTAssertGreaterThanOrEqual(report.updatedLibraryItems, 2)
        XCTAssertEqual(try db.imdbOfflineRatingsCount(), 3)

        let dune = try db.fetchMedia(id: "dune-part-two-2024")
        XCTAssertEqual(dune?.imdbRating?.score, 8.6)
        XCTAssertEqual(dune?.imdbRating?.voteCount, 615000)
    }

    func testTMDBConfidenceScoringDisambiguatesRemakeYears() {
        let score2021 = TMDBClient.computeConfidence(
            query: "Dune",
            candidateTitle: "沙丘",
            candidateOriginalTitle: "Dune",
            targetYear: 2021,
            candidateYear: 2021,
            preferredType: .movie,
            candidateType: .movie,
            voteCount: 12000
        )
        let score1984 = TMDBClient.computeConfidence(
            query: "Dune",
            candidateTitle: "沙丘",
            candidateOriginalTitle: "Dune",
            targetYear: 2021,
            candidateYear: 1984,
            preferredType: .movie,
            candidateType: .movie,
            voteCount: 3000
        )
        XCTAssertGreaterThan(score2021, 90)
        XCTAssertLessThan(score1984, score2021 - 25)
    }

    func testLocalDirectoryScannerFiltersSamplesAndDetectsSubtitles() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("zreel-scan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let mainVideo = tmpDir.appendingPathComponent("Arrival.2016.2160p.HDR10.HEVC.mkv")
        let subFile = tmpDir.appendingPathComponent("Arrival.2016.2160p.HDR10.HEVC.chs.srt")
        let sampleVideo = tmpDir.appendingPathComponent("Arrival.2016.sample.mkv")

        try Data(repeating: 0xAB, count: 4096).write(to: mainVideo)
        try Data("1\n00:00:01,000 --> 00:00:03,000\n你好\n".utf8).write(to: subFile)
        try Data(repeating: 0xCD, count: 4096).write(to: sampleVideo)

        let db = try LibraryDatabase(path: ":memory:")
        let report1 = try LocalDirectoryScanner.scan(directory: tmpDir, into: db, minFileSizeBytes: 1024)
        XCTAssertEqual(report1.scannedFiles, 1)
        XCTAssertEqual(report1.importedItems, 1)
        XCTAssertEqual(report1.skippedExisting, 0)

        let items = try db.fetchAllMedia()
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].title, "Arrival")
        XCTAssertEqual(items[0].releaseYear, 2016)
        XCTAssertTrue(items[0].sources.first?.hasZhSub ?? false)

        // Second scan must deduplicate by URI
        let report2 = try LocalDirectoryScanner.scan(directory: tmpDir, into: db, minFileSizeBytes: 1024)
        XCTAssertEqual(report2.importedItems, 0)
        XCTAssertEqual(report2.skippedExisting, 1)
    }

    func testSidecarClientDecodesPhase1EngineTorrentPayload() throws {
        let json = """
        {
          "id": 0,
          "info_hash": "8a7f2c91e34a8a7f2c91e34a8a7f2c91e34a0001",
          "name": "Dune.Part.Two.2024.2160p.mkv",
          "state": "live",
          "stream_url": "http://127.0.0.1:19527/stream/8a7f2c91e34a8a7f2c91e34a8a7f2c91e34a0001/0?token=abc",
          "primary_file_index": 0,
          "peers": 42,
          "seeders": 18,
          "download_bytes_per_sec": 12582912,
          "upload_bytes_per_sec": 524288,
          "progress_bytes": 104857600,
          "total_bytes": 1048576000,
          "finished": false,
          "buffered_ranges": [[0.0, 0.1], [0.98, 1.0]],
          "files": [
            {"index": 0, "name": "Dune.Part.Two.2024.2160p.mkv", "length": 1048576000, "is_video": true}
          ]
        }
        """
        let decoded = try JSONDecoder().decode(EngineTorrentResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.peers, 42)
        XCTAssertEqual(decoded.seeders, 18)
        XCTAssertEqual(decoded.bufferedRanges.count, 2)
        XCTAssertEqual(decoded.formattedDownloadSpeed, "12.0 MB/s")
        XCTAssertEqual(decoded.progressRatio, 0.1, accuracy: 0.001)
    }

    func testSidecarProcessManagerStartsAndChecksRealRustEngineWhenPresent() async throws {
        guard let engineURL = SidecarProcessManager.locateEngineBinary() else {
            throw XCTSkip("zreel-engine binary not built yet; skipping live sidecar integration test")
        }
        let tmpCache = FileManager.default.temporaryDirectory.appendingPathComponent("zreel-engine-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpCache) }

        let mgr = SidecarProcessManager()
        let client = try await mgr.start(cacheDirectory: tmpCache, customBinaryPath: engineURL.path, preferredPort: 0)
        defer { mgr.stop() }

        let health = try await client.checkHealth()
        XCTAssertEqual(health.status, "ok")
        XCTAssertEqual(health.engine, "zreel-engine-librqbit")
        XCTAssertNotNil(health.librqbitVersion)

        let torrents = try await client.listTorrents()
        XCTAssertTrue(torrents.isEmpty)

        let cacheStats = try await client.fetchCacheStats()
        XCTAssertEqual(cacheStats.torrentCount, 0)

        let grant = try await client.grantLanCast(infoHash: "8a7f2c91e34a8a7f2c91e34a8a7f2c91e34a0001", fileIndex: 0)
        XCTAssertGreaterThan(grant.lanPort, 0)
        XCTAssertTrue(grant.streamPath.contains(grant.castToken))
        try await client.revokeLanCast()
    }

    func testDoubanBrowserCooperativeMergeAndCSVImport() throws {
        let db = try LibraryDatabase(path: ":memory:")
        try db.seedDemoLibraryIfEmpty()

        // 1) Browser DOM cooperative sync updates existing item + inserts new item
        let synced = [
            DoubanBrowserSyncItem(doubanId: "35603727", title: "沙丘2", score: 8.4, voteCount: 510000, imdbId: "tt15239678", watchStatus: "watched", userRating: 5, releaseYear: 2024),
            DoubanBrowserSyncItem(doubanId: "1292052", title: "肖申克的救赎", score: 9.7, voteCount: 3100000, imdbId: "tt0111161", watchStatus: "watched", userRating: 5, releaseYear: 1994)
        ]
        let summary = try DoubanSyncService.mergeSyncedItems(synced, into: db)
        XCTAssertEqual(summary.matchedExisting, 1)
        XCTAssertEqual(summary.createdNew, 1)
        XCTAssertEqual(summary.updatedRatings, 2)

        let dune = try db.fetchMedia(id: "dune-part-two-2024")
        XCTAssertEqual(dune?.doubanRating?.score, 8.4)

        // 2) IMDb Export CSV import
        let imdbCSV = """
        Const,Your Rating,Title,Year,IMDb Rating,Num Votes
        tt0111161,10,The Shawshank Redemption,1994,9.3,2900000
        tt0468569,9,The Dark Knight,2008,9.0,2850000
        """
        let csvReport = try DoubanSyncService.importRatingsCSV(imdbCSV, into: db)
        XCTAssertEqual(csvReport.matchedExisting, 1)
        XCTAssertEqual(csvReport.createdNew, 1)
        XCTAssertEqual(csvReport.updatedRatings, 2)

        XCTAssertEqual(DoubanSyncService.extractDoubanId(from: "https://movie.douban.com/subject/35603727/"), "35603727")
    }

    func testOMDbResponseParsingExtractsRottenTomatoesAndMetascore() throws {
        let json = """
        {
          "Response": "True",
          "imdbID": "tt15239678",
          "imdbRating": "8.5",
          "imdbVotes": "542,000",
          "Metascore": "79",
          "Ratings": [
            {"Source": "Internet Movie Database", "Value": "8.5/10"},
            {"Source": "Rotten Tomatoes", "Value": "92%"},
            {"Source": "Metacritic", "Value": "79/100"}
          ]
        }
        """
        let bundle = try OMDbClient.parseResponse(Data(json.utf8), fallbackImdbId: "tt15239678")
        XCTAssertEqual(bundle.rottenTomatoesPercent, 92.0)
        XCTAssertEqual(bundle.metascore, 79.0)
        XCTAssertEqual(bundle.imdbVotes, 542000)
    }

    func testEpisodeOrderingServiceSortsMultiSeasonAndResolvesNext() {
        let files = [
            EngineTorrentFile(index: 0, name: "Show.S01E03.1080p.mkv", length: 800_000_000, isVideo: true),
            EngineTorrentFile(index: 1, name: "Show.S02E01.1080p.mkv", length: 850_000_000, isVideo: true),
            EngineTorrentFile(index: 2, name: "Show.S01E01.1080p.mkv", length: 820_000_000, isVideo: true),
            EngineTorrentFile(index: 3, name: "Show.S01E02.chs.srt", length: 50_000, isVideo: false, isSubtitle: true)
        ]
        let eps = EpisodeOrderingService.buildEpisodes(from: files, mediaId: "show-1", infoHash: "abc", magnetURI: "magnet:?xt=urn:btih:abc")
        XCTAssertEqual(eps.map(\.codeLabel), ["S01E01", "S01E03", "S02E01"])
        XCTAssertEqual(EpisodeOrderingService.nextEpisode(after: eps[0], in: eps)?.codeLabel, "S01E03")
        XCTAssertEqual(EpisodeOrderingService.nextEpisode(after: eps[1], in: eps)?.codeLabel, "S02E01")
        XCTAssertNil(EpisodeOrderingService.nextEpisode(after: eps[2], in: eps))

        let zh = EpisodeOrderingService.extractSeasonAndEpisode(from: "三体.第08集.2160p.mkv")
        XCTAssertEqual(zh?.season, 1)
        XCTAssertEqual(zh?.episode, 8)
    }

    func testOpenSubtitlesHashAndSearchResponseParsing() throws {
        let tmpFile = FileManager.default.temporaryDirectory.appendingPathComponent("zreel-os-hash-\(UUID().uuidString).mkv")
        defer { try? FileManager.default.removeItem(at: tmpFile) }
        try Data(repeating: 0x01, count: 131_072).write(to: tmpFile)

        let hash = try OpenSubtitlesClient.computeOpenSubtitlesHash(for: tmpFile)
        XCTAssertEqual(hash.count, 16)

        let json = """
        {
          "data": [
            {
              "id": "sub-1",
              "attributes": {
                "language": "zh-cn",
                "download_count": 4820,
                "from_trusted": true,
                "hearing_impaired": false,
                "files": [{"file_id": 99812, "file_name": "Dune.Part.Two.2024.chs&eng.srt"}]
              }
            }
          ]
        }
        """
        let parsed = try OpenSubtitlesClient.parseSearchResponse(Data(json.utf8))
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].fileId, 99812)
        XCTAssertEqual(parsed[0].language, "zh-cn")
        XCTAssertTrue(parsed[0].isFromTrusted)
    }

    func testVLCPlayerStateABLoop10BandEQAndKeybindingPresets() {
        var loop = ABLoopState()
        XCTAssertFalse(loop.isActive)
        _ = loop.cycle(at: 12.0)
        XCTAssertEqual(loop.pointA, 12.0)
        _ = loop.cycle(at: 25.0)
        XCTAssertTrue(loop.isActive)
        _ = loop.cycle(at: 30.0)
        XCTAssertFalse(loop.isActive)

        var eq = AudioEqualizerState()
        XCTAssertEqual(eq.bands.count, 10)
        eq.apply(.imaxBass)
        XCTAssertEqual(eq.bands[0], 8.0)
        eq.apply(.nightVoice)
        XCTAssertTrue(eq.nightModeEnabled)

        XCTAssertEqual(KeybindingPreset.vlc.matchAction(character: "e"), .frameStepForward)
        XCTAssertEqual(KeybindingPreset.iina.matchAction(character: "."), .frameStepForward)
        XCTAssertEqual(KeybindingPreset.potplayer.matchAction(character: "f"), .frameStepForward)
    }

    func testLocalScannerGroupsTVEpisodesAndPopulatesLowConfidenceInbox() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("zreel-tv-scan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        try Data(repeating: 0xAA, count: 2048).write(to: tmpDir.appendingPathComponent("Severance.S01E02.1080p.mkv"))
        try Data(repeating: 0xBB, count: 2048).write(to: tmpDir.appendingPathComponent("Severance.S01E01.1080p.mkv"))

        let db = try LibraryDatabase(path: ":memory:")
        let report = try LocalDirectoryScanner.scan(directory: tmpDir, into: db, minFileSizeBytes: 512)
        XCTAssertEqual(report.scannedFiles, 2)

        let items = try db.fetchAllMedia()
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].mediaType, .tv)
        XCTAssertEqual(items[0].episodes.map(\.codeLabel), ["S01E01", "S01E02"])
        XCTAssertTrue(items[0].needsManualReview)

        let inbox = try db.fetchLowConfidenceMedia(threshold: 85)
        XCTAssertEqual(inbox.count, 1)
    }

    func testFeedAggregatorParsesTorznabXMLAndCustomJSONWithSorting() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:torznab="http://torznab.com/schemas/2015/feed">
          <channel>
            <item>
              <title>Dune.Part.Two.2024.1080p.WEB-DL.H264.mkv</title>
              <link>magnet:?xt=urn:btih:1111111111111111111111111111111111111111</link>
              <torznab:attr name="seeders" value="25"/>
              <torznab:attr name="size" value="4500000000"/>
            </item>
            <item>
              <title>Dune.Part.Two.2024.2160p.UHD.BluRay.DV.HEVC.Atmos.mkv</title>
              <enclosure url="magnet:?xt=urn:btih:2222222222222222222222222222222222222222" length="24000000000"/>
              <torznab:attr name="seeders" value="180"/>
            </item>
          </channel>
        </rss>
        """
        let torznab = FeedAggregatorService.parseTorznabOrRSS(data: Data(xml.utf8), pluginName: "Prowlarr")
        XCTAssertEqual(torznab.count, 2)
        let bySeeders = FeedAggregatorService.sortResults(torznab, by: .seeders)
        XCTAssertEqual(bySeeders[0].seeders, 180)
        XCTAssertEqual(bySeeders[0].parsed.resolution, "2160p")
        XCTAssertEqual(bySeeders[0].parsed.dynamicRange, "DV")

        let json = """
        {"items":[{"title":"Interstellar.2014.2160p.IMAX.HEVC","magnet":"magnet:?xt=urn:btih:3333333333333333333333333333333333333333","size":22000000000,"seeders":95}]}
        """
        let custom = try FeedAggregatorService.parseCustomJSON(data: Data(json.utf8), pluginName: "CustomJSON", filterQuery: "Interstellar")
        XCTAssertEqual(custom.count, 1)
        XCTAssertEqual(custom[0].seeders, 95)
    }

    func testDLNADeviceXMLParsingSSDPAndSOAPEnvelope() {
        let ssdp = "HTTP/1.1 200 OK\r\nLOCATION: http://192.168.1.50:49152/description.xml\r\nST: urn:schemas-upnp-org:service:AVTransport:1\r\n\r\n"
        let loc = DLNACastService.parseSSDPResponseLocation(ssdp)
        XCTAssertEqual(loc?.absoluteString, "http://192.168.1.50:49152/description.xml")

        let xml = """
        <root><device><friendlyName>Living Room OLED TV</friendlyName><serviceList><service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType><controlURL>/upnp/control/AVTransport1</controlURL></service></serviceList></device></root>
        """
        let device = DLNACastService.parseDeviceDescriptionXML(Data(xml.utf8), locationURL: loc!)
        XCTAssertEqual(device?.friendlyName, "Living Room OLED TV")
        XCTAssertEqual(device?.controlURL.absoluteString, "http://192.168.1.50:49152/upnp/control/AVTransport1")

        let soap = DLNACastService.buildSetAVTransportURISoapBody(streamURL: "http://192.168.1.10:50000/cast/tok/hash/0", title: "Dune & Part Two")
        XCTAssertTrue(soap.contains("SetAVTransportURI"))
        XCTAssertTrue(soap.contains("Dune &amp; Part Two"))
    }

    func testCloudSyncSnapshotMergePreservesLocalSourcesAndGeneratesKodiNFO() throws {
        let dbA = try LibraryDatabase(path: ":memory:")
        try dbA.seedDemoLibraryIfEmpty()
        let (snapshotData, snapshot) = try CloudSyncService.exportSnapshotData(from: dbA)
        XCTAssertEqual(snapshot.items.count, 4)

        let dbB = try LibraryDatabase(path: ":memory:")
        let report = try CloudSyncService.mergeSnapshotData(snapshotData, into: dbB)
        XCTAssertEqual(report.mergedNewCount, 4)
        XCTAssertEqual(try dbB.fetchAllMedia().count, 4)

        // Generate Kodi/Jellyfin .nfo XML and verify required tags
        let dune = try XCTUnwrap(try dbB.fetchMedia(id: "dune-part-two-2024"))
        let nfo = CloudSyncService.generateNFOXML(for: dune)
        XCTAssertTrue(nfo.contains("<movie>"))
        XCTAssertTrue(nfo.contains("<title>沙丘2</title>"))
        XCTAssertTrue(nfo.contains("<uniqueid type=\"imdb\" default=\"true\">tt15239678</uniqueid>"))
        XCTAssertTrue(nfo.contains("<rating name=\"douban\" max=\"10\">"))
    }

    func testLibraryDatabaseFeedPluginCRUD() throws {
        let db = try LibraryDatabase(path: ":memory:")
        let plugin = FeedPluginConfig(name: "Local Prowlarr", kind: .torznab, endpointURL: "http://127.0.0.1:9696/1/api", apiKey: "abc")
        try db.upsertFeedPlugin(plugin)

        let loaded = try db.fetchFeedPlugins()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].name, "Local Prowlarr")

        try db.deleteFeedPlugin(id: plugin.id)
        XCTAssertTrue(try db.fetchFeedPlugins().isEmpty)
    }

    func testCollectionsCRUDAndMembershipPersistence() throws {
        let db = try LibraryDatabase(path: ":memory:")
        try db.seedDemoLibraryIfEmpty()

        let col = MediaCollection(id: "col-imax", name: "周末必看 IMAX", description: "4K HDR 精选", mediaIds: ["dune-part-two-2024"])
        try db.upsertCollection(col)
        try db.addMedia("interstellar-2014", toCollection: "col-imax")

        let loaded = try db.fetchCollections()
        let custom = try XCTUnwrap(loaded.first { $0.id == "col-imax" })
        XCTAssertEqual(Set(custom.mediaIds), Set(["dune-part-two-2024", "interstellar-2014"]))

        try db.removeMedia("dune-part-two-2024", fromCollection: "col-imax")
        XCTAssertEqual(try db.fetchCollections().first(where: { $0.id == "col-imax" })?.mediaIds, ["interstellar-2014"])

        try db.deleteCollection(id: "col-imax")
        XCTAssertNil(try db.fetchCollections().first { $0.id == "col-imax" })
    }

    func testSmartCollectionsEvaluationAndPersistence() throws {
        let db = try LibraryDatabase(path: ":memory:")
        try db.seedDemoLibraryIfEmpty()

        let items = try db.fetchAllMedia()
        let collections = try db.fetchCollections()
        let smart4K = try XCTUnwrap(collections.first { $0.id == "smart-high-score-4k" })
        XCTAssertTrue(smart4K.isSmart)
        let matched4K = items.filter { smart4K.matches($0) }
        XCTAssertEqual(matched4K.count, 4)

        let wantedLocalRule = SmartCollectionRule(minDoubanScore: 8.5, sourceType: .localFile, watchStatus: .wanted)
        let customSmart = MediaCollection(
            id: "smart-nolan-wanted",
            name: "8.5+ 本地想看",
            isSmart: true,
            smartRuleJSON: wantedLocalRule.encodedJSON()
        )
        try db.upsertCollection(customSmart)
        let reloaded = try XCTUnwrap(try db.fetchCollections().first { $0.id == "smart-nolan-wanted" })
        let matchedWanted = items.filter { reloaded.matches($0) }
        XCTAssertEqual(matchedWanted.map(\.id), ["oppenheimer-2023"])
    }

    func testCastCreditsPersistenceAndReversePersonLookup() throws {
        let db = try LibraryDatabase(path: ":memory:")
        try db.seedDemoLibraryIfEmpty()

        let items = try db.fetchAllMedia()
        let dune = try XCTUnwrap(items.first { $0.id == "dune-part-two-2024" })
        XCTAssertTrue(dune.cast.contains("提莫西·查拉梅"))

        // Timothée Chalamet appears in both Dune: Part Two and Interstellar
        let chalametMovies = Set(try db.fetchMediaIds(byPersonName: "提莫西·查拉梅"))
        XCTAssertEqual(chalametMovies, Set(["dune-part-two-2024", "interstellar-2014"]))

        // Director lookup also works through the same reverse index
        let nolanMovies = Set(try db.fetchMediaIds(byPersonName: "克里斯托弗·诺兰"))
        XCTAssertEqual(nolanMovies, Set(["oppenheimer-2023", "interstellar-2014"]))
    }

    func testBrowserBookmarksHistoryAndAdblockDomainsCRUD() throws {
        let db = try LibraryDatabase(path: ":memory:")

        let bm = BrowserBookmark(title: "豆瓣电影", url: "https://movie.douban.com/explore")
        try db.upsertBookmark(bm)
        XCTAssertEqual(try db.fetchBookmarks().count, 1)
        try db.deleteBookmark(id: bm.id)
        XCTAssertTrue(try db.fetchBookmarks().isEmpty)

        try db.recordBrowserHistory(title: "IMDb Top", url: "https://www.imdb.com/chart/top/")
        try db.recordBrowserHistory(title: "TMDB", url: "https://www.themoviedb.org/movie")
        XCTAssertEqual(try db.fetchBrowserHistory().count, 2)
        try db.clearBrowserHistory()
        XCTAssertTrue(try db.fetchBrowserHistory().isEmpty)

        try db.replaceAdblockDomains(["||ads.example.com^", "!comment", "tracker.badsite.org", "invalid"])
        XCTAssertEqual(try db.fetchAdblockDomains(), ["ads.example.com", "tracker.badsite.org"])
    }

    func testPosterDominantAccentColorExtraction() throws {
        let img = NSImage(size: NSSize(width: 64, height: 64))
        img.lockFocus()
        NSColor(srgbRed: 0.9, green: 0.45, blue: 0.15, alpha: 1.0).setFill()
        NSBezierPath.fill(NSRect(x: 0, y: 0, width: 64, height: 64))
        img.unlockFocus()

        let hex = try XCTUnwrap(PosterDiskCache.extractDominantAccentHex(from: img))
        XCTAssertTrue(hex.hasPrefix("#"))
        XCTAssertEqual(hex.count, 7)
    }

    func testFFmpegRemuxBridgeNeedsRemuxDetection() {
        XCTAssertTrue(FFmpegRemuxStreamBridge.needsRemux(url: URL(fileURLWithPath: "/Movies/Dune.2024.mkv")))
        XCTAssertTrue(FFmpegRemuxStreamBridge.needsRemux(
            url: URL(string: "http://127.0.0.1:19527/stream/abc/0")!,
            suggestedFilename: "Blade.Runner.2049.2160p.DTS-HD.mkv"
        ))
        XCTAssertFalse(FFmpegRemuxStreamBridge.needsRemux(url: URL(fileURLWithPath: "/Movies/Trailer.mp4")))
        XCTAssertFalse(FFmpegRemuxStreamBridge.needsRemux(url: URL(fileURLWithPath: "/Movies/Clip.mov")))
    }

    func testBencodeParserComputesBitTorrentV2SHA256InfoHash() throws {
        let v2Sample = "d4:infod6:lengthi1000e12:meta versioni2e4:name12:V2Movie.mkv!ee"
        let info = try BencodeParser.parseTorrent(data: Data(v2Sample.utf8))
        XCTAssertEqual(info.infoHashHex?.count, 40)
        XCTAssertEqual(info.infoHashV2Hex?.count, 64)
        XCTAssertTrue(info.magnetURI?.contains("xt=urn:btmh:1220") ?? false)
    }

    func testAudioDSPProcessor10BandBiquadEQAndNightModeCompression() {
        let dsp = AudioDSPProcessor()
        dsp.setSampleRate(48_000)

        // Generate 1024 samples of 1kHz sine wave at amplitude 0.25
        let n = 1024
        let baseline = (0..<n).map { Float(0.25 * sin(2.0 * Double.pi * 1000.0 * Double($0) / 48_000.0)) }
        var boosted = baseline

        // Boost 1kHz band (index 5) by +12 dB
        var bands = Array(repeating: 0.0, count: 10)
        bands[5] = 12.0
        dsp.update(bandsDB: bands, volumePercent: 100, nightMode: false)
        boosted.withUnsafeMutableBufferPointer { buf in
            dsp.processChannel(buf.baseAddress!, count: n, channelIndex: 0)
        }

        let rmsBase = sqrt(baseline.suffix(512).reduce(0) { $0 + $1 * $1 } / 512.0)
        let rmsBoost = sqrt(boosted.suffix(512).reduce(0) { $0 + $1 * $1 } / 512.0)
        XCTAssertGreaterThan(rmsBoost, rmsBase * 2.0)

        // Night mode soft-knee compressor tames high peak 0.95 -> < 0.85
        var peakSample: [Float] = [0.95]
        dsp.update(bandsDB: Array(repeating: 0.0, count: 10), volumePercent: 100, nightMode: true)
        peakSample.withUnsafeMutableBufferPointer { buf in
            dsp.processChannel(buf.baseAddress!, count: 1, channelIndex: 1)
        }
        XCTAssertLessThan(peakSample[0], 0.85)
    }

    func testLibraryDatabaseBulkQueryPerformanceEliminatesNPlusOne() throws {
        let db = try LibraryDatabase(path: ":memory:")
        for i in 0..<500 {
            let id = "perf-movie-\(i)"
            let item = MediaItem(
                id: id,
                frameCode: String(format: "%04d", i),
                title: "Cinema Title \(i)",
                originalTitle: "Original \(i)",
                releaseYear: 1990 + (i % 35),
                ratings: [ExternalRating(mediaId: id, source: .imdb, score: 8.1, voteCount: 10000 + i)],
                sources: [MediaSource(mediaId: id, sourceType: .magnet, displayName: "4K", uri: "magnet:?xt=urn:btih:\(String(format: "%040d", i))")]
            )
            try db.upsertMediaItem(item)
        }

        let start = CFAbsoluteTimeGetCurrent()
        let all = try db.fetchAllMedia()
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

        XCTAssertEqual(all.count, 500)
        XCTAssertEqual(all.first?.ratings.count, 1)
        XCTAssertEqual(all.first?.sources.count, 1)
        XCTAssertLessThan(elapsedMs, 150.0, "Bulk assembly should stay well under 150ms KPI (was \(elapsedMs)ms)")
    }

    func testMediaFilenameParserEvaluationBenchmarkAcross200Samples() {
        // 20 distinct realistic titles (movies, remakes, TV shows, anime, Chinese titles)
        let works: [(String, Int)] = [
            ("Dune.Part.Two", 2024), ("Oppenheimer", 2023), ("Blade.Runner.2049", 2017), ("Interstellar", 2014),
            ("Inception", 2010), ("The.Dark.Knight", 2008), ("Arrival", 2016), ("Parasite", 2019),
            ("Spirited.Away", 2001), ("Everything.Everywhere.All.at.Once", 2022), ("Mad.Max.Fury.Road", 2015),
            ("The.Matrix", 1999), ("Spider-Man.Across.the.Spider-Verse", 2023), ("Poor.Things", 2023),
            ("Anatomy.of.a.Fall", 2023), ("Past.Lives", 2023), ("Killers.of.the.Flower.Moon", 2023),
            ("The.Zone.of.Interest", 2023), ("Civil.War", 2024), ("Furiosa.A.Mad.Max.Saga", 2024)
        ]

        // 10 distinct realistic release profiles -> 20 × 10 = 200 genuinely unique samples
        struct ReleaseProfile {
            let prefix: String
            let suffix: String
            let expectedRes: String
            let expectedHDR: String
            let expectedCodec: String
            let expectZhSub: Bool
        }
        let profiles: [ReleaseProfile] = [
            .init(prefix: "[4KHub] ", suffix: "2160p.UHD.BluRay.REMUX.DV.HEVC.TrueHD.Atmos.CHS.mkv", expectedRes: "2160p", expectedHDR: "DV", expectedCodec: "HEVC", expectZhSub: true),
            .init(prefix: "【阳光电影】", suffix: "2160p.HDR10.x265.DTS-HD.mkv", expectedRes: "2160p", expectedHDR: "HDR10", expectedCodec: "HEVC", expectZhSub: false),
            .init(prefix: "", suffix: "2160p.HDR10+.AV1.TrueHD.mkv", expectedRes: "2160p", expectedHDR: "HDR10+", expectedCodec: "AV1", expectZhSub: false),
            .init(prefix: "[SubHD]", suffix: "1080p.BluRay.x264.DDP5.1.中英双字.mkv", expectedRes: "1080p", expectedHDR: "SDR", expectedCodec: "H264", expectZhSub: true),
            .init(prefix: "", suffix: "S02E05.1080p.WEB-DL.H.265.EAC3.mkv", expectedRes: "1080p", expectedHDR: "SDR", expectedCodec: "HEVC", expectZhSub: false),
            .init(prefix: "[FRDS] ", suffix: "2160p.WEB-DL.DoVi.H265.Atmos.CHT.mp4", expectedRes: "2160p", expectedHDR: "DV", expectedCodec: "HEVC", expectZhSub: true),
            .init(prefix: "", suffix: "1080p.REMUX.AVC.DTS-HD.MA.5.1.mkv", expectedRes: "1080p", expectedHDR: "SDR", expectedCodec: "H264", expectZhSub: false),
            .init(prefix: "[BDRip]", suffix: "720p.BluRay.x264.AAC.中字.mp4", expectedRes: "720p", expectedHDR: "SDR", expectedCodec: "H264", expectZhSub: true),
            .init(prefix: "", suffix: "2160p.HDR.HEVC.FLAC.mkv", expectedRes: "2160p", expectedHDR: "HDR10", expectedCodec: "HEVC", expectZhSub: false),
            .init(prefix: "[HDRemuX] ", suffix: "1080p.WEB-DL.H.264.AC3.简体.mkv", expectedRes: "1080p", expectedHDR: "SDR", expectedCodec: "H264", expectZhSub: true),
        ]

        var distinctNames: Set<String> = []
        var passed = 0
        let total = works.count * profiles.count
        XCTAssertEqual(total, 200)

        let start = CFAbsoluteTimeGetCurrent()
        for (title, year) in works {
            for p in profiles {
                let filename = "\(p.prefix)\(title).\(year).\(p.suffix)"
                distinctNames.insert(filename)
                let parsed = MediaFilenameParser.parse(filename)
                if parsed.resolution == p.expectedRes
                    && parsed.dynamicRange == p.expectedHDR
                    && parsed.videoCodec == p.expectedCodec
                    && parsed.hasZhSub == p.expectZhSub
                    && parsed.releaseYear == year {
                    passed += 1
                }
            }
        }
        let avgMs = ((CFAbsoluteTimeGetCurrent() - start) * 1000.0) / Double(total)
        let accuracy = Double(passed) / Double(total)

        XCTAssertEqual(distinctNames.count, 200)
        XCTAssertGreaterThanOrEqual(accuracy, 0.96, "Expected >=96% accuracy across 200 distinct samples, got \(accuracy * 100)%")
        XCTAssertLessThan(avgMs, 5.0)

        let expanded = MediaFilenameParser.expandBareInfoHashIfNeeded("8a7f2c91e34a8a7f2c91e34a8a7f2c91e34a0001")
        XCTAssertEqual(expanded, "magnet:?xt=urn:btih:8a7f2c91e34a8a7f2c91e34a8a7f2c91e34a0001")
    }

    func testIMDbLookupServiceParsesSuggestionJSONAndTitlePageJSONLD() throws {
        let suggestionJSON = """
        {
          "d": [
            {
              "id": "tt15239678",
              "l": "Dune: Part Two",
              "qid": "movie",
              "y": 2024,
              "rank": 42,
              "s": "Timothée Chalamet, Zendaya",
              "i": { "imageUrl": "https://m.media-amazon.com/images/M/dune2.jpg" }
            },
            {
              "id": "nm0000123",
              "l": "Some Actor",
              "qid": "name"
            }
          ]
        }
        """
        let candidates = try IMDbLookupService.parseSuggestionResponse(
            data: Data(suggestionJSON.utf8),
            query: "Dune Part Two",
            targetYear: 2024,
            preferredType: .movie
        )
        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(candidates[0].id, "tt15239678")
        XCTAssertEqual(candidates[0].starring, ["Timothée Chalamet", "Zendaya"])
        XCTAssertGreaterThanOrEqual(candidates[0].confidenceScore, 85)

        let html = """
        <html><head>
        <script type="application/ld+json">
        {
          "@type": "Movie",
          "name": "Dune: Part Two",
          "alternateName": "沙丘2",
          "description": "Paul Atreides unites with the Fremen.",
          "image": "https://m.media-amazon.com/images/M/dune2-hi.jpg",
          "datePublished": "2024-03-01",
          "duration": "PT2H46M",
          "director": [{"@type": "Person", "name": "Denis Villeneuve"}],
          "actor": [{"@type": "Person", "name": "Timothée Chalamet"}, {"@type": "Person", "name": "Zendaya"}],
          "aggregateRating": {"ratingValue": 8.5, "ratingCount": 542000}
        }
        </script>
        </head></html>
        """
        let fallback = IMDbEnrichedMetadata(
            imdbId: "tt15239678", title: "Dune: Part Two", originalTitle: "Dune: Part Two",
            mediaType: .movie, releaseYear: 2024, runtimeMinutes: 120, director: "",
            cast: [], overview: "", posterURL: nil, ratingScore: nil, ratingVotes: 0, confidenceScore: 95
        )
        let enriched = try XCTUnwrap(IMDbLookupService.parseTitlePageJSONLD(html: html, fallback: fallback))
        XCTAssertEqual(enriched.title, "沙丘2")
        XCTAssertEqual(enriched.originalTitle, "Dune: Part Two")
        XCTAssertEqual(enriched.runtimeMinutes, 166)
        XCTAssertEqual(enriched.director, "Denis Villeneuve")
        XCTAssertEqual(enriched.cast, ["Timothée Chalamet", "Zendaya"])
        XCTAssertEqual(enriched.ratingScore, 8.5)
        XCTAssertEqual(enriched.ratingVotes, 542000)
    }

    func testAudioDSPProcessorDelayRingBufferShiftsImpulse() {
        let dsp = AudioDSPProcessor()
        dsp.setSampleRate(10_000) // 10kHz -> 0.01s = 100 samples
        dsp.update(bandsDB: Array(repeating: 0, count: 10), volumePercent: 100, nightMode: false, audioDelaySeconds: 0.01)

        var buf = Array(repeating: Float(0), count: 200)
        buf[0] = 1.0
        buf.withUnsafeMutableBufferPointer { ptr in
            dsp.processChannel(ptr.baseAddress!, count: 200, channelIndex: 0)
        }
        XCTAssertEqual(buf[0], 0.0, accuracy: 0.001)
        XCTAssertEqual(buf[100], 1.0, accuracy: 0.001)
    }

    func testPerSourcePlaybackProgressPersistence() throws {
        let db = try LibraryDatabase(path: ":memory:")
        let p1 = SourcePlaybackProgress(
            sourceId: "src-local-1",
            mediaId: "movie-1",
            positionSeconds: 1842.5,
            durationSeconds: 7200,
            audioTrackId: "1",
            subtitleTrackId: "ext:chs.srt"
        )
        try db.upsertSourceProgress(p1)
        let loaded = try XCTUnwrap(try db.fetchSourceProgress(sourceId: "src-local-1"))
        XCTAssertEqual(loaded.positionSeconds, 1842.5, accuracy: 0.01)
        XCTAssertEqual(loaded.audioTrackId, "1")
        XCTAssertEqual(loaded.subtitleTrackId, "ext:chs.srt")
    }

    func testDynamicTrackerListParsing() {
        let raw = """
        udp://tracker.opentrackr.org:1337/announce

        # comment
        https://tracker.tamersunion.org:443/announce
        invalid-line
        """
        let list = DynamicTrackerService.parseTrackerList(raw)
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(list[0], "udp://tracker.opentrackr.org:1337/announce")
    }

    func testDatabaseMigrationV6PurgesLegacyDemoSeedsWhileKeepingRealUserMedia() throws {
        let tmpPath = NSTemporaryDirectory() + "zreel-mig-v6-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: tmpPath) }

        do {
            let db = try LibraryDatabase(path: tmpPath)
            try db.seedDemoLibraryIfEmpty()
            // Also insert a real user-added movie
            let realItem = MediaItem(
                id: "imdb-tt0133093",
                title: "The Matrix",
                releaseYear: 1999,
                imdbId: "tt0133093",
                sources: [MediaSource(mediaId: "imdb-tt0133093", sourceType: .magnet, displayName: "4K", uri: "magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")]
            )
            try db.upsertMediaItem(realItem)
            // Roll back user_version to 5 to simulate upgrading an existing database from v1.5
            try db.exec("PRAGMA user_version = 5;")
        }

        // Re-open triggers migration v6 automatically
        let upgraded = try LibraryDatabase(path: tmpPath)
        let remaining = try upgraded.fetchAllMedia()
        XCTAssertEqual(remaining.map(\.id), ["imdb-tt0133093"])
    }

    func testMagnetMetadataResolverParsesPublicDHTArchiveAndFeedsFilenameParser() throws {
        let html = """
        <html><head><title>欢迎.2160p.电影港 地址发布页 www.dygang.me 收藏不迷路 种子</title></head>
        <body>
        <div class="fa fa-folder-open"><span style="margin-inline-start:0.3em">欢迎.2160p.电影港 地址发布页 www.dygang.me 收藏不迷路</span></div>
        <div class="fa fa-file-video-o"><span style="margin-inline-start:0.3em">欢迎.2160p.HD国语中字无水印[最新电影www.dyg7.com].mkv</span></div>
        <span style="color:#666">5.78&#xA0;GB</span>
        </body></html>
        """
        let resolved = try XCTUnwrap(MagnetMetadataResolver.parseBTDigHTML(
            html,
            infoHash: "82ec667f57e140f4fea20e077083d8d5625b187f"
        ))
        XCTAssertEqual(resolved.displayName, "欢迎.2160p.HD国语中字无水印[最新电影www.dyg7.com].mkv")
        XCTAssertGreaterThan(resolved.fileSizeBytes, 6_000_000_000)

        let parsed = MediaFilenameParser.parse(resolved.displayName)
        XCTAssertEqual(parsed.cleanTitle, "欢迎")
        XCTAssertEqual(parsed.resolution, "2160p")
        XCTAssertTrue(parsed.hasZhSub)
    }

    func testFFmpegEmbeddedSubtitleSelectionSkipsBitmapAndPrefersChinese() {
        let csv = """
        2,hdmv_pgs_subtitle,chi,中文图形字幕
        3,subrip,eng,English
        4,ass,zho,简繁双语特效
        """
        XCTAssertEqual(FFmpegRemuxStreamBridge.selectPreferredEmbeddedSubtitleIndex(ffprobeCSV: csv), 2)

        let englishOnly = """
        2,dvd_subtitle,eng,DVD
        3,subrip,eng,English SDH
        """
        XCTAssertEqual(FFmpegRemuxStreamBridge.selectPreferredEmbeddedSubtitleIndex(ffprobeCSV: englishOnly), 1)
    }

    func testSidecarClientDecodesAsyncInitTorrentPayload() throws {
        let json = """
        {
          "id": null,
          "info_hash": "82ec667f57e140f4fea20e077083d8d5625b187f",
          "name": "磁力任务 82ec667f",
          "state": "initializing",
          "stream_url": "http://127.0.0.1:19527/stream/82ec667f57e140f4fea20e077083d8d5625b187f/0",
          "primary_file_index": 0,
          "peers": 0,
          "seeders": 0,
          "download_bytes_per_sec": 0,
          "upload_bytes_per_sec": 0,
          "progress_bytes": 0,
          "total_bytes": 0,
          "finished": false,
          "buffered_ranges": [],
          "files": [],
          "status_message": "直连 en0 · 已注入 16 个公网 Tracker（已用 4s）",
          "trackers_count": 16
        }
        """
        let decoded = try JSONDecoder().decode(EngineTorrentResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.state, "initializing")
        XCTAssertEqual(decoded.trackersCount, 16)
        XCTAssertTrue(decoded.statusMessage?.contains("已注入 16 个公网 Tracker") == true)
        XCTAssertNil(decoded.errorMessage)
    }

    func testCloud115ServiceParsesLinksCookiesAndAPIPayloads() throws {
        // 1. Cookie UID extraction
        XCTAssertEqual(
            Cloud115Service.extractUID(from: "CID=abc; UID=88776655_A1_1730000000; SEID=xyz"),
            "88776655"
        )

        // 2. Link classification
        XCTAssertEqual(
            Cloud115Service.parse115Link("115://pickcode/ep4k9abc123def456"),
            .pickCode("ep4k9abc123def456")
        )
        XCTAssertEqual(
            Cloud115Service.parse115Link("https://v.anxia.com/?pickcode=e9x2k1abc99887766&share_id=0"),
            .pickCode("e9x2k1abc99887766")
        )
        XCTAssertEqual(
            Cloud115Service.parse115Link("https://115.com/s/sw3ab89cd?password=xy12"),
            .shareLink(shareCode: "sw3ab89cd", receiveCode: "xy12")
        )
        if case .directStream(let url, let name) = Cloud115Service.parse115Link("https://cdnfdfs.115.com/video/Dune.2024.2160p.mkv") {
            XCTAssertEqual(url.host, "cdnfdfs.115.com")
            XCTAssertEqual(name, "Dune.2024.2160p.mkv")
        } else {
            XCTFail("Expected .directStream for 115 CDN link")
        }

        // 3. Offline sign & add responses
        let signJSON = #"{"state":true,"sign":"abc999sign","time":1730001234}"#
        let sign = try Cloud115Service.parseOfflineSignResponse(Data(signJSON.utf8), fallbackUID: "88776655")
        XCTAssertEqual(sign.uid, "88776655")
        XCTAssertEqual(sign.sign, "abc999sign")
        XCTAssertEqual(sign.time, 1730001234)

        let addExistsJSON = #"{"state":false,"errcode":10008,"error_msg":"任务已存在","info_hash":"82ec667f57e140f4fea20e077083d8d5625b187f","name":"欢迎.2160p.mkv"}"#
        let addRes = try Cloud115Service.parseOfflineAddResponse(Data(addExistsJSON.utf8), fallbackName: "fallback")
        XCTAssertTrue(addRes.alreadyExisted)
        XCTAssertEqual(addRes.name, "欢迎.2160p.mkv")

        // 4. Offline tasks & directory files & HLS stream decoding
        let tasksJSON = #"{"state":true,"tasks":[{"info_hash":"82ec667f57e140f4fea20e077083d8d5625b187f","name":"欢迎.2160p","size":6203684555,"percentDone":100,"status":2,"file_id":"29900112233","wp_path_id":"18800012345"}]}"#
        let tasks = try Cloud115Service.parseOfflineTasksResponse(Data(tasksJSON.utf8))
        XCTAssertEqual(tasks.count, 1)
        XCTAssertTrue(tasks[0].isCompleted)
        XCTAssertEqual(tasks[0].fileId, "29900112233")
        XCTAssertEqual(tasks[0].wpPathId, "18800012345")

        // 5. Verify SQLite orders cloud_115 sources ahead of magnet sources even when inserted later
        let db = try LibraryDatabase(path: ":memory:")
        let item = MediaItem(
            id: "prio-test-1",
            title: "Priority Test",
            sources: [
                MediaSource(id: "src-mag", mediaId: "prio-test-1", sourceType: .magnet, displayName: "Magnet", uri: "magnet:?xt=urn:btih:82ec667f57e140f4fea20e077083d8d5625b187f", fileSize: 6_000_000_000),
                MediaSource(id: "src-115", mediaId: "prio-test-1", sourceType: .cloud115, displayName: "115", uri: "115://pickcode/ep4k9abc123def456", fileSize: 6_000_000_000)
            ]
        )
        try db.upsertMediaItem(item)
        let fetched = try XCTUnwrap(try db.fetchAllMedia().first)
        XCTAssertEqual(fetched.sources.map(\.sourceType), [.cloud115, .magnet])

        let filesJSON = #"{"state":true,"data":[{"cid":"29900112233","n":"子目录"},{"fid":"9001","cid":"29900112233","pc":"ep4k9abc123def456","n":"欢迎.2160p.mkv","s":6203684555,"iv":1}]}"#
        let files = try Cloud115Service.parseFilesResponse(Data(filesJSON.utf8))
        XCTAssertEqual(files.count, 2)
        XCTAssertTrue(files[0].isDirectory)
        XCTAssertTrue(files[1].isVideo)
        XCTAssertEqual(files[1].pickCode, "ep4k9abc123def456")

        let videoJSON = #"{"state":true,"file_name":"欢迎.2160p.mkv","play_long":6720,"video_url":"https://v.115.com/hls/master.m3u8?k=123"}"#
        let resolved = try Cloud115Service.parseVideoStreamResponse(
            Data(videoJSON.utf8),
            cookie: "UID=88776655_A1; SEID=xyz",
            userAgent: Cloud115Service.defaultUserAgent
        )
        XCTAssertEqual(resolved.streamURL.absoluteString, "https://v.115.com/hls/master.m3u8?k=123")
        XCTAssertEqual(resolved.fileName, "欢迎.2160p.mkv")
        XCTAssertEqual(resolved.headers["Cookie"], "UID=88776655_A1; SEID=xyz")
    }

    func testAppleCMSVodAndSubscriptionJSONParsing() throws {
        let appleCMSJSON = """
        {
          "code": 1,
          "list": [
            {
              "vod_name": "三体",
              "vod_year": "2023",
              "vod_remarks": "更新至30集",
              "vod_pic": "https://img.example.com/threebody.jpg",
              "vod_time": "2025-01-01 12:00:00",
              "vod_play_from": "webplayer$$$hls_m3u8",
              "vod_play_url": "第01集$https://iframe.example.com/1$$$第01集$https://cdn.example.com/ep1/index.m3u8#第02集$https://cdn.example.com/ep2/index.m3u8"
            }
          ]
        }
        """
        let results = try FeedAggregatorService.parseAppleCMSJSON(
            data: Data(appleCMSJSON.utf8),
            pluginName: "测试点播源"
        )
        XCTAssertEqual(results.count, 1)
        let first = try XCTUnwrap(results.first)
        XCTAssertEqual(first.sourceType, .hlsStream)
        XCTAssertEqual(first.year, 2023)
        XCTAssertEqual(first.posterURL, "https://img.example.com/threebody.jpg")
        XCTAssertEqual(first.episodes.count, 2)
        XCTAssertEqual(first.episodes[0].url, "https://cdn.example.com/ep1/index.m3u8")
        XCTAssertEqual(first.episodes[1].title, "第02集")

        // LibreTV api_site + TVBox sites subscription JSON
        let subJSON = """
        {
          "api_site": {
            "vod1": { "name": "资源一号", "api": "https://vod1.example.com/api.php/provide/vod" },
            "vod2": { "name": "资源二号", "api": "https://vod2.example.com/api.php/provide/vod" }
          },
          "sites": [
            { "name": "重复源", "api": "https://vod1.example.com/api.php/provide/vod" },
            { "name": "TVBox源", "api": "https://tvbox.example.com/api.php/provide/vod" }
          ]
        }
        """
        let plugins = FeedAggregatorService.parseSubscriptionJSON(Data(subJSON.utf8))
        XCTAssertEqual(plugins.count, 3)
        XCTAssertTrue(plugins.allSatisfy { $0.kind == .appleCMS })
    }

    func testSidecarClientBuildsHLSProxyURL() {
        let client = SidecarClient(port: 19527, bearerToken: "secret-tok")
        let upstream = URL(string: "https://cdn.example.com/live/master.m3u8?k=1")!
        let proxied = client.hlsProxyURL(for: upstream, adFilter: true, referer: "https://ref.example.com")
        XCTAssertEqual(proxied.host, "127.0.0.1")
        XCTAssertEqual(proxied.port, 19527)
        XCTAssertEqual(proxied.path, "/api/v1/hls/proxy")
        let comps = URLComponents(url: proxied, resolvingAgainstBaseURL: false)
        let q = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(q["url"], upstream.absoluteString)
        XCTAssertEqual(q["ad_filter"], "true")
        XCTAssertEqual(q["token"], "secret-tok")
        XCTAssertEqual(q["referer"], "https://ref.example.com")
    }

    func testDatabaseV7SkipPolicyWatchHistoryAndIPTVPersistence() throws {
        let db = try LibraryDatabase(path: ":memory:")
        let media = MediaItem(
            id: "v7-series-1",
            title: "繁花",
            releaseYear: 2023,
            posterURL: "https://img.example.com/blossoms.jpg",
            sources: [
                MediaSource(id: "src-mag", mediaId: "v7-series-1", sourceType: .magnet, displayName: "Magnet", uri: "magnet:?xt=urn:btih:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"),
                MediaSource(id: "src-hls", mediaId: "v7-series-1", sourceType: .hlsStream, displayName: "HLS 点播", uri: "https://cdn.example.com/ep1.m3u8"),
                MediaSource(id: "src-115", mediaId: "v7-series-1", sourceType: .cloud115, displayName: "115 高速", uri: "115://pickcode/pc999"),
                MediaSource(id: "src-loc", mediaId: "v7-series-1", sourceType: .localFile, displayName: "本地原盘", uri: "/tmp/blossoms.mkv")
            ]
        )
        try db.upsertMediaItem(media)

        // Verify full source ordering: local_file > cloud_115 > hls_stream > magnet
        let fetched = try XCTUnwrap(try db.fetchMedia(id: "v7-series-1"))
        XCTAssertEqual(fetched.sources.map(\.sourceType), [.localFile, .cloud115, .hlsStream, .magnet])

        // Skip Intro / Outro persistence
        try db.upsertSkipPolicy(MediaSkipPolicy(mediaId: "v7-series-1", skipIntroSeconds: 95, skipOutroSeconds: 120))
        let policy = try XCTUnwrap(try db.fetchSkipPolicy(mediaId: "v7-series-1"))
        XCTAssertEqual(policy.skipIntroSeconds, 95, accuracy: 0.01)
        XCTAssertEqual(policy.skipOutroSeconds, 120, accuracy: 0.01)

        // Watch History join + delete
        try db.upsertSourceProgress(
            SourcePlaybackProgress(sourceId: "src-hls", mediaId: "v7-series-1", positionSeconds: 642, durationSeconds: 2700),
            episodeCode: "S01E04"
        )
        let history = try db.fetchWatchHistory(limit: 20)
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history[0].title, "繁花")
        XCTAssertEqual(history[0].episodeCode, "S01E04")
        XCTAssertEqual(history[0].sourceType, .hlsStream)
        XCTAssertEqual(history[0].positionSeconds, 642, accuracy: 0.1)

        try db.deleteWatchHistoryEntry(sourceId: "src-hls")
        XCTAssertTrue(try db.fetchWatchHistory(limit: 20).isEmpty)

        // IPTV channels CRUD + favorite ordering
        let ch1 = IPTVChannel(name: "CCTV-1 综合", groupTitle: "央视", tvgId: "cctv1", streamURL: "https://iptv.example.com/cctv1.m3u8")
        let ch2 = IPTVChannel(name: "凤凰中文", groupTitle: "港澳", tvgId: "phoenix", streamURL: "https://iptv.example.com/phoenix.m3u8")
        try db.upsertIPTVChannels([ch1, ch2])
        try db.setIPTVChannelFavorite(id: ch2.id, isFavorite: true)
        let savedChannels = try db.fetchIPTVChannels()
        XCTAssertEqual(savedChannels.count, 2)
        XCTAssertEqual(savedChannels[0].name, "凤凰中文")
        XCTAssertTrue(savedChannels[0].isFavorite)
    }

    func testTrendingDiscoverParsersForDoubanAndBangumi() {
        let doubanJSON = """
        {
          "subjects": [
            { "id": "35603727", "title": "沙丘2", "rate": "8.2", "cover": "https://img1.doubanio.com/dune2.jpg", "is_new": false },
            { "id": "36000001", "title": "新片测试", "rate": "", "cover": "https://img1.doubanio.com/new.jpg", "is_new": true }
          ]
        }
        """
        let doubanCards = TrendingDiscoverService.parseDoubanSubjects(data: Data(doubanJSON.utf8), mediaType: .movie)
        XCTAssertEqual(doubanCards.count, 2)
        XCTAssertEqual(doubanCards[0].title, "沙丘2")
        XCTAssertEqual(doubanCards[0].score ?? 0, 8.2, accuracy: 0.01)
        XCTAssertEqual(doubanCards[1].sourceBadge, "豆瓣新片")

        let bgmJSON = """
        [
          {
            "weekday": { "id": 1, "cn": "星期一" },
            "items": [
              { "id": 1001, "name": "Monday Anime", "name_cn": "周一新番", "air_date": "2026-04-06", "rating": { "score": 7.8 }, "images": { "large": "https://lain.bgm.tv/1001.jpg" } }
            ]
          },
          {
            "weekday": { "id": 5, "cn": "星期五" },
            "items": [
              { "id": 1005, "name": "Friday Anime", "name_cn": "周五神作", "air_date": "2026-04-10", "rating": { "score": 8.9 }, "images": { "large": "https://lain.bgm.tv/1005.jpg" } }
            ]
          }
        ]
        """
        let bgmCards = TrendingDiscoverService.parseBangumiCalendar(data: Data(bgmJSON.utf8), preferredWeekday: 5)
        XCTAssertEqual(bgmCards.count, 2)
        XCTAssertEqual(bgmCards[0].title, "周五神作")
        XCTAssertEqual(bgmCards[0].year, 2026)
        XCTAssertEqual(bgmCards[0].sourceBadge, "Bangumi · 星期五")
    }

    func testIPTVM3UAndXMLTVEPGParsing() throws {
        let m3u = """
        #EXTM3U
        #EXTINF:-1 tvg-id="cctv1" tvg-logo="https://logo.example.com/cctv1.png" group-title="央视高清",CCTV-1 综合
        https://stream.example.com/cctv1.m3u8
        #EXTINF:-1 tvg-id="cctv5" group-title="体育",CCTV-5 体育
        https://stream.example.com/cctv5.m3u8
        """
        let channels = IPTVService.parseM3U(m3u)
        XCTAssertEqual(channels.count, 2)
        XCTAssertEqual(channels[0].name, "CCTV-1 综合")
        XCTAssertEqual(channels[0].groupTitle, "央视高清")
        XCTAssertEqual(channels[0].tvgId, "cctv1")
        XCTAssertEqual(channels[0].logoURL, "https://logo.example.com/cctv1.png")

        let xmltv = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tv>
          <programme start="20260401190000 +0800" stop="20260401193000 +0800" channel="cctv1">
            <title lang="zh">新闻联播</title>
          </programme>
          <programme start="20260401193000 +0800" stop="20260401200000 +0800" channel="cctv1">
            <title lang="zh">焦点访谈</title>
          </programme>
        </tv>
        """
        let epgMap = IPTVService.parseXMLTV(Data(xmltv.utf8))
        let midTime = try XCTUnwrap(IPTVService.parseXMLTVTimestamp("20260401191500 +0800"))
        let pair = IPTVService.currentAndNextProgram(
            for: channels[0],
            in: epgMap,
            at: Date(timeIntervalSince1970: midTime)
        )
        XCTAssertEqual(pair.current?.title, "新闻联播")
        XCTAssertEqual(pair.next?.title, "焦点访谈")
    }

    func testDoubanPublicSuggestAndSubjectJSONLDEnrichment() throws {
        let suggestJSON = """
        [
          {
            "id": "3016187",
            "title": "权力的游戏 第一季",
            "sub_title": "Game of Thrones",
            "year": "2011",
            "img": "https://img1.doubanio.com/view/photo/s_ratio_poster/public/p12345.jpg",
            "type": "movie",
            "episode": "10"
          }
        ]
        """
        let base = try XCTUnwrap(DoubanSyncService.parseSuggestResponse(
            data: Data(suggestJSON.utf8),
            targetYear: 2011,
            preferredType: .tv
        ))
        XCTAssertEqual(base.doubanId, "3016187")
        XCTAssertEqual(base.subTitle, "Game of Thrones")
        XCTAssertEqual(base.mediaType, .tv)
        XCTAssertTrue(base.posterURL?.contains("/l_ratio_poster/") == true)

        let html = """
        <html><body>
        <div id="info"><span>IMDb:</span> tt0944947</div>
        <script type="application/ld+json">
        {
          "@type": "TVSeries",
          "name": "权力的游戏 第一季",
          "image": "https://img1.doubanio.com/view/photo/s_ratio_poster/public/p99999.jpg",
          "datePublished": "2011-04-17",
          "description": "故事发生在维斯特洛大陆七大王国。",
          "director": [{"name": "蒂莫西·范·帕腾 Tim Van Patten"}],
          "actor": [{"name": "肖恩·宾 Sean Bean"}, {"name": "艾米莉亚·克拉克 Emilia Clarke"}],
          "aggregateRating": {"ratingValue": "9.5", "ratingCount": "620000"}
        }
        </script>
        </body></html>
        """
        let enriched = DoubanSyncService.parseSubjectPageMetadata(html: html, fallback: base)
        XCTAssertEqual(enriched.imdbId, "tt0944947")
        XCTAssertEqual(enriched.score ?? 0, 9.5, accuracy: 0.01)
        XCTAssertEqual(enriched.voteCount, 620000)
        XCTAssertEqual(enriched.director, "蒂莫西·范·帕腾")
        XCTAssertEqual(enriched.cast.count, 2)
        XCTAssertTrue(enriched.overview.contains("维斯特洛"))
    }

    func testMultiSeasonCloud115FolderGroupingAndEpisodeSeasonExtraction() throws {
        XCTAssertEqual(EpisodeOrderingService.extractSeasonNumber(fromFolderName: "Season 2"), 2)
        XCTAssertEqual(EpisodeOrderingService.extractSeasonNumber(fromFolderName: "S03"), 3)
        XCTAssertEqual(EpisodeOrderingService.extractSeasonNumber(fromFolderName: "第十二季"), 12)
        XCTAssertEqual(EpisodeOrderingService.extractSeasonNumber(fromFolderName: "第4季"), 4)

        let scanned: [Cloud115ScannedVideo] = [
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "1", categoryId: "10", pickCode: "pc_s1e1", name: "01.mkv", sizeBytes: 2_100_000_000, isDirectory: false, isVideo: true),
                folderPath: ["美剧", "权力的游戏 (2011)", "Season 1"]
            ),
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "2", categoryId: "10", pickCode: "pc_s1e2", name: "02.mkv", sizeBytes: 2_200_000_000, isDirectory: false, isVideo: true),
                folderPath: ["美剧", "权力的游戏 (2011)", "Season 1"]
            ),
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "3", categoryId: "20", pickCode: "pc_s2e1", name: "第01集.mp4", sizeBytes: 2_500_000_000, isDirectory: false, isVideo: true),
                folderPath: ["美剧", "权力的游戏 (2011)", "第二季"]
            ),
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "4", categoryId: "30", pickCode: "pc_s3e9", name: "Game.of.Thrones.S03E09.2160p.mkv", sizeBytes: 4_800_000_000, isDirectory: false, isVideo: true),
                folderPath: ["美剧", "权力的游戏 (2011)", "S03"]
            ),
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "5", categoryId: "40", pickCode: "pc_mov1", name: "奥本海默.2023.2160p.HDR.mkv", sizeBytes: 18_000_000_000, isDirectory: false, isVideo: true),
                folderPath: ["电影"]
            )
        ]

        let grouped = Cloud115Service.groupScannedVideos(scanned)
        XCTAssertEqual(grouped.count, 2)

        let tv = try XCTUnwrap(grouped.first { $0.mediaType == .tv })
        XCTAssertEqual(tv.title, "权力的游戏")
        XCTAssertEqual(tv.releaseYear, 2011)
        XCTAssertEqual(tv.seasonCount, 3)
        XCTAssertEqual(tv.episodes.count, 4)
        XCTAssertEqual(tv.episodes.map { "\($0.seasonNumber)-\($0.episodeNumber)" }, ["1-1", "1-2", "2-1", "3-9"])

        let movie = try XCTUnwrap(grouped.first { $0.mediaType == .movie })
        XCTAssertEqual(movie.title, "奥本海默")
        XCTAssertEqual(movie.releaseYear, 2023)
    }

    func testCloud115FiltersSmallAdsCompanionClipsAndMergesDuplicateMovies() throws {
        let scanned: [Cloud115ScannedVideo] = [
            // Tiny 25MB ad clip -> dropped
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "a1", categoryId: "100", pickCode: "pc_ad1", name: "奥本海默.mp4", sizeBytes: 25_000_000, isDirectory: false, isVideo: true),
                folderPath: ["电影", "奥本海默.2023"]
            ),
            // Keyword promo clip even if 200MB -> dropped
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "a2", categoryId: "100", pickCode: "pc_ad2", name: "最新电影地址发布页防走丢.mp4", sizeBytes: 200_000_000, isDirectory: false, isVideo: true),
                folderPath: ["电影", "奥本海默.2023"]
            ),
            // Same-folder 250MB bonus clip next to 18GB feature -> pruned (< 25% & < 800MB)
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "a3", categoryId: "100", pickCode: "pc_clip", name: "Oppenheimer.2023.extra.clip.mkv", sizeBytes: 250_000_000, isDirectory: false, isVideo: true),
                folderPath: ["电影", "奥本海默.2023"]
            ),
            // Main 4K feature (18GB)
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "m1", categoryId: "100", pickCode: "pc_4k", name: "奥本海默.2023.2160p.HDR.mkv", sizeBytes: 18_000_000_000, isDirectory: false, isVideo: true),
                folderPath: ["电影", "奥本海默.2023"]
            ),
            // Second legitimate 1080p version in another folder (4GB) -> merged as alternate source, NOT a duplicate card!
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "m2", categoryId: "200", pickCode: "pc_1080", name: "奥本海默.2023.1080p.mkv", sizeBytes: 4_000_000_000, isDirectory: false, isVideo: true),
                folderPath: ["电影", "1080p备份"]
            )
        ]

        let grouped = Cloud115Service.groupScannedVideos(scanned)
        XCTAssertEqual(grouped.count, 1)
        let only = try XCTUnwrap(grouped.first)
        XCTAssertEqual(only.title, "奥本海默")
        XCTAssertEqual(only.primaryFile.pickCode, "pc_4k")
        XCTAssertEqual(only.alternateFiles.map(\.pickCode), ["pc_1080"])
    }

    func testRealWorldChineseReleasesDurationFilteringAndTVGrouping() throws {
        // 1. Short-duration ad videos are filtered even if file size is large; safe folders like "Spider-Man" are NOT skipped
        XCTAssertFalse(Cloud115Service.isJunkFolderName("Spider-Man (2002)"))
        XCTAssertTrue(Cloud115Service.isJunkFolderName("SP"))
        XCTAssertTrue(Cloud115Service.isJunkOrAdVideo(fileName: "Movie.mp4", sizeBytes: 300_000_000, durationSeconds: 95, isEpisode: false))
        XCTAssertTrue(Cloud115Service.isJunkOrAdVideo(fileName: "S01E01.mp4", sizeBytes: 120_000_000, durationSeconds: 60, isEpisode: true))
        XCTAssertTrue(Cloud115Service.isJunkOrAdVideo(fileName: "[DBD-Raws][花束般的恋爱][特典映像][01][480P][DVDRip].mkv", sizeBytes: 220_000_000, isEpisode: false))

        // 2. Real-world Chinese movie & TV filename cleaning
        XCTAssertEqual(MediaFilenameParser.parse("阳光电影dygod.org.初吻.2025.HD.1080P.日语中字.mkv").cleanTitle, "初吻")
        XCTAssertEqual(MediaFilenameParser.parse("追捕.HD1280超清国日三语中字.mp4").cleanTitle, "追捕")
        XCTAssertEqual(MediaFilenameParser.parse("七武士.BD720P超清日语中字.mp4").cleanTitle, "七武士")
        XCTAssertEqual(MediaFilenameParser.parse("情书BD国日粤3语中字[电影天堂www.dy2018.com].mkv").cleanTitle, "情书")
        XCTAssertEqual(MediaFilenameParser.parse("[DBD-Raws][花束般的恋爱][1080P][BDRip][HEVC-10bit][FLAC].mkv").cleanTitle, "花束般的恋爱")
        XCTAssertEqual(MediaFilenameParser.parse("人生切割术.Severance.S01E03.2022.2160p.ATVP.WEB-DL.mkv").cleanTitle, "人生切割术 Severance")
        XCTAssertEqual(MediaFilenameParser.parse("神探夏洛克.Sherlock.S03E03.2014.BD1080P.mkv").cleanTitle, "神探夏洛克 Sherlock")
        XCTAssertEqual(MediaFilenameParser.parse("[电影天堂www.dy2018.com]不死法医 第一季第01集[中英双字].mp4").cleanTitle, "不死法医")
        XCTAssertEqual(MediaFilenameParser.parse("不死法医01.mp4").cleanTitle, "不死法医")
        XCTAssertEqual(MediaFilenameParser.parse("阳光电影dygod.org.帝王计划：怪兽遗产第一季01集中英双字.mkv").cleanTitle, "帝王计划：怪兽遗产")
        XCTAssertEqual(MediaFilenameParser.parse("摩登家庭.H265.1080P.SE04.24.mkv").cleanTitle, "摩登家庭")
        XCTAssertEqual(MediaFilenameParser.parse("破产姐妹 全6季").cleanTitle, "破产姐妹")
        XCTAssertEqual(MediaFilenameParser.parse("英雄全四季").cleanTitle, "英雄")
        XCTAssertEqual(MediaFilenameParser.parse("邪恶力量 S01-S14 Supernatural").cleanTitle, "邪恶力量")

        // 3. Episode extraction for SE04.24, 第一季01集, 不死法医01, and S02E01 folder fallback
        let seMod = try XCTUnwrap(EpisodeOrderingService.extractSeasonAndEpisode(from: "摩登家庭.H265.1080P.SE04.24.mkv"))
        XCTAssertEqual(seMod.season, 4)
        XCTAssertEqual(seMod.episode, 24)

        let seMon = try XCTUnwrap(EpisodeOrderingService.extractSeasonAndEpisode(from: "阳光电影dygod.org.帝王计划：怪兽遗产第一季01集中英双字.mkv"))
        XCTAssertEqual(seMon.season, 1)
        XCTAssertEqual(seMon.episode, 1)

        let gotInferred = EpisodeOrderingService.inferSeriesTitleAndYear(
            filename: "S02E01.The.North.Remembers.BDRemux.mkv",
            folderPath: ["美剧", "权力的游戏", "中英双语字幕二"]
        )
        XCTAssertEqual(gotInferred.title, "权力的游戏")

        // 4. Grouping: 不死法医 第一季第01集 + 不死法医02 + 不死法医10 -> ONE single TV series with 3 episodes!
        let scanned: [Cloud115ScannedVideo] = [
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "f1", categoryId: "c1", pickCode: "pc1", name: "[电影天堂www.dy2018.com]不死法医 第一季第01集[中英双字].mp4", sizeBytes: 450_000_000, durationSeconds: 2600, isDirectory: false, isVideo: true),
                folderPath: ["美剧", "不死法医"]
            ),
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "f2", categoryId: "c1", pickCode: "pc2", name: "不死法医02.mp4", sizeBytes: 490_000_000, durationSeconds: 2600, isDirectory: false, isVideo: true),
                folderPath: ["美剧", "不死法医"]
            ),
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "f3", categoryId: "c1", pickCode: "pc3", name: "不死法医10.mp4", sizeBytes: 480_000_000, durationSeconds: 2600, isDirectory: false, isVideo: true),
                folderPath: ["美剧", "不死法医"]
            )
        ]
        let grouped = Cloud115Service.groupScannedVideos(scanned)
        XCTAssertEqual(grouped.count, 1)
        XCTAssertEqual(grouped[0].mediaType, .tv)
        XCTAssertEqual(grouped[0].title, "不死法医")
        XCTAssertEqual(grouped[0].episodes.map(\.episodeNumber), [1, 2, 10])

        // 5. IMDb ASCII extractor rejects numeric/site/codec noise
        XCTAssertEqual(IMDbLookupService.extractMeaningfulEnglishQuery(from: "不死法医 第一季第01集"), "")
        XCTAssertEqual(IMDbLookupService.extractMeaningfulEnglishQuery(from: "摩登家庭 H265 1080P"), "")
        XCTAssertEqual(IMDbLookupService.extractMeaningfulEnglishQuery(from: "追捕 HD1280"), "")
        XCTAssertEqual(IMDbLookupService.extractMeaningfulEnglishQuery(from: "阳光电影 dygod org 初吻"), "")
        XCTAssertEqual(IMDbLookupService.extractMeaningfulEnglishQuery(from: "人生切割术 Severance"), "Severance")
    }

    func testCloud115FolderAssistedUnificationSingleMovieAndCollectionGuard() throws {
        // 1. Live `files/get_info` breadcrumb parser extracts clean 115 folder suggestion
        let fileInfoJSON = """
        {
          "state": true,
          "data": {
            "file_name": "S02E01.The.North.Remembers.BDRemux.mkv",
            "pick_code": "pc_got_s2e1",
            "paths": [
              {"file_id": "0", "file_name": "根目录"},
              {"file_id": "10", "file_name": "美剧"},
              {"file_id": "20", "file_name": "权力的游戏 (2011)"},
              {"file_id": "30", "file_name": "Season 2"}
            ]
          }
        }
        """
        let info = try XCTUnwrap(Cloud115Service.parseFileInfoResponse(Data(fileInfoJSON.utf8)))
        XCTAssertEqual(info.folderPath, ["根目录", "美剧", "权力的游戏 (2011)", "Season 2"])
        XCTAssertEqual(info.suggestedTitles, ["权力的游戏"])
        XCTAssertEqual(info.dedicatedFolderNode, Cloud115PathNode(cid: "20", name: "权力的游戏 (2011)"))

        let bbSE = try XCTUnwrap(EpisodeOrderingService.extractSeasonAndEpisode(
            from: "绝命毒师.Breaking Bad Season.BD.DTS.HEVC.1080P.English.简英双语字幕.SE01.01.mkv"
        ))
        XCTAssertEqual(bbSE.season, 1)
        XCTAssertEqual(bbSE.episode, 1)

        // Verify `files/video` JSON shape (`file_name`, `file_id`, `parent_id`) and array `data: [{...}]` shape
        let videoInfoJSON = """
        {"state": true, "file_name": "绝命毒师.Breaking Bad Season.BD.DTS.HEVC.1080P.English.简英双语字幕.SE01.01.mkv", "file_id": "99887766", "parent_id": "55443322", "pick_code": "bari03llv2w3488gu"}
        """
        let vInfo = try XCTUnwrap(Cloud115Service.parseFileInfoResponse(Data(videoInfoJSON.utf8)))
        XCTAssertEqual(vInfo.fileId, "99887766")
        XCTAssertEqual(vInfo.parentCID, "55443322")
        XCTAssertTrue(vInfo.fileName.contains("SE01.01"))

        let arrayDataJSON = """
        {"state": true, "data": [{"file_name": "真爱如血.1080P.H265.SE07.10.mkv", "cid": "77665544", "paths": [{"file_id": "0", "file_name": "根目录"}, {"file_id": "77665544", "file_name": "真爱如血"}]}]}
        """
        let aInfo = try XCTUnwrap(Cloud115Service.parseFileInfoResponse(Data(arrayDataJSON.utf8)))
        XCTAssertEqual(aInfo.parentCID, "77665544")
        XCTAssertEqual(aInfo.dedicatedFolderNode, Cloud115PathNode(cid: "77665544", name: "真爱如血"))

        // 2. Heterogeneous episode names inside the SAME 115 show folder unify into ONE series named after the 115 folder!
        let scanned: [Cloud115ScannedVideo] = [
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "1", categoryId: "c_show", pickCode: "pc_e1", name: "[电影天堂www.dy2018.com]不死法医 第一季第01集[中英双字].mp4", sizeBytes: 450_000_000, durationSeconds: 2600, isDirectory: false, isVideo: true),
                folderPath: ["美剧", "不死法医 (2014)"]
            ),
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "2", categoryId: "c_show", pickCode: "pc_e2", name: "永恒.Forever.S01E02.1080p.WEB-DL.mkv", sizeBytes: 1_200_000_000, durationSeconds: 2600, isDirectory: false, isVideo: true),
                folderPath: ["美剧", "不死法医 (2014)"]
            ),
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "3", categoryId: "c_show", pickCode: "pc_e3", name: "不死法医03.mp4", sizeBytes: 480_000_000, durationSeconds: 2600, isDirectory: false, isVideo: true),
                folderPath: ["美剧", "不死法医 (2014)"]
            ),
            // 3. Dedicated single-movie folder adopts clean Chinese folder title over English filename
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "4", categoryId: "c_mov1", pickCode: "pc_m1", name: "We.Made.a.Beautiful.Bouquet.2021.2160p.WEB-DL.mkv", sizeBytes: 8_500_000_000, durationSeconds: 7400, isDirectory: false, isVideo: true),
                folderPath: ["日本电影", "花束般的恋爱 (2021)"]
            ),
            // 4. Multi-movie collection folder keeps individual movie titles (must NOT collapse into "岩井俊二合集")
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "5", categoryId: "c_col", pickCode: "pc_c1", name: "情书.1995.1080p.mkv", sizeBytes: 3_200_000_000, durationSeconds: 7000, isDirectory: false, isVideo: true),
                folderPath: ["日本电影", "岩井俊二合集"]
            ),
            Cloud115ScannedVideo(
                file: Cloud115FileItem(fileId: "6", categoryId: "c_col", pickCode: "pc_c2", name: "燕尾蝶.1996.1080p.mkv", sizeBytes: 3_500_000_000, durationSeconds: 8800, isDirectory: false, isVideo: true),
                folderPath: ["日本电影", "岩井俊二合集"]
            )
        ]

        let grouped = Cloud115Service.groupScannedVideos(scanned)
        XCTAssertEqual(grouped.count, 4)

        let forever = try XCTUnwrap(grouped.first { $0.mediaType == .tv })
        XCTAssertEqual(forever.title, "不死法医")
        XCTAssertEqual(forever.releaseYear, 2014)
        XCTAssertEqual(forever.episodes.map(\.episodeNumber), [1, 2, 3])
        XCTAssertEqual(forever.folderPath, ["美剧", "不死法医 (2014)"])

        let movies = grouped.filter { $0.mediaType == .movie }
        let movieTitles = Set(movies.map(\.title))
        XCTAssertEqual(movieTitles, Set(["花束般的恋爱", "情书", "燕尾蝶"]))
    }

    func testZipComicArchiveNaturalSortingAndDeflateExtraction() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zreel-zip-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let zipURL = tempDir.appendingPathComponent("SampleComic.zip")
        let page1Payload = Data("FAKE_JPG_PAGE_01_HEADER_PAYLOAD_1234567890".utf8)
        let page2Payload = Data("FAKE_JPG_PAGE_02_HEADER_PAYLOAD_ABCDEFGHIJ".utf8)
        let page10Payload = Data("FAKE_JPG_PAGE_10_HEADER_PAYLOAD_ZZZZZZZZZZ".utf8)

        try createZipArchive(at: zipURL, entries: [
            ("chapter1/10.jpg", page10Payload),
            ("chapter1/2.jpg", page2Payload),
            ("chapter1/1.jpg", page1Payload),
            ("__MACOSX/chapter1/._1.jpg", Data("junk".utf8)),
            ("chapter1/readme.txt", Data("ignore me".utf8))
        ])

        let archive = try ZipComicArchive.open(at: zipURL)
        XCTAssertEqual(archive.pages.map(\.fileName), ["1.jpg", "2.jpg", "10.jpg"])
        XCTAssertEqual(try archive.extractPageData(at: 0), page1Payload)
        XCTAssertEqual(try archive.extractPageData(at: 1), page2Payload)
        XCTAssertEqual(try archive.extractPageData(at: 2), page10Payload)
    }

    func testComicBatchImporterRecursivelyImportsFoldersAndDeduplicates() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("zreel-batch-comics-\(UUID().uuidString)")
        let seriesDir = tempRoot.appendingPathComponent("SlamDunk")
        let miscDir = tempRoot.appendingPathComponent("Misc")
        let coversDir = tempRoot.appendingPathComponent("Covers")
        try FileManager.default.createDirectory(at: seriesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: miscDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let vol1 = seriesDir.appendingPathComponent("Vol.01_1990.zip")
        let vol2 = seriesDir.appendingPathComponent("Vol.02.cbz")
        let nonComic = miscDir.appendingPathComponent("docs_only.zip")
        let imgPayload = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])

        try createZipArchive(at: vol1, entries: [("001.jpg", imgPayload), ("002.jpg", imgPayload)])
        try createZipArchive(at: vol2, entries: [("01.png", imgPayload), ("02.png", imgPayload), ("03.png", imgPayload)])
        try createZipArchive(at: nonComic, entries: [("notes.txt", Data("no images here".utf8))])

        let db = try LibraryDatabase(path: ":memory:")

        let report1 = try ComicBatchImporter.importComics(
            from: [tempRoot],
            database: db,
            coverCacheDirectory: coversDir
        )

        XCTAssertEqual(report1.scannedArchiveCount, 3)
        XCTAssertEqual(report1.importedItems.count, 2)
        XCTAssertEqual(report1.skippedNonComicCount, 1)
        XCTAssertEqual(report1.skippedDuplicateCount, 0)
        XCTAssertTrue(report1.errors.isEmpty)

        let comics = try db.fetchAllMedia(mediaType: .comic)
        XCTAssertEqual(comics.count, 2)
        XCTAssertEqual(comics[0].seriesName, "SlamDunk")
        XCTAssertEqual(comics[0].pageCount, 2)
        XCTAssertEqual(comics[0].releaseYear, 1990)
        XCTAssertNotNil(comics[0].posterURL)
        if let posterURLStr = comics[0].posterURL, let fileURL = URL(string: posterURLStr) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        }
        XCTAssertEqual(comics[1].pageCount, 3)

        let ftsMatches = try db.fetchAllMedia(searchQuery: "SlamDunk", mediaType: .comic)
        XCTAssertEqual(ftsMatches.count, 2)

        let report2 = try ComicBatchImporter.importComics(
            from: [tempRoot],
            database: db,
            coverCacheDirectory: coversDir
        )
        XCTAssertEqual(report2.importedItems.count, 0)
        XCTAssertEqual(report2.skippedDuplicateCount, 2)
        XCTAssertEqual(report2.skippedNonComicCount, 1)
    }

    private func createZipArchive(at destinationURL: URL, entries: [(String, Data)]) throws {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("zreel-zip-stage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }

        for (relPath, data) in entries {
            let fileURL = staging.appendingPathComponent(relPath)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL)
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = staging
        proc.arguments = ["-r", "-q", destinationURL.path, "."]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0, "Failed to create test zip at \(destinationURL.path)")
    }

    private func gzipCompress(_ data: Data) -> Data {
        var stream = z_stream()
        deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, MAX_WBITS + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        defer { deflateEnd(&stream) }
        var out = Data(count: max(64, data.count + 64))
        var outLen = 0
        data.withUnsafeBytes { inBuf in
            out.withUnsafeMutableBytes { outBuf in
                stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBuf.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(data.count)
                stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(outBuf.count)
                deflate(&stream, Z_FINISH)
                outLen = outBuf.count - Int(stream.avail_out)
            }
        }
        out.count = outLen
        return out
    }
}
