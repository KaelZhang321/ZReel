import SwiftUI
import ZReelCore

enum TheaterInspectorTab: String, CaseIterable {
    case video = "画面"
    case audio = "音频 EQ"
    case subtitle = "字幕"
    case stream = "选集/章节"
}

/// Extracted modular Theater Inspector Drawer:
/// Video geometry/color/CoreImage gamma, real 10-band biquad EQ DSP, OpenSubtitles + local subtitles,
/// and MKV/MP4 chapters + TV episodes + live librqbit stream controls.
struct TheaterInspectorView: View {
    @Bindable var state: AppState
    @Binding var activeTab: TheaterInspectorTab
    @State private var onlineSubQuery: String = ""
    @State private var selectedInspectorSeason: Int? = nil

    var body: some View {
        let snap = state.playerSnapshot
        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(TheaterInspectorTab.allCases, id: \.self) { tab in
                    Button(tab.rawValue) {
                        activeTab = tab
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(activeTab == tab ? ZReelTheme.tungsten.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(activeTab == tab ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
                }
            }
            .padding(8)
            .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch activeTab {
                    case .video:
                        videoInspectorPanel
                    case .audio:
                        audioInspectorPanel(snap: snap)
                    case .subtitle:
                        subtitleInspectorPanel(snap: snap)
                    case .stream:
                        streamChaptersEpisodesPanel(snap: snap)
                    }
                }
                .padding(14)
            }
        }
        .background(ZReelTheme.surface)
    }

    private var videoInspectorPanel: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("VLC 级画面调校 · \(state.playerEngine.engineName)")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(ZReelTheme.doubanGreen)

            Text("画幅比例").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ForEach(AspectRatioPreset.allCases) { ratio in
                    let active = state.videoTransform.aspectRatio == ratio
                    Button(ratio.rawValue) {
                        state.videoTransform.aspectRatio = ratio
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: active ? .bold : .regular))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(active ? ZReelTheme.tungsten.opacity(0.2) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(active ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
                }
            }

            HStack(spacing: 8) {
                Button {
                    state.videoTransform.rotationDegrees = (state.videoTransform.rotationDegrees + 90) % 360
                } label: {
                    Label("旋转 \(state.videoTransform.rotationDegrees)°", systemImage: "rotate.right")
                        .font(.system(size: 11))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)

                Button {
                    state.videoTransform.isMirrored.toggle()
                } label: {
                    Label("水平镜像", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                        .font(.system(size: 11))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(state.videoTransform.isMirrored ? ZReelTheme.tungsten.opacity(0.2) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
            }

            Toggle("去交错滤镜 (CoreImage)", isOn: $state.videoTransform.deinterlaceEnabled)
                .toggleStyle(.switch)
                .font(.caption)

            Divider().overlay(ZReelTheme.hairline)

            Text("亮度 (\(Int(state.videoTransform.brightness * 100))%)").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
            Slider(value: $state.videoTransform.brightness, in: 0.6...1.4).tint(ZReelTheme.tungsten)

            Text("对比度 (\(Int(state.videoTransform.contrast * 100))%)").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
            Slider(value: $state.videoTransform.contrast, in: 0.5...1.6).tint(ZReelTheme.tungsten)

            Text("饱和度 (\(Int(state.videoTransform.saturation * 100))%)").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
            Slider(value: $state.videoTransform.saturation, in: 0.4...1.8).tint(ZReelTheme.tungsten)

            Text("色调 Hue (\(Int(state.videoTransform.hueDegrees))°)").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
            Slider(value: $state.videoTransform.hueDegrees, in: -180...180, step: 5).tint(ZReelTheme.tungsten)

            Text("伽马 Gamma (\(String(format: "%.2f", state.videoTransform.gamma)))").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
            Slider(value: $state.videoTransform.gamma, in: 0.5...2.0).tint(ZReelTheme.tungsten)

            Text("画面裁剪缩放 (\(Int(state.videoTransform.cropScale * 100))%)").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
            Slider(value: $state.videoTransform.cropScale, in: 1.0...1.8, step: 0.05).tint(ZReelTheme.tungsten)

            Button("重置全部画面参数") {
                state.videoTransform = VideoTransformState()
            }
            .buttonStyle(.bordered)
        }
    }

    private func audioInspectorPanel(snap: PlayerStatusSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("实时 10 段 Biquad EQ (CoreAudio DSP)")
                .font(.caption.bold())
                .foregroundStyle(ZReelTheme.tungsten)

            HStack(spacing: 5) {
                ForEach(EQPreset.allCases) { preset in
                    Button(preset.rawValue) {
                        state.audioEQ.apply(preset)
                        state.applyAudioEQChange()
                        state.showToast("实时音频 DSP 已切换：\(preset.rawValue)")
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                }
            }

            VStack(spacing: 6) {
                ForEach(0..<min(10, state.audioEQ.bands.count), id: \.self) { idx in
                    HStack(spacing: 6) {
                        Text(AudioEqualizerState.bandLabels[idx])
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(ZReelTheme.textMuted)
                            .frame(width: 28, alignment: .trailing)
                        Slider(
                            value: Binding(
                                get: { state.audioEQ.bands[idx] },
                                set: { newVal in
                                    state.audioEQ.bands[idx] = newVal
                                    state.applyAudioEQChange()
                                }
                            ),
                            in: -12...12,
                            step: 1
                        )
                        .tint(ZReelTheme.tungsten)
                        Text(String(format: "%+.0f", state.audioEQ.bands[idx]))
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(ZReelTheme.textSecondary)
                            .frame(width: 24, alignment: .trailing)
                    }
                }
            }
            .padding(8)
            .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))

            Toggle("夜间模式（实时软限幅动态压缩）", isOn: Binding(
                get: { state.audioEQ.nightModeEnabled },
                set: { newVal in
                    state.audioEQ.nightModeEnabled = newVal
                    state.applyAudioEQChange()
                }
            ))
            .toggleStyle(.switch)
            .font(.caption)

            HStack {
                Text("音频延迟 DSP：\(String(format: "+%.2fs", state.audioEQ.audioDelaySeconds))")
                    .font(.caption)
                    .foregroundStyle(ZReelTheme.textSecondary)
                Spacer()
                if state.audioEQ.audioDelaySeconds > 0 {
                    Button("归零") {
                        state.audioEQ.audioDelaySeconds = 0
                        state.applyAudioEQChange()
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(ZReelTheme.tungsten)
                }
            }
            Slider(
                value: Binding(
                    get: { state.audioEQ.audioDelaySeconds },
                    set: { newVal in
                        state.audioEQ.audioDelaySeconds = newVal
                        state.applyAudioEQChange()
                    }
                ),
                in: 0...5.0,
                step: 0.05
            )
            .tint(ZReelTheme.tungsten)

            Divider().overlay(ZReelTheme.hairline)

            Text("当前音轨：\(snap.audioTrackLabel)")
                .font(.caption)
                .foregroundStyle(ZReelTheme.tungsten)
            ForEach(snap.audioTracks) { track in
                Button {
                    state.playerEngine.selectAudioTrack(id: track.id)
                } label: {
                    HStack {
                        Image(systemName: track.isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(track.isSelected ? ZReelTheme.tungsten : ZReelTheme.textMuted)
                        Text(track.title)
                            .font(.system(size: 11.5))
                            .foregroundStyle(ZReelTheme.textPrimary)
                        Spacer()
                    }
                    .padding(7)
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func subtitleInspectorPanel(snap: PlayerStatusSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                state.pickAndLoadExternalSubtitle()
            } label: {
                Label("导入本地字幕 (.srt/.ass/.vtt)", systemImage: "doc.badge.plus")
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(ZReelTheme.tungsten.opacity(0.18), in: RoundedRectangle(cornerRadius: 7))
                    .foregroundStyle(ZReelTheme.tungsten)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 7) {
                Text("在线字幕自动匹配 (OpenSubtitles)")
                    .font(.caption.bold())
                    .foregroundStyle(ZReelTheme.doubanGreen)
                HStack(spacing: 6) {
                    TextField("片名（留空按哈希/IMDb匹配）", text: $onlineSubQuery)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                    Button(state.isSearchingSubtitles ? "搜中" : "搜字幕") {
                        Task { await state.searchOnlineSubtitles(customQuery: onlineSubQuery) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(state.isSearchingSubtitles)
                }

                ForEach(state.onlineSubtitles.prefix(5)) { sub in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sub.fileName)
                                .font(.system(size: 10.5, weight: .medium))
                                .lineLimit(1)
                            Text("\(sub.language.uppercased()) · ↓ \(sub.downloadCount)")
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(ZReelTheme.textMuted)
                        }
                        Spacer()
                        Button("应用") {
                            Task { await state.applyOnlineSubtitle(sub) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(6)
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(9)
            .background(ZReelTheme.doubanGreen.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))

            Text("当前：\(snap.subtitleTrackLabel)")
                .font(.caption)
                .foregroundStyle(ZReelTheme.textSecondary)

            ForEach(snap.subtitleTracks) { track in
                Button {
                    state.playerEngine.selectSubtitleTrack(id: track.id)
                } label: {
                    HStack {
                        Image(systemName: track.isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(track.isSelected ? ZReelTheme.tungsten : ZReelTheme.textMuted)
                        Text(track.title)
                            .font(.system(size: 11))
                            .foregroundStyle(ZReelTheme.textPrimary)
                        Spacer()
                    }
                    .padding(6)
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }

            Divider().overlay(ZReelTheme.hairline)

            Text("字幕字号 (\(Int(state.subtitleFontSize)) pt)").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
            Slider(value: $state.subtitleFontSize, in: 13...28).tint(ZReelTheme.tungsten)

            Text("时间轴微调 (\(String(format: "%+.1fs", state.subtitleOffsetSeconds)))").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
            Slider(
                value: Binding(
                    get: { state.subtitleOffsetSeconds },
                    set: { state.applySubtitleOffset($0) }
                ),
                in: -5.0...5.0,
                step: 0.1
            )
            .tint(ZReelTheme.tungsten)

            Toggle("开启中英双语字幕", isOn: $state.dualSubtitlesEnabled)
                .toggleStyle(.switch)
        }
    }

    private func streamChaptersEpisodesPanel(snap: PlayerStatusSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !snap.chapters.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("影片章节导航 (\(snap.chapters.count))")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(ZReelTheme.tungsten)
                    ForEach(snap.chapters) { ch in
                        Button {
                            state.jumpToChapter(ch)
                        } label: {
                            HStack {
                                Text(formatTime(ch.startTime))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(ZReelTheme.tungsten)
                                Text(ch.title)
                                    .font(.system(size: 11))
                                    .foregroundStyle(ZReelTheme.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(6)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if !state.activeEpisodeList.isEmpty {
                let grouped = EpisodeOrderingService.groupBySeason(state.activeEpisodeList)
                let curSeason = selectedInspectorSeason
                    ?? state.activeEpisode?.seasonNumber
                    ?? grouped.first?.season
                    ?? 1
                let seasonEpisodes = grouped.first(where: { $0.season == curSeason })?.episodes
                    ?? state.activeEpisodeList

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(grouped.count > 1
                             ? "剧集选集 (\(grouped.count)季·\(state.activeEpisodeList.count)集)"
                             : "剧集选集 (\(state.activeEpisodeList.count) 集)")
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
                            HStack(spacing: 5) {
                                ForEach(grouped, id: \.season) { g in
                                    let sel = g.season == curSeason
                                    Button("第\(g.season)季(\(g.episodes.count))") {
                                        selectedInspectorSeason = g.season
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10, weight: sel ? .bold : .medium, design: .monospaced))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(sel ? ZReelTheme.tungsten.opacity(0.22) : Color.white.opacity(0.05), in: Capsule())
                                    .foregroundStyle(sel ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
                                }
                            }
                        }
                    }

                    ForEach(seasonEpisodes) { ep in
                        let isCur = state.activeEpisode?.id == ep.id
                        Button {
                            state.playEpisode(ep)
                        } label: {
                            HStack(spacing: 8) {
                                Text(ep.codeLabel)
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(isCur ? ZReelTheme.void : ZReelTheme.tungsten)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(isCur ? ZReelTheme.tungsten : ZReelTheme.tungsten.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                                Text(ep.title)
                                    .font(.system(size: 11))
                                    .foregroundStyle(ZReelTheme.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(7)
                            .background(isCur ? ZReelTheme.tungsten.opacity(0.14) : Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Per-Media Skip Intro / Outro Policy (P1)
            if state.activePlayingMedia != nil {
                let introSec = state.activeSkipPolicy?.skipIntroSeconds ?? 0
                let outroSec = state.activeSkipPolicy?.skipOutroSeconds ?? 0
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("自动跳过片头 / 片尾", systemImage: "forward.end.fill")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(ZReelTheme.tungsten)
                        Spacer()
                        if introSec > 0 || outroSec > 0 {
                            Button("重置") {
                                state.saveSkipPolicy(introSeconds: 0, outroSeconds: 0)
                            }
                            .buttonStyle(.plain)
                            .font(.caption2)
                            .foregroundStyle(ZReelTheme.textMuted)
                        }
                    }

                    HStack(spacing: 6) {
                        Text("片头：\(Int(introSec))s")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(ZReelTheme.textSecondary)
                            .frame(width: 68, alignment: .leading)
                        Button("-15s") {
                            state.saveSkipPolicy(introSeconds: max(0, introSec - 15), outroSeconds: outroSec)
                        }
                        .buttonStyle(.bordered).controlSize(.mini)
                        Button("+15s") {
                            state.saveSkipPolicy(introSeconds: introSec + 15, outroSeconds: outroSec)
                        }
                        .buttonStyle(.bordered).controlSize(.mini)
                        Button("设当前") {
                            state.saveSkipPolicy(introSeconds: snap.currentTime, outroSeconds: outroSec)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ZReelTheme.tungsten)
                        .foregroundStyle(ZReelTheme.void)
                        .controlSize(.mini)
                        .help("将当前播放时刻设为本片跳过片头时长")
                    }

                    HStack(spacing: 6) {
                        Text("片尾：\(Int(outroSec))s")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(ZReelTheme.textSecondary)
                            .frame(width: 68, alignment: .leading)
                        Button("-15s") {
                            state.saveSkipPolicy(introSeconds: introSec, outroSeconds: max(0, outroSec - 15))
                        }
                        .buttonStyle(.bordered).controlSize(.mini)
                        Button("+15s") {
                            state.saveSkipPolicy(introSeconds: introSec, outroSeconds: outroSec + 15)
                        }
                        .buttonStyle(.bordered).controlSize(.mini)
                        Button("设当前") {
                            let rem = max(0, snap.duration - snap.currentTime)
                            state.saveSkipPolicy(introSeconds: introSec, outroSeconds: rem)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ZReelTheme.tungsten)
                        .foregroundStyle(ZReelTheme.void)
                        .controlSize(.mini)
                        .help("将当前剩余时长设为本片跳过片尾时长（自动连播下一集）")
                    }

                    Toggle("HLS M3U8 切片去广告代理", isOn: $state.hlsAdFilterEnabled)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.caption)
                }
                .padding(10)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(ZReelTheme.hairline, lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Rust librqbit 引擎")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(state.engineConnected ? ZReelTheme.doubanGreen : ZReelTheme.tungsten)
                    Spacer()
                    Button("重启") {
                        Task { await state.restartSidecar() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Text("监听：127.0.0.1:\(state.enginePort)\n状态：\(state.engineVersionText)\n键位预设：\(state.keybindingPreset.rawValue)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(ZReelTheme.textSecondary)

                if let t = state.activeTorrentStats {
                    Divider().overlay(ZReelTheme.hairline)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(t.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .lineLimit(2)
                        Text("速率：↓ \(t.formattedDownloadSpeed) / ↑ \(t.formattedUploadSpeed)\n节点：\(t.peers) Peers (\(t.seeders) Seeders)\n进度：\(ByteCountFormatter.string(fromByteCount: t.progressBytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: t.totalBytes, countStyle: .file))")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(ZReelTheme.doubanGreen)
                    }

                    Button {
                        Task { await state.saveActiveStreamToPermanentLibrary() }
                    } label: {
                        Label(state.isSavingStreamToDisk ? "正在归档..." : "流式预览转本地永久保存", systemImage: "internaldrive.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(ZReelTheme.doubanGreen.opacity(0.18), in: RoundedRectangle(cornerRadius: 7))
                            .foregroundStyle(ZReelTheme.doubanGreen)
                    }
                    .buttonStyle(.plain)
                    .disabled(state.isSavingStreamToDisk)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ZReelTheme.doubanGreen.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func formatTime(_ sec: Double) -> String {
        let total = max(0, Int(sec))
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}
