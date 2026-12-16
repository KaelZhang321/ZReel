import AppKit
import AVFoundation
import AVKit
import CoreImage
import SwiftUI
import ZReelCore

struct AirPlayPickerView: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.isRoutePickerButtonBordered = false
        return view
    }
    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {}
}

@MainActor
final class PiPControllerBox {
    var toggleAction: (() -> Bool)?

    @discardableResult
    func toggle() -> Bool {
        toggleAction?() ?? false
    }
}

struct TheaterVideoSurfaceView: NSViewRepresentable {
    let player: AVPlayer
    let fillMode: Bool
    var gamma: Double = 1.0
    var deinterlace: Bool = false
    var pipBox: PiPControllerBox? = nil

    func makeNSView(context: Context) -> PlayerLayerContainerView {
        let view = PlayerLayerContainerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = fillMode ? .resizeAspectFill : .resizeAspect
        view.applyCoreImageFilters(gamma: gamma, deinterlace: deinterlace)
        view.configurePiP(with: pipBox)
        return view
    }

    func updateNSView(_ nsView: PlayerLayerContainerView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
        let desired: AVLayerVideoGravity = fillMode ? .resizeAspectFill : .resizeAspect
        if nsView.playerLayer.videoGravity != desired {
            nsView.playerLayer.videoGravity = desired
        }
        nsView.applyCoreImageFilters(gamma: gamma, deinterlace: deinterlace)
        nsView.configurePiP(with: pipBox)
    }
}

final class PlayerLayerContainerView: NSView {
    let playerLayer = AVPlayerLayer()
    private var pipController: AVPictureInPictureController?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        layerUsesCoreImageFilters = true
        layer?.backgroundColor = NSColor.black.cgColor
        playerLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(playerLayer)
        if AVPictureInPictureController.isPictureInPictureSupported() {
            pipController = AVPictureInPictureController(playerLayer: playerLayer)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configurePiP(with box: PiPControllerBox?) {
        guard let box else { return }
        box.toggleAction = { [weak self] in
            guard let self, let pip = self.pipController else { return false }
            if pip.isPictureInPictureActive {
                pip.stopPictureInPicture()
                return true
            } else if pip.isPictureInPicturePossible {
                pip.startPictureInPicture()
                return true
            }
            return false
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }

    func applyCoreImageFilters(gamma: Double, deinterlace: Bool) {
        var filters: [CIFilter] = []
        if abs(gamma - 1.0) > 0.02, let f = CIFilter(name: "CIGammaAdjust") {
            f.setValue(gamma, forKey: "inputPower")
            filters.append(f)
        }
        if deinterlace, let f = CIFilter(name: "CIMedianFilter") {
            filters.append(f)
        }
        layer?.filters = filters.isEmpty ? nil : filters
    }
}

struct TheaterSpaceView: View {
    @Bindable var state: AppState
    @State private var activeTab: TheaterInspectorTab = .stream
    @State private var showingDLNAPopover: Bool = false
    @State private var showingSourceSwitchPopover: Bool = false
    @State private var showingEpisodesPopover: Bool = false
    @State private var selectedPopoverSeason: Int? = nil
    @State private var pipBox = PiPControllerBox()
    @State private var isHUDVisible: Bool = true
    @State private var isHoveringControls: Bool = false
    @State private var hudHideTask: Task<Void, Never>?
    @State private var scrubberHoverRatio: Double? = nil
    @State private var isScrubbingBar: Bool = false

    var body: some View {
        if let comic = state.activeReadingComic, let archive = state.activeComicArchive {
            ComicReaderView(state: state, comic: comic, archive: archive)
        } else {
            videoTheaterBody
        }
    }

    private var videoTheaterBody: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let inspectorWidth = min(326, max(252, w * 0.28))
            HStack(spacing: 0) {
                theaterCanvas(canvasWidth: state.showingInspector ? (w - inspectorWidth) : w)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if state.showingInspector {
                    Divider().overlay(ZReelTheme.hairlineHi)
                    TheaterInspectorView(state: state, activeTab: $activeTab)
                        .frame(width: inspectorWidth)
                }
            }
            .frame(width: w, height: geo.size.height)
        }
        .background(Color(hex: "#040507"))
        .focusable()
        .focusEffectDisabled()
        .onKeyPress { press in
            bumpHUDActivity()
            if press.key == .leftArrow {
                state.seekRelative(-state.keybindingPreset.seekStepSeconds)
                return .handled
            } else if press.key == .rightArrow {
                state.seekRelative(state.keybindingPreset.seekStepSeconds)
                return .handled
            } else if press.key == .upArrow {
                let next = min(200, state.volumePercent + 10)
                state.applyVolumePercent(next)
                state.showToast("音量：\(Int(next))%")
                return .handled
            } else if press.key == .downArrow {
                let next = max(0, state.volumePercent - 10)
                state.applyVolumePercent(next)
                state.showToast("音量：\(Int(next))%")
                return .handled
            } else if press.key == .escape {
                if let win = NSApp.keyWindow, win.styleMask.contains(.fullScreen) {
                    win.toggleFullScreen(nil)
                } else {
                    state.activeSpace = .library
                }
                return .handled
            } else if state.handleTheaterKey(press.characters) {
                return .handled
            }
            return .ignored
        }
        .onChange(of: state.isPlaying) { _, _ in
            bumpHUDActivity()
        }
        .onChange(of: state.isPreparingStream) { _, _ in
            bumpHUDActivity()
        }
        .onChange(of: state.streamLoadErrorMessage) { _, _ in
            bumpHUDActivity()
        }
        .onChange(of: showingDLNAPopover) { _, _ in
            bumpHUDActivity()
        }
        .onChange(of: showingSourceSwitchPopover) { _, _ in
            bumpHUDActivity()
        }
        .onChange(of: showingEpisodesPopover) { _, _ in
            bumpHUDActivity()
        }
        .onDisappear {
            hudHideTask?.cancel()
        }
    }

    private func bumpHUDActivity() {
        if !isHUDVisible {
            withAnimation(.easeOut(duration: 0.18)) {
                isHUDVisible = true
            }
        }
        hudHideTask?.cancel()
        guard state.isPlaying,
              !state.isPreparingStream,
              state.streamLoadErrorMessage == nil,
              (state.activePlayingSource != nil || state.activeEpisode != nil),
              !showingDLNAPopover,
              !showingSourceSwitchPopover,
              !showingEpisodesPopover,
              !isHoveringControls else {
            return
        }
        hudHideTask = Task {
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard state.isPlaying,
                      !state.isPreparingStream,
                      state.streamLoadErrorMessage == nil,
                      !showingDLNAPopover,
                      !showingSourceSwitchPopover,
                      !showingEpisodesPopover,
                      !isHoveringControls else { return }
                withAnimation(.easeInOut(duration: 0.45)) {
                    isHUDVisible = false
                }
            }
        }
    }

    private func theaterCanvas(canvasWidth: CGFloat) -> some View {
        let media = state.activePlayingMedia ?? state.selectedMedia
        let accent = Color(hex: media?.accentHex ?? "#E8A849")
        let snap = state.playerSnapshot
        let vt = state.videoTransform

        return ZStack {
            if state.activePlayingSource != nil || state.activeEpisode != nil {
                videoRenderLayer(transform: vt)
                    .ignoresSafeArea()
            } else {
                LinearGradient(colors: [accent.opacity(0.24), Color(hex: "#050609")], startPoint: .topTrailing, endPoint: .bottomLeading)
                    .ignoresSafeArea()

                VStack(spacing: 12) {
                    Image(systemName: "film.circle")
                        .font(.system(size: 46))
                        .foregroundStyle(ZReelTheme.tungsten.opacity(0.75))
                    Text("拖拽本地视频 / .torrent 种子到窗口，或从放映室/磁力猎手一键起播")
                        .font(.system(size: 13))
                        .foregroundStyle(ZReelTheme.textSecondary)
                    Text("快捷键预设：\(state.keybindingPreset.rawValue)（\(state.keybindingPreset.summary)）")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(ZReelTheme.textMuted)
                    Button {
                        state.pickAndOpenLocalMedia()
                    } label: {
                        Label("打开本地视频或种子", systemImage: "folder.badge.plus")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(ZReelTheme.void)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }

            if let streamErr = state.streamLoadErrorMessage {
                VStack(spacing: 12) {
                    Label("无法建立磁力播放流", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(ZReelTheme.tungsten)
                    Text(streamErr)
                        .font(.system(size: 12))
                        .foregroundStyle(ZReelTheme.textPrimary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                    HStack(spacing: 10) {
                        Button("重新连接") {
                            state.retryActivePlayback()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ZReelTheme.tungsten)
                        .foregroundStyle(ZReelTheme.void)

                        if let magSrc = state.activePlayingSource, magSrc.sourceType == .magnet {
                            Button("转 115 云离线") {
                                Task { await state.syncMagnetTo115(magnetURI: magSrc.uri, media: state.activePlayingMedia) }
                            }
                            .buttonStyle(.bordered)
                            .help("将该磁力同步到 115 网盘云离线秒传")
                        }

                        Button("网络 / 代理设置") {
                            state.showingSettings = true
                        }
                        .buttonStyle(.bordered)

                        Button("返回放映室") {
                            state.streamLoadErrorMessage = nil
                            state.activeSpace = .library
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(20)
                .background(ZReelTheme.surface.opacity(0.94), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(ZReelTheme.tungsten.opacity(0.5), lineWidth: 1))
                .shadow(color: .black.opacity(0.6), radius: 24)
            } else if state.isPreparingStream || (snap.isBuffering && state.deadTorrentWarningMessage == nil && snap.errorMessage == nil && (state.activePlayingSource != nil || state.activeEpisode != nil)) {
                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(ZReelTheme.tungsten)
                        Text(media?.title ?? "正在准备放映")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(ZReelTheme.textPrimary)
                            .lineLimit(1)
                    }

                    Text(
                        state.activeTorrentStats?.state == "initializing"
                            ? (state.activeTorrentStats?.statusMessage ?? state.streamLoadingStageText)
                            : (state.isPreparingStream
                                ? (state.streamLoadingStageText.isEmpty ? "正在连接 P2P 引擎与做种节点..." : state.streamLoadingStageText)
                                : (snap.remuxedBytes > 0
                                    ? "FFmpeg 已转封装 \(ByteCountFormatter.string(fromByteCount: snap.remuxedBytes, countStyle: .file))，等待 VideoToolbox 首帧解码..."
                                    : (state.activeTorrentStats != nil
                                        ? "HTTP 206 流已连通，正在优先拉取片头关键帧并缓冲首帧..."
                                        : "正在缓冲媒体流...")))
                    )
                    .font(.system(size: 11.5))
                    .foregroundStyle(ZReelTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)

                    if let torrent = state.activeTorrentStats, torrent.state != "initializing" {
                        VStack(spacing: 6) {
                            ProgressView(value: min(1.0, max(0.0, torrent.progressRatio)))
                                .progressViewStyle(.linear)
                                .tint(ZReelTheme.tungsten)
                                .frame(width: 320)

                            HStack(spacing: 12) {
                                Label("↓ \(torrent.formattedDownloadSpeed)", systemImage: "arrow.down.circle.fill")
                                    .foregroundStyle(torrent.downloadBytesPerSec > 0 ? ZReelTheme.doubanGreen : ZReelTheme.tungsten)
                                Text("\(torrent.peers) Peers（做种 \(torrent.seeders)）")
                                    .foregroundStyle(ZReelTheme.textSecondary)
                                Text(String(format: "%.1f%%", torrent.progressRatio * 100))
                                    .foregroundStyle(ZReelTheme.tungsten)
                            }
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))

                            Text("已缓存 \(ByteCountFormatter.string(fromByteCount: torrent.progressBytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: torrent.totalBytes, countStyle: .file))")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(ZReelTheme.textMuted)
                        }
                    } else if state.isPreparingStream || state.activeTorrentStats?.state == "initializing" {
                        ProgressView()
                            .progressViewStyle(.linear)
                            .tint(ZReelTheme.tungsten)
                            .frame(width: 300)

                        HStack(spacing: 10) {
                            Text("IPv4 DHT + TCP/uTP 公网 Tracker 并行握手中")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(ZReelTheme.textMuted)
                            Button("取消") {
                                state.cancelActiveMagnetLaunch()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 18)
                .background(ZReelTheme.surface.opacity(0.92), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(ZReelTheme.tungsten.opacity(0.35), lineWidth: 1))
                .shadow(color: .black.opacity(0.55), radius: 22)
            }

            if state.streamLoadErrorMessage == nil, let warn = state.deadTorrentWarningMessage {
                VStack(spacing: 10) {
                    Label("P2P 死种 / 无速度熔断提示", systemImage: "bolt.slash.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(ZReelTheme.tungsten)
                    Text(warn)
                        .font(.system(size: 11.5))
                        .foregroundStyle(ZReelTheme.textPrimary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    HStack(spacing: 10) {
                        Button("返回放映室切换片源") {
                            state.deadTorrentWarningMessage = nil
                            state.activeSpace = .library
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ZReelTheme.tungsten)
                        .foregroundStyle(ZReelTheme.void)
                        Button("继续后台等待") {
                            state.deadTorrentWarningMessage = nil
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(16)
                .background(ZReelTheme.void.opacity(0.9), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(ZReelTheme.tungsten.opacity(0.55), lineWidth: 1))
            } else if state.streamLoadErrorMessage == nil, let err = snap.errorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(ZReelTheme.tungsten)
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(ZReelTheme.textPrimary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    HStack(spacing: 10) {
                        Button("重新连接") {
                            state.retryActivePlayback()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ZReelTheme.tungsten)
                        .foregroundStyle(ZReelTheme.void)
                        Button("返回放映室") {
                            state.activeSpace = .library
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(16)
                .background(ZReelTheme.void.opacity(0.86), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(ZReelTheme.tungsten.opacity(0.5), lineWidth: 1))
            }

            VStack {
                // Top Theater HUD
                HStack {
                    Button {
                        state.activeSpace = .library
                    } label: {
                        Label("返回放映室", systemImage: "chevron.left")
                            .font(.system(size: 11.5, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(ZReelTheme.void.opacity(0.72), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .help("返回放映室片库（Esc）")

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(media.map { "\($0.title)\($0.originalTitle.isEmpty ? "" : " · \($0.originalTitle)")" } ?? "影院剧场")
                                .font(.system(size: 13.5, weight: .semibold))
                                .shadow(color: .black, radius: 4)
                            if let ep = state.activeEpisode {
                                Text(ep.codeLabel)
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(ZReelTheme.tungsten.opacity(0.22), in: RoundedRectangle(cornerRadius: 4))
                                    .foregroundStyle(ZReelTheme.tungsten)
                            }
                        }
                        Text(state.activePlayingSource?.technicalSummary ?? state.playerEngine.engineName)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(ZReelTheme.textSecondary)
                            .shadow(color: .black, radius: 4)
                    }
                    .padding(.leading, 6)

                    Spacer()

                    HStack(spacing: 6) {
                        specChip(snap.hdrMode)
                        if state.videoTransform.aspectRatio != .original {
                            specChip(state.videoTransform.aspectRatio.rawValue)
                        }
                        if state.activeTorrentStats != nil {
                            Button {
                                Task { await state.saveActiveStreamToPermanentLibrary() }
                            } label: {
                                HStack(spacing: 4) {
                                    if state.isSavingStreamToDisk {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "square.and.arrow.down.fill")
                                    }
                                    Text("保留到本地片库")
                                }
                                .font(.system(size: 10.5, weight: .bold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(ZReelTheme.doubanGreen.opacity(0.2), in: RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(ZReelTheme.doubanGreen.opacity(0.5), lineWidth: 1))
                                .foregroundStyle(ZReelTheme.doubanGreen)
                            }
                            .buttonStyle(.plain)
                            .disabled(state.isSavingStreamToDisk)
                            .help("将当前已缓存的磁力流永久保存到本地影片目录")
                        } else if state.activePlayingSource?.sourceType == .hlsStream || state.activePlayingSource?.sourceType == .cloud115 {
                            Button {
                                Task { await state.downloadActiveStreamToLocalLibrary() }
                            } label: {
                                HStack(spacing: 4) {
                                    if state.isDownloadingEpisode {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "arrow.down.to.line.circle.fill")
                                    }
                                    Text(state.isDownloadingEpisode ? "封装中..." : "下载本集 MP4")
                                }
                                .font(.system(size: 10.5, weight: .bold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color.cyan.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.cyan.opacity(0.45), lineWidth: 1))
                                .foregroundStyle(Color.cyan)
                            }
                            .buttonStyle(.plain)
                            .disabled(state.isDownloadingEpisode)
                            .help("使用内置 FFmpeg 无损将当前 HLS / 115 播放流离线归档为本地 MP4")
                        }
                        Button {
                            state.toggleAlwaysOnTop()
                        } label: {
                            Image(systemName: state.isAlwaysOnTop ? "pin.fill" : "pin")
                                .font(.system(size: 11))
                                .frame(width: 26, height: 26)
                                .background(state.isAlwaysOnTop ? ZReelTheme.tungsten.opacity(0.24) : ZReelTheme.void.opacity(0.72), in: RoundedRectangle(cornerRadius: 6))
                                .foregroundStyle(state.isAlwaysOnTop ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .help(state.isAlwaysOnTop ? "取消窗口悬浮置顶" : "开启窗口悬浮置顶")
                    }
                }
                .padding(16)
                .background(LinearGradient(colors: [.black.opacity(0.72), .clear], startPoint: .top, endPoint: .bottom))
                .opacity(isHUDVisible ? 1 : 0)
                .allowsHitTesting(isHUDVisible)
                .onHover { inside in
                    isHoveringControls = inside
                    bumpHUDActivity()
                }

                Spacer()

                // Live External / Dual Subtitle Overlay (stays visible even when HUD fades out)
                if let primary = snap.activePrimarySubtitle, !primary.isEmpty {
                    VStack(spacing: 4) {
                        Text(primary)
                            .font(.system(size: state.subtitleFontSize, weight: .semibold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .shadow(color: .black, radius: 6, y: 2)
                        if state.dualSubtitlesEnabled, let secondary = snap.activeSecondarySubtitle, !secondary.isEmpty {
                            Text(secondary)
                                .font(.system(size: max(12, state.subtitleFontSize - 4)))
                                .foregroundStyle(ZReelTheme.tungsten.opacity(0.95))
                                .multilineTextAlignment(.center)
                                .shadow(color: .black, radius: 5, y: 2)
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.bottom, isHUDVisible ? 12 : 28)
                    .animation(.easeInOut(duration: 0.35), value: isHUDVisible)
                }

                // Floating Skip Intro / Next Episode Quick Capsule (bottom-right above cockpit)
                if state.streamLoadErrorMessage == nil && !state.isPreparingStream {
                    HStack {
                        Spacer()
                        if let intro = state.activeSkipPolicy?.skipIntroSeconds,
                           intro >= 3,
                           snap.duration > intro + 10,
                           snap.currentTime < intro - 1 {
                            Button {
                                state.hasAppliedIntroSkipForCurrentItem = true
                                state.playerEngine.seek(to: intro)
                                state.showToast("已跳过片头")
                            } label: {
                                Label("跳过片头 (\(Int(intro))s)", systemImage: "forward.end.fill")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundStyle(ZReelTheme.void)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(ZReelTheme.tungsten, in: Capsule())
                                    .shadow(color: .black.opacity(0.5), radius: 10)
                            }
                            .buttonStyle(.plain)
                        } else if let nextEp = state.nextEpisodeInActiveList,
                                  snap.duration > 120,
                                  (snap.duration - snap.currentTime) <= max(90, state.activeSkipPolicy?.skipOutroSeconds ?? 0),
                                  snap.currentTime > 30 {
                            Button {
                                state.playNextEpisode()
                            } label: {
                                Label("下一集：\(nextEp.codeLabel)", systemImage: "forward.end.fill")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundStyle(ZReelTheme.void)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(Color.cyan, in: Capsule())
                                    .shadow(color: .black.opacity(0.5), radius: 10)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 6)
                }

                // Floating Cockpit HUD
                floatingCockpit(canvasWidth: canvasWidth)
                    .padding(.horizontal, canvasWidth < 720 ? 10 : 18)
                    .padding(.bottom, 14)
                    .opacity(isHUDVisible ? 1 : 0)
                    .allowsHitTesting(isHUDVisible)
                    .onHover { inside in
                        isHoveringControls = inside
                        bumpHUDActivity()
                    }
            }
        }
        .onContinuousHover { phase in
            if case .active = phase {
                bumpHUDActivity()
            }
        }
        .onTapGesture(count: 2) {
            state.toggleFullScreen()
        }
        .onTapGesture {
            bumpHUDActivity()
        }
    }

    @ViewBuilder
    private func videoRenderLayer(transform vt: VideoTransformState) -> some View {
        let base = TheaterVideoSurfaceView(
            player: state.playerEngine.avPlayer,
            fillMode: vt.aspectRatio == .fill,
            gamma: vt.gamma,
            deinterlace: vt.deinterlaceEnabled,
            pipBox: pipBox
        )
        .brightness(vt.brightness - 1.0)
        .contrast(vt.contrast)
        .saturation(vt.saturation)
        .hueRotation(.degrees(vt.hueDegrees))
        .rotationEffect(.degrees(Double(vt.rotationDegrees)))
        .scaleEffect(x: (vt.isMirrored ? -1 : 1) * vt.cropScale, y: vt.cropScale)
        .clipped()

        if let ratio = vt.aspectRatio.numericRatio {
            base.aspectRatio(ratio, contentMode: .fit)
        } else {
            base
        }
    }

    private func floatingCockpit(canvasWidth: CGFloat) -> some View {
        let snap = state.playerSnapshot
        let compact = canvasWidth < 740
        return VStack(spacing: 10) {
            HStack {
                Text("\(formatSeconds(snap.currentTime)) / \(formatSeconds(snap.duration))")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(ZReelTheme.textSecondary)
                if snap.abLoop.pointA != nil {
                    Text(snap.abLoop.isActive ? "A-B 循环中" : "已设 A 点")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(ZReelTheme.tungsten.opacity(0.2), in: Capsule())
                        .foregroundStyle(ZReelTheme.tungsten)
                }
                Spacer()
                if let torrent = state.activeTorrentStats {
                    Text("librqbit [\(torrent.state)] · ↓ \(torrent.formattedDownloadSpeed) · \(torrent.peers) Peers · 已缓存 \(String(format: "%.1f%%", torrent.progressRatio * 100))")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(torrent.downloadBytesPerSec > 0 || torrent.finished ? ZReelTheme.doubanGreen : ZReelTheme.tungsten)
                } else if state.isPreparingStream {
                    Text("正在连接 P2P 做种节点与公网 Tracker...")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(ZReelTheme.tungsten)
                } else if state.activePlayingSource?.sourceType == .cloud115 {
                    Text("115 云端直链 · \(state.playerEngine.engineName)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Color.cyan)
                } else if state.activePlayingSource?.sourceType == .hlsStream {
                    Text(state.hlsAdFilterEnabled && state.engineConnected
                        ? "HLS 去广告代理 · \(state.playerEngine.engineName)"
                        : "HLS 直连流 · \(state.playerEngine.engineName)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(Color.cyan)
                } else if state.activePlayingSource?.sourceType == .localFile {
                    Text("本地直读 · \(state.playerEngine.engineName)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(ZReelTheme.doubanGreen)
                } else {
                    Text(state.engineConnected ? "librqbit 引擎就绪 (:\(state.enginePort))" : "Engine 待启动")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(ZReelTheme.textSecondary)
                }
            }

            // Swarm Pulse Scrubber with A-B Loop markers & live hover/drag time tooltip bubble
            GeometryReader { geo in
                let totalDuration = snap.duration > 0
                    ? snap.duration
                    : Double((state.activePlayingMedia?.runtimeMinutes ?? 0) * 60)

                ZStack(alignment: .leading) {
                    Canvas { ctx, size in
                        let bgRect = CGRect(origin: .zero, size: size)
                        ctx.fill(Path(roundedRect: bgRect, cornerRadius: 5), with: .color(.white.opacity(0.12)))

                        for seg in state.effectiveBufferedRanges where seg.count >= 2 {
                            let start = max(0, min(1, seg[0]))
                            let end = max(start, min(1, seg[1]))
                            let r = CGRect(
                                x: size.width * start,
                                y: 2,
                                width: max(3, size.width * (end - start)),
                                height: size.height - 4
                            )
                            ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(ZReelTheme.dolbySilver.opacity(0.42)))
                        }

                        // A-B Loop Highlight Span
                        if snap.duration > 0, let a = snap.abLoop.pointA {
                            let ax = size.width * min(1, max(0, a / snap.duration))
                            if let b = snap.abLoop.pointB {
                                let bx = size.width * min(1, max(0, b / snap.duration))
                                let loopRect = CGRect(x: ax, y: 0, width: max(3, bx - ax), height: size.height)
                                ctx.fill(Path(roundedRect: loopRect, cornerRadius: 3), with: .color(ZReelTheme.doubanGreen.opacity(0.35)))
                            }
                            ctx.fill(Path(CGRect(x: ax - 1, y: 0, width: 2.5, height: size.height)), with: .color(ZReelTheme.doubanGreen))
                        }

                        let playedRect = CGRect(x: 0, y: 0, width: size.width * state.playbackProgressRatio, height: size.height)
                        ctx.fill(Path(roundedRect: playedRect, cornerRadius: 5), with: .color(ZReelTheme.tungsten))

                        if let hover = scrubberHoverRatio {
                            let hx = size.width * max(0, min(1, hover))
                            ctx.fill(Path(CGRect(x: hx - 1, y: -1, width: 2, height: size.height + 2)), with: .color(.white.opacity(0.92)))
                        }
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let loc):
                            scrubberHoverRatio = max(0, min(1, loc.x / max(1, geo.size.width)))
                            bumpHUDActivity()
                        case .ended:
                            if !isScrubbingBar {
                                scrubberHoverRatio = nil
                            }
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                isScrubbingBar = true
                                let ratio = max(0, min(1, value.location.x / max(1, geo.size.width)))
                                scrubberHoverRatio = ratio
                                state.playbackProgressRatio = ratio
                            }
                            .onEnded { value in
                                isScrubbingBar = false
                                let ratio = max(0, min(1, value.location.x / max(1, geo.size.width)))
                                state.seekToRatio(ratio)
                                scrubberHoverRatio = nil
                            }
                    )

                    if let hover = scrubberHoverRatio {
                        let clampedX = min(max(38, geo.size.width * hover), max(38, geo.size.width - 38))
                        let labelText = totalDuration > 0
                            ? formatSeconds(totalDuration * hover)
                            : "\(Int(hover * 100))%"
                        Text(labelText)
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(ZReelTheme.textPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(ZReelTheme.void.opacity(0.94), in: Capsule())
                            .overlay(Capsule().stroke(ZReelTheme.tungsten.opacity(0.6), lineWidth: 1))
                            .shadow(color: .black.opacity(0.55), radius: 6, y: 2)
                            .position(x: clampedX, y: -16)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: 12)
            .help("拖动或点击进度条跳转播放位置（灰色段为已缓存区间）")

            HStack(spacing: 8) {
                Button { state.stepFrame(by: -1) } label: {
                    Image(systemName: "backward.frame.fill")
                        .font(.system(size: 11))
                        .frame(width: 26, height: 28)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help("逐帧后退（单帧步退）")

                Button { state.togglePlayPause() } label: {
                    Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 32, height: 32)
                        .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(ZReelTheme.void)
                }
                .buttonStyle(.plain)
                .help(state.isPlaying ? "暂停播放（空格键）" : "开始播放（空格键）")

                Button { state.stepFrame(by: 1) } label: {
                    Image(systemName: "forward.frame.fill")
                        .font(.system(size: 11))
                        .frame(width: 26, height: 28)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help("逐帧前进（单帧步进）")

                if !state.activeEpisodeList.isEmpty {
                    HStack(spacing: 3) {
                        Button { state.playPreviousEpisode() } label: {
                            Image(systemName: "backward.end.fill")
                                .font(.system(size: 10.5))
                                .frame(width: 24, height: 28)
                                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                .foregroundStyle(state.previousEpisodeInActiveList != nil ? ZReelTheme.textPrimary : ZReelTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                        .disabled(state.previousEpisodeInActiveList == nil)
                        .help(state.previousEpisodeInActiveList.map { "上一集：\($0.codeLabel)" } ?? "已是第一集")

                        Button {
                            selectedPopoverSeason = state.activeEpisode?.seasonNumber
                            showingEpisodesPopover.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "list.bullet.rectangle.portrait")
                                    .font(.system(size: 10.5))
                                Text(state.activeEpisode?.codeLabel ?? "选集")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 28)
                            .background(showingEpisodesPopover ? ZReelTheme.tungsten.opacity(0.22) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                            .foregroundStyle(showingEpisodesPopover ? ZReelTheme.tungsten : ZReelTheme.textPrimary)
                        }
                        .buttonStyle(.plain)
                        .help("打开分季选集浮层（共 \(state.activeEpisodeList.count) 集）")
                        .popover(isPresented: $showingEpisodesPopover) {
                            episodesPopoverContent
                        }

                        Button { state.playNextEpisode() } label: {
                            Image(systemName: "forward.end.fill")
                                .font(.system(size: 10.5))
                                .frame(width: 24, height: 28)
                                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                .foregroundStyle(state.nextEpisodeInActiveList != nil ? ZReelTheme.textPrimary : ZReelTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                        .disabled(state.nextEpisodeInActiveList == nil)
                        .help(state.nextEpisodeInActiveList.map { "下一集：\($0.codeLabel)" } ?? "已是最后一集")
                    }
                }

                HStack(spacing: 5) {
                    Button { state.toggleMute() } label: {
                        Image(systemName: state.volumePercent <= 0.1 ? "speaker.slash.fill" : (state.volumePercent > 100 ? "speaker.wave.3.fill" : "speaker.wave.2.fill"))
                            .font(.system(size: 11))
                            .foregroundStyle(state.volumePercent <= 0.1 ? ZReelTheme.textMuted : (state.volumePercent > 100 ? .red : ZReelTheme.textSecondary))
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help(state.volumePercent <= 0.1 ? "取消静音" : "点击静音")
                    Slider(
                        value: Binding(
                            get: { state.volumePercent },
                            set: { state.applyVolumePercent($0) }
                        ),
                        in: 0...200
                    )
                    .frame(width: compact ? 58 : 82)
                    .tint(state.volumePercent > 100 ? .red : ZReelTheme.tungsten)
                    .help("调节音量（0%–200%，超过 100% 启用软件增益，↑/↓ 键微调）")
                    if !compact {
                        Text("\(Int(state.volumePercent))%")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(state.volumePercent > 100 ? .red : ZReelTheme.tungsten)
                            .frame(width: 36, alignment: .leading)
                    }
                }

                Spacer()

                Button { state.cycleABLoop() } label: {
                    Text(snap.abLoop.isActive ? "A-B ✓" : (snap.abLoop.pointA != nil ? "设 B" : "A-B"))
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(snap.abLoop.pointA != nil ? ZReelTheme.doubanGreen.opacity(0.22) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(snap.abLoop.pointA != nil ? ZReelTheme.doubanGreen : ZReelTheme.textPrimary)
                }
                .buttonStyle(.plain)
                .help("A-B 区间循环（依次点击设置 A 点、B 点、关闭循环）")

                if let currentMedia = state.activePlayingMedia, !currentMedia.sources.isEmpty {
                    Button {
                        showingSourceSwitchPopover.toggle()
                        if showingSourceSwitchPopover {
                            Task { await state.probeActiveMediaSourcesLatency() }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 10.5))
                            Text("换源\(currentMedia.sources.count > 1 ? "(\(currentMedia.sources.count))" : "")")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(showingSourceSwitchPopover ? ZReelTheme.tungsten.opacity(0.22) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(showingSourceSwitchPopover ? ZReelTheme.tungsten : ZReelTheme.textPrimary)
                    }
                    .buttonStyle(.plain)
                    .help("切换本片其他播放源（支持实时测速并无缝保留当前播放进度）")
                    .popover(isPresented: $showingSourceSwitchPopover) {
                        sourceSwitchPopoverContent(media: currentMedia)
                    }
                }

                Button { state.captureScreenshot() } label: {
                    Image(systemName: "camera")
                        .font(.system(size: 11.5))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help("截取当前原分辨率画面并保存至桌面")

                Button {
                    let rates = [1.0, 1.25, 1.5, 2.0, 0.75]
                    let next = rates.firstIndex(of: state.playbackRate).map { rates[($0 + 1) % rates.count] } ?? 1.0
                    state.applyPlaybackRate(next)
                    state.showToast("倍速：\(String(format: "%.2gx", next))（原音调保持）")
                } label: {
                    Text("\(String(format: "%.2gx", state.playbackRate))")
                        .font(.system(size: 11, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help("切换播放倍速（1x / 1.25x / 1.5x / 2x / 0.75x，保持原音调）")

                Button {
                    showingDLNAPopover.toggle()
                    if showingDLNAPopover && state.discoveredDLNADevices.isEmpty {
                        Task { await state.discoverDLNADevices() }
                    }
                } label: {
                    Image(systemName: state.activeCastingDevice != nil ? "tv.badge.wifi.fill" : "tv.badge.wifi")
                        .font(.system(size: 11.5))
                        .frame(width: 28, height: 28)
                        .background(state.activeCastingDevice != nil ? ZReelTheme.doubanGreen.opacity(0.22) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(state.activeCastingDevice != nil ? ZReelTheme.doubanGreen : ZReelTheme.textPrimary)
                }
                .buttonStyle(.plain)
                .help("局域网 DLNA / UPnP 电视投屏")
                .popover(isPresented: $showingDLNAPopover) {
                    dlnaPopoverContent
                }

                AirPlayPickerView()
                    .frame(width: 26, height: 26)
                    .help("AirPlay 隔空播放至 Apple TV 或支持设备")

                if AVPictureInPictureController.isPictureInPictureSupported() {
                    Button {
                        if !pipBox.toggle() {
                            state.showToast("当前视频流准备就绪后即可开启系统画中画")
                        }
                    } label: {
                        Image(systemName: "pip.enter")
                            .font(.system(size: 11.5))
                            .frame(width: 28, height: 28)
                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .help("开启 / 退出 macOS 系统原生画中画 (PiP)")
                }

                Menu {
                    ForEach(ExternalPlayerApp.allCases) { app in
                        Button("在 \(app.rawValue) 中打开\(app.isInstalled ? "" : " (未安装)")") {
                            state.openInExternalPlayer(app)
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 11.5))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("使用外部播放器打开当前片流（IINA / VLC / Infuse）")

                Button {
                    state.toggleFullScreen()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11.5))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help("进入 / 退出全屏播放（双击画面也可切换）")

                Button {
                    state.showingInspector.toggle()
                } label: {
                    Image(systemName: "slider.vertical.3")
                        .font(.system(size: 13))
                        .frame(width: 30, height: 30)
                        .background(state.showingInspector ? ZReelTheme.tungsten.opacity(0.18) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(state.showingInspector ? ZReelTheme.tungsten : ZReelTheme.textPrimary)
                }
                .buttonStyle(.plain)
                .help(state.showingInspector ? "收起右侧影院控制台" : "展开右侧影院控制台（选集 / 字幕 / 音画调校）")
            }
        }
        .padding(14)
        .background(ZReelTheme.surface.opacity(0.88), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
    }

    private var episodesPopoverContent: some View {
        let grouped = EpisodeOrderingService.groupBySeason(state.activeEpisodeList)
        let curSeason = selectedPopoverSeason ?? state.activeEpisode?.seasonNumber ?? grouped.first?.season ?? 1
        let eps = grouped.first(where: { $0.season == curSeason })?.episodes ?? state.activeEpisodeList

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("分季选集（共 \(grouped.count) 季 · \(state.activeEpisodeList.count) 集）", systemImage: "tv.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(ZReelTheme.tungsten)
                Spacer()
                Toggle("自动连播", isOn: $state.autoPlayNextEpisode)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.caption2)
            }

            if grouped.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(grouped, id: \.season) { g in
                            let sel = g.season == curSeason
                            Button("第 \(g.season) 季 (\(g.episodes.count))") {
                                selectedPopoverSeason = g.season
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5, weight: sel ? .bold : .medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(sel ? ZReelTheme.tungsten.opacity(0.22) : Color.white.opacity(0.05), in: Capsule())
                            .foregroundStyle(sel ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
                        }
                    }
                }
            }

            Divider().overlay(ZReelTheme.hairline)

            ScrollView {
                VStack(spacing: 6) {
                    ForEach(eps) { ep in
                        let isCur = state.activeEpisode?.id == ep.id
                        Button {
                            showingEpisodesPopover = false
                            state.playEpisode(ep)
                        } label: {
                            HStack(spacing: 8) {
                                Text(ep.codeLabel)
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(isCur ? ZReelTheme.tungsten : ZReelTheme.tungsten.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                                    .foregroundStyle(isCur ? ZReelTheme.void : ZReelTheme.tungsten)
                                Text(ep.title)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(ZReelTheme.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                                if isCur {
                                    Image(systemName: "waveform")
                                        .font(.caption)
                                        .foregroundStyle(ZReelTheme.tungsten)
                                }
                            }
                            .padding(7)
                            .background(isCur ? ZReelTheme.tungsten.opacity(0.14) : Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 280)
        }
        .padding(14)
        .frame(width: 340)
        .background(ZReelTheme.surface)
    }

    private func sourceSwitchPopoverContent(media: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("无缝切换片源（保留当前进度）", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(ZReelTheme.tungsten)
                Spacer()
                Button {
                    Task { await state.probeActiveMediaSourcesLatency() }
                } label: {
                    HStack(spacing: 4) {
                        if state.isProbingSourceLatencies { ProgressView().controlSize(.mini) }
                        Text("测速")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(state.isProbingSourceLatencies)
            }

            Divider().overlay(ZReelTheme.hairline)

            ScrollView {
                VStack(spacing: 7) {
                    ForEach(media.sources) { src in
                        let isCurrent = state.activePlayingSource?.id == src.id
                        let latency = state.activeSourceLatencies[src.id]
                        Button {
                            showingSourceSwitchPopover = false
                            if !isCurrent {
                                state.switchTheaterSource(to: src)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: isCurrent ? "checkmark.circle.fill" : "play.circle")
                                    .foregroundStyle(isCurrent ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(src.displayName)
                                        .font(.system(size: 11.5, weight: isCurrent ? .bold : .medium))
                                        .foregroundStyle(ZReelTheme.textPrimary)
                                        .lineLimit(1)
                                    Text("\(src.sourceType.rawValue) · \(src.resolution) · \(src.videoCodec)")
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(ZReelTheme.textMuted)
                                }
                                Spacer()
                                if let ms = latency {
                                    Text(ms < 0 ? "离线" : (ms <= 1 ? "本地" : "\(ms)ms"))
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background((ms < 0 ? Color.red : (ms < 450 ? ZReelTheme.doubanGreen : ZReelTheme.tungsten)).opacity(0.16), in: Capsule())
                                        .foregroundStyle(ms < 0 ? Color.red : (ms < 450 ? ZReelTheme.doubanGreen : ZReelTheme.tungsten))
                                }
                            }
                            .padding(8)
                            .background(isCurrent ? ZReelTheme.tungsten.opacity(0.14) : Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(isCurrent ? ZReelTheme.tungsten.opacity(0.45) : ZReelTheme.hairline, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 240)

            HStack {
                Text("当前进度 \(formatSeconds(state.playerSnapshot.currentTime)) 将在切源后自动恢复")
                    .font(.caption2)
                    .foregroundStyle(ZReelTheme.textMuted)
                Spacer()
                Button("搜更多源") {
                    showingSourceSwitchPopover = false
                    state.aggregatorQuery = media.title
                    state.browserSubMode = .aggregator
                    state.activeSpace = .browser
                    Task { await state.runAggregatorSearch() }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(14)
        .frame(width: 340)
        .background(ZReelTheme.surface)
    }

    private var dlnaPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("局域网 DLNA 投屏", systemImage: "tv.badge.wifi")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(ZReelTheme.tungsten)
                Spacer()
                Button(state.isDiscoveringDLNA ? "扫描中..." : "刷新") {
                    Task { await state.discoverDLNADevices() }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(state.isDiscoveringDLNA)
            }

            if let casting = state.activeCastingDevice {
                HStack {
                    Text("正在投屏：\(casting.friendlyName)")
                        .font(.caption.bold())
                        .foregroundStyle(ZReelTheme.doubanGreen)
                    Spacer()
                    Button("停止投屏") {
                        Task { await state.stopDLNACast() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(8)
                .background(ZReelTheme.doubanGreen.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            }

            if state.discoveredDLNADevices.isEmpty {
                Text(state.isDiscoveringDLNA ? "正在通过 SSDP 发现局域网电视..." : "未发现局域网 DLNA 设备，请确保电视与 Mac 在同一 Wi-Fi 下。")
                    .font(.caption)
                    .foregroundStyle(ZReelTheme.textSecondary)
            } else {
                ForEach(state.discoveredDLNADevices) { dev in
                    Button {
                        Task { await state.castActiveStream(to: dev) }
                    } label: {
                        HStack {
                            Image(systemName: "tv")
                                .foregroundStyle(ZReelTheme.tungsten)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(dev.friendlyName)
                                    .font(.system(size: 12, weight: .medium))
                                Text(dev.locationURL.host ?? "")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(ZReelTheme.textMuted)
                            }
                            Spacer()
                            Text("推送")
                                .font(.caption.bold())
                                .foregroundStyle(ZReelTheme.tungsten)
                        }
                        .padding(8)
                        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("安全机制：仅在投屏时临时开放单条只读签名流路径，停止后立即关闭端口。")
                .font(.caption2)
                .foregroundStyle(ZReelTheme.textMuted)
        }
        .padding(14)
        .frame(width: 300)
        .background(ZReelTheme.surface)
    }

    private func specChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(ZReelTheme.dolbySilver.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(ZReelTheme.dolbySilver.opacity(0.32), lineWidth: 1))
            .foregroundStyle(ZReelTheme.dolbySilver)
    }

    private func formatSeconds(_ sec: Double) -> String {
        guard sec.isFinite && sec >= 0 else { return "00:00:00" }
        let total = Int(sec)
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}
