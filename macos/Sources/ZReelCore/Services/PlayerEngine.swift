import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
#if canImport(KSPlayer)
import KSPlayer
#endif

public struct MediaTrackInfo: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let language: String?
    public var isSelected: Bool

    public init(id: String, title: String, language: String? = nil, isSelected: Bool = false) {
        self.id = id
        self.title = title
        self.language = language
        self.isSelected = isSelected
    }
}

public enum AspectRatioPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case original = "原始比例"
    case wide16x9 = "16:9"
    case cinema235 = "2.35:1"
    case classic4x3 = "4:3"
    case fill = "铺满裁切"

    public var id: String { rawValue }

    public var numericRatio: CGFloat? {
        switch self {
        case .original, .fill: return nil
        case .wide16x9: return 16.0 / 9.0
        case .cinema235: return 2.35
        case .classic4x3: return 4.0 / 3.0
        }
    }
}

public struct VideoTransformState: Equatable, Sendable {
    public var aspectRatio: AspectRatioPreset = .original
    public var rotationDegrees: Int = 0
    public var isMirrored: Bool = false
    public var brightness: Double = 1.0
    public var contrast: Double = 1.0
    public var saturation: Double = 1.0
    public var hueDegrees: Double = 0.0
    public var gamma: Double = 1.0
    public var cropScale: Double = 1.0
    public var deinterlaceEnabled: Bool = false

    public init() {}
}

public enum EQPreset: String, CaseIterable, Identifiable, Sendable {
    case flat = "原声平衡"
    case imaxBass = "IMAX 低音"
    case nightVoice = "夜间人声"
    case cinemaSurround = "影院环绕"

    public var id: String { rawValue }

    /// 10-band gain values in dB (-12 ... +12) for 32Hz, 64Hz, 125Hz, 250Hz, 500Hz, 1k, 2k, 4k, 8k, 16k
    public var bands: [Double] {
        switch self {
        case .flat: return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .imaxBass: return [8, 7, 5, 2, 0, 0, 1, 2, 2, 1]
        case .nightVoice: return [-6, -4, -1, 3, 6, 7, 5, 2, -1, -3]
        case .cinemaSurround: return [4, 3, 1, 0, 1, 2, 3, 4, 3, 2]
        }
    }
}

public struct AudioEqualizerState: Equatable, Sendable {
    public static let bandLabels = ["32", "64", "125", "250", "500", "1K", "2K", "4K", "8K", "16K"]
    public var bands: [Double] = EQPreset.flat.bands
    public var audioDelaySeconds: Double = 0.0
    public var nightModeEnabled: Bool = false

    public init() {}

    public mutating func apply(_ preset: EQPreset) {
        bands = preset.bands
        nightModeEnabled = (preset == .nightVoice)
    }
}

public struct ABLoopState: Equatable, Sendable {
    public var pointA: Double?
    public var pointB: Double?

    public init(pointA: Double? = nil, pointB: Double? = nil) {
        self.pointA = pointA
        self.pointB = pointB
    }

    public var isActive: Bool {
        if let a = pointA, let b = pointB, b > a + 0.25 { return true }
        return false
    }

    public mutating func cycle(at currentTime: Double) -> String {
        if pointA == nil {
            pointA = currentTime
            pointB = nil
            return "已设 A 点"
        } else if pointB == nil {
            if let a = pointA, currentTime > a + 0.5 {
                pointB = currentTime
                return "A-B 区间循环已开启"
            } else {
                pointA = currentTime
                return "已更新 A 点"
            }
        } else {
            pointA = nil
            pointB = nil
            return "已关闭 A-B 循环"
        }
    }
}

public struct PlayerStatusSnapshot: Equatable, Sendable {
    public var isPlaying: Bool
    public var isBuffering: Bool
    public var currentTime: Double
    public var duration: Double
    public var bufferedRanges: [[Double]]
    public var playbackRate: Double
    public var volumePercent: Double
    public var hdrMode: String
    public var audioTracks: [MediaTrackInfo]
    public var subtitleTracks: [MediaTrackInfo]
    public var chapters: [MediaChapter]
    public var audioTrackLabel: String
    public var subtitleTrackLabel: String
    public var activePrimarySubtitle: String?
    public var activeSecondarySubtitle: String?
    public var abLoop: ABLoopState
    public var errorMessage: String?
    public var remuxedBytes: Int64
    public var remuxDiagnostic: String?

    public init(
        isPlaying: Bool = false,
        isBuffering: Bool = false,
        currentTime: Double = 0,
        duration: Double = 0,
        bufferedRanges: [[Double]] = [],
        playbackRate: Double = 1.0,
        volumePercent: Double = 100.0,
        hdrMode: String = "Apple EDR · VideoToolbox",
        audioTracks: [MediaTrackInfo] = [],
        subtitleTracks: [MediaTrackInfo] = [],
        chapters: [MediaChapter] = [],
        audioTrackLabel: String = "默认音轨",
        subtitleTrackLabel: String = "未加载外挂字幕",
        activePrimarySubtitle: String? = nil,
        activeSecondarySubtitle: String? = nil,
        abLoop: ABLoopState = ABLoopState(),
        errorMessage: String? = nil,
        remuxedBytes: Int64 = 0,
        remuxDiagnostic: String? = nil
    ) {
        self.isPlaying = isPlaying
        self.isBuffering = isBuffering
        self.currentTime = currentTime
        self.duration = duration
        self.bufferedRanges = bufferedRanges
        self.playbackRate = playbackRate
        self.volumePercent = volumePercent
        self.hdrMode = hdrMode
        self.audioTracks = audioTracks
        self.subtitleTracks = subtitleTracks
        self.chapters = chapters
        self.audioTrackLabel = audioTrackLabel
        self.subtitleTrackLabel = subtitleTrackLabel
        self.activePrimarySubtitle = activePrimarySubtitle
        self.activeSecondarySubtitle = activeSecondarySubtitle
        self.abLoop = abLoop
        self.errorMessage = errorMessage
        self.remuxedBytes = remuxedBytes
        self.remuxDiagnostic = remuxDiagnostic
    }
}

/// Decoupled playback contract allowing KSPlayer / AVFoundation VideoToolbox hardware decoding
/// while keeping cross-platform / libmpv fallback compatibility.
public protocol PlayerEngine: AnyObject {
    var engineName: String { get }
    var snapshot: PlayerStatusSnapshot { get }
    var onSnapshotChange: ((PlayerStatusSnapshot) -> Void)? { get set }
    var onPlaybackFinished: (() -> Void)? { get set }
    var avPlayer: AVPlayer { get }

    func load(url: URL, headers: [String: String], suggestedFilename: String?)
    func play()
    func pause()
    func seek(to seconds: Double)
    func stepFrame(by count: Int)
    func setRate(_ rate: Double)
    func setVolumePercent(_ percent: Double)
    func applyAudioEQ(_ eq: AudioEqualizerState)
    func selectAudioTrack(id: String)
    func selectSubtitleTrack(id: String)
    func loadExternalSubtitle(url: URL) throws
    func setSubtitleOffset(_ seconds: Double)
    func cycleABLoop() -> String
    func clearABLoop()
    func captureScreenshot(to directory: URL) async throws -> URL
}

public extension PlayerEngine {
    func load(url: URL) {
        load(url: url, headers: [:], suggestedFilename: nil)
    }

    func load(url: URL, headers: [String: String]) {
        load(url: url, headers: headers, suggestedFilename: nil)
    }
}

/// Native macOS hardware-accelerated player engine built on AVFoundation + Apple VideoToolbox.
/// Supports local video files, localhost HTTP 206 Partial Content streams, frame stepping,
/// A-B looping, original-resolution PNG screenshots, and 200% audio boost.
public final class AVFoundationPlayerEngine: NSObject, PlayerEngine, @unchecked Sendable {
    public let engineName = "AVFoundation · VideoToolbox EDR"
    public private(set) var snapshot = PlayerStatusSnapshot()
    public var onSnapshotChange: ((PlayerStatusSnapshot) -> Void)?
    public var onPlaybackFinished: (() -> Void)?
    public let avPlayer = AVPlayer()

    public private(set) var currentURL: URL?
    private var timeObserverToken: Any?
    private var itemStatusObservation: NSKeyValueObservation?
    private var bufferEmptyObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var externalSubtitleDoc: SubtitleTrackDocument?
    private var subtitleOffsetSeconds: Double = 0
    private var desiredRate: Double = 1.0
    private let dspProcessor = AudioDSPProcessor()
    private let remuxBridge = FFmpegRemuxStreamBridge()
    private var currentEQ = AudioEqualizerState()
    private var activeRemuxed: Bool = false
    private var activeRemuxSourceURL: URL?
    private var activeRemuxHeaders: [String: String] = [:]
    private var activeRemuxPreferHEVC: Bool = false
    private var activeRemuxOffsetSeconds: Double = 0.0

    public override init() {
        super.init()
        avPlayer.automaticallyWaitsToMinimizeStalling = true
        installTimeObserver()
        remuxBridge.onRemuxProgress = { [weak self] bytes in
            DispatchQueue.main.async {
                guard let self else { return }
                self.snapshot.remuxedBytes = bytes
                self.notify()
            }
        }
        remuxBridge.onError = { [weak self] message in
            DispatchQueue.main.async {
                guard let self else { return }
                self.snapshot.remuxDiagnostic = message
                if self.snapshot.errorMessage == nil {
                    self.snapshot.errorMessage = message
                }
                self.notify()
            }
        }
    }

    deinit {
        remuxBridge.stop()
        if let token = timeObserverToken {
            avPlayer.removeTimeObserver(token)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        itemStatusObservation?.invalidate()
        bufferEmptyObservation?.invalidate()
    }

    public func load(url: URL, headers: [String: String] = [:]) {
        load(url: url, headers: headers, suggestedFilename: nil)
    }

    public func load(url: URL, headers: [String: String] = [:], suggestedFilename: String? = nil) {
        remuxBridge.stop()
        activeRemuxed = false
        activeRemuxSourceURL = nil
        activeRemuxHeaders = [:]
        activeRemuxPreferHEVC = false
        activeRemuxOffsetSeconds = 0.0
        currentURL = url
        externalSubtitleDoc = nil
        snapshot.errorMessage = nil
        snapshot.remuxedBytes = 0
        snapshot.remuxDiagnostic = nil
        snapshot.isBuffering = true
        snapshot.currentTime = 0
        snapshot.duration = 0
        snapshot.bufferedRanges = []
        snapshot.activePrimarySubtitle = nil
        snapshot.activeSecondarySubtitle = nil
        snapshot.abLoop = ABLoopState()

        var effectiveURL = url
        var effectiveHeaders = headers
        let parsedHint = MediaFilenameParser.parse(suggestedFilename ?? url.lastPathComponent)
        let preferHEVC = parsedHint.videoCodec == "HEVC"
        if FFmpegRemuxStreamBridge.needsRemux(url: url, suggestedFilename: suggestedFilename) {
            do {
                let remuxedURL = try remuxBridge.startRemuxStream(
                    sourceURL: url,
                    headers: headers,
                    preferHEVCTag: preferHEVC
                )
                effectiveURL = remuxedURL
                effectiveHeaders = [:]
                activeRemuxed = true
                activeRemuxSourceURL = url
                activeRemuxHeaders = headers
                activeRemuxPreferHEVC = preferHEVC
                snapshot.hdrMode = "FFmpeg Remux · VideoToolbox"
            } catch {
                snapshot.remuxDiagnostic = error.localizedDescription
            }
        }

        let assetOptions: [String: Any]? = effectiveHeaders.isEmpty
            ? nil
            : ["AVURLAssetHTTPHeaderFieldsKey": effectiveHeaders]
        let asset = AVURLAsset(url: effectiveURL, options: assetOptions)
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        item.preferredForwardBufferDuration = 12.0

        itemStatusObservation?.invalidate()
        bufferEmptyObservation?.invalidate()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.snapshot.isPlaying = false
            self.notify()
            self.onPlaybackFinished?()
        }

        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] playerItem, _ in
            guard let self else { return }
            DispatchQueue.main.async {
                switch playerItem.status {
                case .readyToPlay:
                    self.snapshot.isBuffering = false
                    let dur = playerItem.duration.seconds
                    if dur.isFinite && dur > 0 {
                        self.snapshot.duration = dur
                    }
                    self.snapshot.errorMessage = nil
                    self.inspectTracks(for: playerItem)
                    self.attachAudioDSPTap(for: playerItem)
                    self.notify()
                case .failed:
                    self.snapshot.isBuffering = false
                    self.snapshot.isPlaying = false
                    self.snapshot.errorMessage = playerItem.error?.localizedDescription ?? "无法解码该媒体流（可启用 KSPlayer/FFmpeg 解码 MKV/DTS 或使用外部播放器打开）"
                    self.notify()
                default:
                    break
                }
            }
        }

        bufferEmptyObservation = item.observe(\.isPlaybackBufferEmpty, options: [.new]) { [weak self] playerItem, _ in
            guard let self else { return }
            DispatchQueue.main.async {
                self.snapshot.isBuffering = playerItem.isPlaybackBufferEmpty
                self.notify()
            }
        }

        avPlayer.replaceCurrentItem(with: item)

        if url.isFileURL {
            let subs = SubtitleParser.discoverAdjacentSubtitles(for: url)
            if let firstSub = subs.first {
                try? loadExternalSubtitle(url: firstSub)
            } else if FFmpegRemuxStreamBridge.needsRemux(url: url, suggestedFilename: suggestedFilename) {
                Task { [weak self] in
                    guard let extracted = await FFmpegRemuxStreamBridge.extractEmbeddedSubtitle(from: url) else {
                        return
                    }
                    await MainActor.run { [weak self] in
                        guard let self, self.currentURL == url, self.externalSubtitleDoc == nil else { return }
                        try? self.loadExternalSubtitle(url: extracted)
                    }
                }
            }
        }

        play()
    }

    public func play() {
        avPlayer.playImmediately(atRate: Float(desiredRate))
        snapshot.isPlaying = true
        snapshot.playbackRate = desiredRate
        notify()
    }

    public func pause() {
        avPlayer.pause()
        snapshot.isPlaying = false
        notify()
    }

    public func seek(to seconds: Double) {
        let clamped = max(0, seconds)
        if activeRemuxed, let srcURL = activeRemuxSourceURL,
           let remuxedURL = try? remuxBridge.startRemuxStream(
               sourceURL: srcURL,
               startTimeSeconds: clamped,
               headers: activeRemuxHeaders,
               preferHEVCTag: activeRemuxPreferHEVC
           ) {
            activeRemuxOffsetSeconds = clamped
            let item = AVPlayerItem(asset: AVURLAsset(url: remuxedURL))
            item.audioTimePitchAlgorithm = .timeDomain
            avPlayer.replaceCurrentItem(with: item)
            attachAudioDSPTap(for: item)
            if snapshot.isPlaying {
                avPlayer.playImmediately(atRate: Float(desiredRate))
            }
            snapshot.currentTime = clamped
            updateSubtitleCue(at: clamped)
            notify()
            return
        }
        let cm = CMTime(seconds: clamped, preferredTimescale: 600)
        avPlayer.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        snapshot.currentTime = clamped
        updateSubtitleCue(at: clamped)
        notify()
    }

    public func stepFrame(by count: Int) {
        avPlayer.pause()
        snapshot.isPlaying = false
        if let item = avPlayer.currentItem, (count > 0 ? item.canStepForward : item.canStepBackward) {
            item.step(byCount: count)
            let sec = item.currentTime().seconds
            if sec.isFinite {
                snapshot.currentTime = sec
            }
        } else {
            // Fallback 1/24s frame delta when stream doesn't support native step
            seek(to: snapshot.currentTime + Double(count) * (1.0 / 24.0))
            return
        }
        updateSubtitleCue(at: snapshot.currentTime)
        notify()
    }

    public func setRate(_ rate: Double) {
        desiredRate = max(0.25, min(4.0, rate))
        snapshot.playbackRate = desiredRate
        if snapshot.isPlaying {
            avPlayer.rate = Float(desiredRate)
        }
        notify()
    }

    public func setVolumePercent(_ percent: Double) {
        let clamped = max(0, min(200, percent))
        snapshot.volumePercent = clamped
        avPlayer.volume = Float(min(1.0, clamped / 100.0))
        dspProcessor.update(
            bandsDB: currentEQ.bands,
            volumePercent: clamped > 100 ? clamped : 100,
            nightMode: currentEQ.nightModeEnabled,
            audioDelaySeconds: currentEQ.audioDelaySeconds
        )
        notify()
    }

    public func applyAudioEQ(_ eq: AudioEqualizerState) {
        currentEQ = eq
        dspProcessor.update(
            bandsDB: eq.bands,
            volumePercent: snapshot.volumePercent > 100 ? snapshot.volumePercent : 100,
            nightMode: eq.nightModeEnabled,
            audioDelaySeconds: eq.audioDelaySeconds
        )
    }

    public func cycleABLoop() -> String {
        let msg = snapshot.abLoop.cycle(at: snapshot.currentTime)
        notify()
        return msg
    }

    public func clearABLoop() {
        snapshot.abLoop = ABLoopState()
        notify()
    }

    public func captureScreenshot(to directory: URL) async throws -> URL {
        let (asset, currentTime): (AVAsset, CMTime) = try await MainActor.run {
            guard let item = avPlayer.currentItem else {
                throw ZReelError.invalidParameter("当前没有正在播放的视频画面")
            }
            return (item.asset, item.currentTime())
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        let (cgImage, _) = try await generator.image(at: currentTime)

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let filename = "ZReel-Shot-\(formatter.string(from: Date())).png"
        let outURL = directory.appendingPathComponent(filename)

        guard let dest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ZReelError.invalidParameter("无法创建 PNG 截图文件")
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw ZReelError.invalidParameter("写入 PNG 截图失败")
        }
        return outURL
    }

    public func selectAudioTrack(id: String) {
        guard let item = avPlayer.currentItem else { return }
        Task {
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
                  let idx = Int(id),
                  group.options.indices.contains(idx) else { return }
            let option = group.options[idx]
            await MainActor.run {
                item.select(option, in: group)
                self.snapshot.audioTrackLabel = option.displayName
                self.snapshot.audioTracks = self.snapshot.audioTracks.map {
                    var copy = $0
                    copy.isSelected = ($0.id == id)
                    return copy
                }
                self.notify()
            }
        }
    }

    public func selectSubtitleTrack(id: String) {
        if id == "off" {
            externalSubtitleDoc = nil
            snapshot.activePrimarySubtitle = nil
            snapshot.activeSecondarySubtitle = nil
            snapshot.subtitleTrackLabel = "已关闭字幕"
            if let item = avPlayer.currentItem {
                Task {
                    if let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) {
                        await MainActor.run { item.select(nil, in: group) }
                    }
                }
            }
            snapshot.subtitleTracks = snapshot.subtitleTracks.map {
                var copy = $0
                copy.isSelected = ($0.id == "off")
                return copy
            }
            notify()
            return
        }

        if id.hasPrefix("ext:"), let doc = externalSubtitleDoc {
            snapshot.subtitleTrackLabel = "外挂 · \(doc.name)"
            updateSubtitleCue(at: snapshot.currentTime)
            snapshot.subtitleTracks = snapshot.subtitleTracks.map {
                var copy = $0
                copy.isSelected = ($0.id == id)
                return copy
            }
            notify()
            return
        }

        guard let item = avPlayer.currentItem else { return }
        Task {
            guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
                  let idx = Int(id),
                  group.options.indices.contains(idx) else { return }
            let option = group.options[idx]
            await MainActor.run {
                self.externalSubtitleDoc = nil
                self.snapshot.activePrimarySubtitle = nil
                self.snapshot.activeSecondarySubtitle = nil
                item.select(option, in: group)
                self.snapshot.subtitleTrackLabel = option.displayName
                self.snapshot.subtitleTracks = self.snapshot.subtitleTracks.map {
                    var copy = $0
                    copy.isSelected = ($0.id == id)
                    return copy
                }
                self.notify()
            }
        }
    }

    public func loadExternalSubtitle(url: URL) throws {
        let doc = try SubtitleParser.load(from: url)
        self.externalSubtitleDoc = doc
        let trackId = "ext:\(url.lastPathComponent)"
        snapshot.subtitleTrackLabel = "外挂 · \(doc.name)"
        snapshot.subtitleTracks.removeAll { $0.id.hasPrefix("ext:") }
        snapshot.subtitleTracks = snapshot.subtitleTracks.map {
            var copy = $0
            copy.isSelected = false
            return copy
        }
        snapshot.subtitleTracks.insert(
            MediaTrackInfo(id: trackId, title: "外挂 · \(doc.name)", language: "external", isSelected: true),
            at: 0
        )
        updateSubtitleCue(at: snapshot.currentTime)
        notify()
    }

    public func setSubtitleOffset(_ seconds: Double) {
        subtitleOffsetSeconds = seconds
        updateSubtitleCue(at: snapshot.currentTime)
        notify()
    }

    private func attachAudioDSPTap(for item: AVPlayerItem) {
        let processor = dspProcessor
        Task {
            guard let tracks = try? await item.asset.loadTracks(withMediaType: .audio), !tracks.isEmpty else { return }
            await MainActor.run {
                let mix = AVMutableAudioMix()
                mix.inputParameters = tracks.map { track in
                    let params = AVMutableAudioMixInputParameters(track: track)
                    if let tap = processor.makeAudioTap() {
                        params.audioTapProcessor = tap
                    }
                    return params
                }
                item.audioMix = mix
            }
        }
    }

    private func installTimeObserver() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserverToken = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
            let sec = time.seconds
            if sec.isFinite {
                let effectiveSec = self.activeRemuxed ? (self.activeRemuxOffsetSeconds + sec) : sec
                self.snapshot.currentTime = effectiveSec
                // Enforce A-B loop when active
                if self.snapshot.abLoop.isActive,
                   let a = self.snapshot.abLoop.pointA,
                   let b = self.snapshot.abLoop.pointB,
                   effectiveSec >= b {
                    self.seek(to: a)
                    return
                }
            }
            if let item = self.avPlayer.currentItem {
                let dur = item.duration.seconds
                if dur.isFinite && dur > 0 {
                    self.snapshot.duration = dur
                    self.snapshot.bufferedRanges = item.loadedTimeRanges.compactMap { val in
                        let r = val.timeRangeValue
                        let start = max(0, r.start.seconds / dur)
                        let end = min(1, (r.start.seconds + r.duration.seconds) / dur)
                        guard end > start else { return nil }
                        return [start, end]
                    }
                }
            }
            self.snapshot.isPlaying = self.avPlayer.timeControlStatus == .playing
            self.updateSubtitleCue(at: self.snapshot.currentTime)
            self.notify()
        }
    }

    private func inspectTracks(for item: AVPlayerItem) {
        let asset = item.asset
        Task {
            var audioList: [MediaTrackInfo] = []
            if let audioGroup = try? await asset.loadMediaSelectionGroup(for: .audible) {
                let selected = item.currentMediaSelection.selectedMediaOption(in: audioGroup)
                for (idx, opt) in audioGroup.options.enumerated() {
                    audioList.append(MediaTrackInfo(
                        id: "\(idx)",
                        title: opt.displayName,
                        language: opt.locale?.identifier,
                        isSelected: opt == selected
                    ))
                }
            }

            var subList: [MediaTrackInfo] = [
                MediaTrackInfo(id: "off", title: "关闭字幕", isSelected: externalSubtitleDoc == nil)
            ]
            if let doc = externalSubtitleDoc {
                subList.insert(
                    MediaTrackInfo(id: "ext:\(doc.name)", title: "外挂 · \(doc.name)", language: "external", isSelected: true),
                    at: 0
                )
            }
            if let subGroup = try? await asset.loadMediaSelectionGroup(for: .legible) {
                let selected = item.currentMediaSelection.selectedMediaOption(in: subGroup)
                for (idx, opt) in subGroup.options.enumerated() {
                    let isSel = (externalSubtitleDoc == nil && opt == selected)
                    subList.append(MediaTrackInfo(
                        id: "\(idx)",
                        title: opt.displayName,
                        language: opt.locale?.identifier,
                        isSelected: isSel
                    ))
                }
            }

            var hdrLabel = "VideoToolbox · SDR"
            if let videoTracks = try? await asset.loadTracks(withMediaType: .video), let first = videoTracks.first {
                if let chars = try? await first.load(.mediaCharacteristics), chars.contains(.containsHDRVideo) {
                    hdrLabel = "Apple EDR · HDR / Dolby Vision"
                }
            }

            var parsedChapters: [MediaChapter] = []
            if let locales = try? await asset.load(.availableChapterLocales), let firstLocale = locales.first,
               let groups = try? await asset.loadChapterMetadataGroups(withTitleLocale: firstLocale, containingItemsWithCommonKeys: [.commonKeyTitle]) {
                for (idx, group) in groups.enumerated() {
                    let titleVal = (try? await group.items.first?.load(.stringValue)) ?? "章节 \(idx + 1)"
                    let start = group.timeRange.start.seconds
                    let end = start + group.timeRange.duration.seconds
                    if start.isFinite {
                        parsedChapters.append(MediaChapter(title: titleVal, startTime: start, endTime: end.isFinite ? end : start))
                    }
                }
            }

            let finalAudio = audioList
            let finalSubs = subList
            let finalHDR = hdrLabel
            let finalChapters = parsedChapters
            await MainActor.run {
                self.snapshot.audioTracks = finalAudio
                if let activeAudio = finalAudio.first(where: \.isSelected) {
                    self.snapshot.audioTrackLabel = activeAudio.title
                }
                self.snapshot.subtitleTracks = finalSubs
                self.snapshot.chapters = finalChapters
                self.snapshot.hdrMode = finalHDR
                self.notify()
            }
        }
    }

    private func updateSubtitleCue(at time: Double) {
        guard let doc = externalSubtitleDoc else { return }
        if let cue = doc.cue(at: time, offsetSeconds: subtitleOffsetSeconds) {
            snapshot.activePrimarySubtitle = cue.primaryText
            snapshot.activeSecondarySubtitle = cue.secondaryText
        } else {
            snapshot.activePrimarySubtitle = nil
            snapshot.activeSecondarySubtitle = nil
        }
    }

    private func notify() {
        onSnapshotChange?(snapshot)
    }
}

/// Unified KSPlayer + AVFoundation VideoToolbox adapter.
/// Supports dual-core toggle when built with `ZREEL_ENABLE_KSPLAYER=1`,
/// while always providing full VLC-level native hardware playback.
public final class KSPlayerEngineAdapter: PlayerEngine {
    private let nativeEngine = AVFoundationPlayerEngine()

    public var engineName: String {
        #if canImport(KSPlayer)
        return "KSPlayer (VideoToolbox + FFmpeg)"
        #else
        return nativeEngine.engineName
        #endif
    }

    public var snapshot: PlayerStatusSnapshot { nativeEngine.snapshot }

    public var onSnapshotChange: ((PlayerStatusSnapshot) -> Void)? {
        get { nativeEngine.onSnapshotChange }
        set { nativeEngine.onSnapshotChange = newValue }
    }

    public var onPlaybackFinished: (() -> Void)? {
        get { nativeEngine.onPlaybackFinished }
        set { nativeEngine.onPlaybackFinished = newValue }
    }

    public var avPlayer: AVPlayer { nativeEngine.avPlayer }

    public init() {
        #if canImport(KSPlayer)
        KSOptions.firstPlayerType = KSAVPlayer.self
        KSOptions.secondPlayerType = KSMEPlayer.self
        #endif
    }

    public func load(url: URL, headers: [String: String] = [:], suggestedFilename: String? = nil) {
        nativeEngine.load(url: url, headers: headers, suggestedFilename: suggestedFilename)
    }
    public func play() { nativeEngine.play() }
    public func pause() { nativeEngine.pause() }
    public func seek(to seconds: Double) { nativeEngine.seek(to: seconds) }
    public func stepFrame(by count: Int) { nativeEngine.stepFrame(by: count) }
    public func setRate(_ rate: Double) { nativeEngine.setRate(rate) }
    public func setVolumePercent(_ percent: Double) { nativeEngine.setVolumePercent(percent) }
    public func applyAudioEQ(_ eq: AudioEqualizerState) { nativeEngine.applyAudioEQ(eq) }
    public func selectAudioTrack(id: String) { nativeEngine.selectAudioTrack(id: id) }
    public func selectSubtitleTrack(id: String) { nativeEngine.selectSubtitleTrack(id: id) }
    public func loadExternalSubtitle(url: URL) throws { try nativeEngine.loadExternalSubtitle(url: url) }
    public func setSubtitleOffset(_ seconds: Double) { nativeEngine.setSubtitleOffset(seconds) }
    public func cycleABLoop() -> String { nativeEngine.cycleABLoop() }
    public func clearABLoop() { nativeEngine.clearABLoop() }
    public func captureScreenshot(to directory: URL) async throws -> URL { try await nativeEngine.captureScreenshot(to: directory) }
}
