import Foundation

public struct PlayerStatusSnapshot: Equatable, Sendable {
    public var isPlaying: Bool
    public var currentTime: Double
    public var duration: Double
    public var playbackRate: Double
    public var volumePercent: Double
    public var hdrMode: String
    public var audioTrackLabel: String
    public var subtitleTrackLabel: String

    public init(
        isPlaying: Bool = false,
        currentTime: Double = 0,
        duration: Double = 0,
        playbackRate: Double = 1.0,
        volumePercent: Double = 100.0,
        hdrMode: String = "Apple EDR · Dolby Vision",
        audioTrackLabel: String = "English TrueHD Atmos 7.1",
        subtitleTrackLabel: String = "简英特效 .ASS"
    ) {
        self.isPlaying = isPlaying
        self.currentTime = currentTime
        self.duration = duration
        self.playbackRate = playbackRate
        self.volumePercent = volumePercent
        self.hdrMode = hdrMode
        self.audioTrackLabel = audioTrackLabel
        self.subtitleTrackLabel = subtitleTrackLabel
    }
}

/// Decoupled playback contract allowing KSPlayer as primary macOS HDR/DV engine
/// while keeping cross-platform / libmpv fallback compatibility.
public protocol PlayerEngine: AnyObject {
    var engineName: String { get }
    var snapshot: PlayerStatusSnapshot { get }

    func load(url: URL)
    func play()
    func pause()
    func seek(to seconds: Double)
    func setRate(_ rate: Double)
    func setVolumePercent(_ percent: Double)
}

/// Phase 0 KSPlayer adapter bridge (ready to bind directly to KSMEPlayer / KSPlayerLayer).
public final class KSPlayerEngineAdapter: PlayerEngine {
    public let engineName = "KSPlayer (VideoToolbox + FFmpeg)"
    public private(set) var snapshot = PlayerStatusSnapshot()
    public private(set) var currentURL: URL?

    public init() {}

    public func load(url: URL) {
        currentURL = url
        snapshot.isPlaying = true
    }

    public func play() {
        snapshot.isPlaying = true
    }

    public func pause() {
        snapshot.isPlaying = false
    }

    public func seek(to seconds: Double) {
        snapshot.currentTime = max(0, seconds)
    }

    public func setRate(_ rate: Double) {
        snapshot.playbackRate = max(0.25, min(4.0, rate))
    }

    public func setVolumePercent(_ percent: Double) {
        snapshot.volumePercent = max(0, min(200, percent))
    }
}
