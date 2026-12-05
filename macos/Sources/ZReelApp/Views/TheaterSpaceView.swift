import SwiftUI
import ZReelCore

private enum InspectorTab: String, CaseIterable {
    case video = "画面"
    case audio = "音频 EQ"
    case subtitle = "字幕"
    case stream = "片流"
}

struct TheaterSpaceView: View {
    @Bindable var state: AppState
    @State private var activeTab: InspectorTab = .video
    @State private var brightness: Double = 1.0
    @State private var saturation: Double = 1.05
    @State private var eqBands: [Double] = [0.68, 0.56, 0.44, 0.62, 0.75, 0.70, 0.58, 0.48]

    var body: some View {
        HStack(spacing: 0) {
            theaterCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if state.showingInspector {
                Divider().overlay(ZReelTheme.hairlineHi)
                inspectorDrawer
                    .frame(width: 300)
            }
        }
        .background(Color(hex: "#040507"))
    }

    private var theaterCanvas: some View {
        let media = state.activePlayingMedia ?? state.selectedMedia
        let accent = Color(hex: media?.accentHex ?? "#E8A849")

        return ZStack {
            // KSPlayer Render Target Placeholder (Phase 1 binds directly to KSPlayerLayer)
            LinearGradient(colors: [accent.opacity(0.32), Color(hex: "#050609")], startPoint: .topTrailing, endPoint: .bottomLeading)
                .brightness(brightness - 1.0)
                .saturation(saturation)
                .ignoresSafeArea()

            VStack {
                // Top Theater HUD
                HStack {
                    Button {
                        state.activeSpace = .library
                    } label: {
                        Label("返回放映室 (保持微窗)", systemImage: "chevron.left")
                            .font(.system(size: 11.5, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(media.map { "\($0.title) · \($0.originalTitle)" } ?? "等待载入片源")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(state.activePlayingSource?.technicalSummary ?? "KSPlayer · VideoToolbox HDR / Dolby Vision 管线就绪")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(ZReelTheme.textSecondary)
                    }
                    .padding(.leading, 6)

                    Spacer()

                    HStack(spacing: 6) {
                        specChip("KSPlayer · EDR")
                        specChip("DOLBY VISION")
                        specChip("ATMOS")
                    }
                }
                .padding(16)

                Spacer()

                // Subtitle Safe Zone
                VStack(spacing: 3) {
                    Text("「恐惧是思维的杀手，我必须直面恐惧。」")
                        .font(.system(size: state.subtitleFontSize, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black, radius: 6, y: 2)
                    if state.dualSubtitlesEnabled {
                        Text("\"Fear is the mind-killer. I must face my fear.\"")
                            .font(.system(size: max(11, state.subtitleFontSize - 4)))
                            .foregroundStyle(ZReelTheme.tungsten.opacity(0.95))
                            .shadow(color: .black, radius: 5, y: 2)
                    }
                }
                .padding(.bottom, 12)

                // Floating Cockpit HUD
                floatingCockpit
                    .padding(.horizontal, 18)
                    .padding(.bottom, 16)
            }
        }
    }

    private var floatingCockpit: some View {
        VStack(spacing: 10) {
            HStack {
                Text(formattedTime(ratio: state.playbackProgressRatio))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(ZReelTheme.textSecondary)
                Spacer()
                Text("rqbit 流正常 · ↓ \(state.engineSpeedText) · 68 Peers · 缓冲余量 +06:14")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(ZReelTheme.doubanGreen)
            }

            // Swarm Pulse Scrubber (Canvas rendered piece bitfield + played progress)
            GeometryReader { geo in
                Canvas { ctx, size in
                    let bgRect = CGRect(origin: .zero, size: size)
                    ctx.fill(Path(roundedRect: bgRect, cornerRadius: 5), with: .color(.white.opacity(0.1)))

                    // Head 2% + active buffered range + tail 1% (moov/cues priority)
                    let cachedSegments: [(Double, Double)] = [
                        (0.0, 0.14),
                        (max(0, state.playbackProgressRatio - 0.03), min(1.0, state.playbackProgressRatio + 0.18)),
                        (0.97, 1.0)
                    ]
                    for (start, end) in cachedSegments {
                        let r = CGRect(x: size.width * start, y: 2, width: max(4, size.width * (end - start)), height: size.height - 4)
                        ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(ZReelTheme.dolbySilver.opacity(0.36)))
                    }

                    // Urgent Time-Critical piece indicator
                    let urgentX = min(size.width - 14, size.width * (state.playbackProgressRatio + 0.02))
                    let urgentRect = CGRect(x: urgentX, y: 2, width: 14, height: size.height - 4)
                    ctx.fill(Path(roundedRect: urgentRect, cornerRadius: 3), with: .color(ZReelTheme.doubanGreen.opacity(0.8)))

                    // Played amber bar
                    let playedRect = CGRect(x: 0, y: 0, width: size.width * state.playbackProgressRatio, height: size.height)
                    ctx.fill(Path(roundedRect: playedRect, cornerRadius: 5), with: .color(ZReelTheme.tungsten))
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let ratio = max(0, min(1, value.location.x / max(1, geo.size.width)))
                            state.playbackProgressRatio = ratio
                        }
                        .onEnded { _ in
                            state.showToast("rqbit 已抢占 Time-Critical 分片窗口")
                        }
                )
            }
            .frame(height: 12)

            HStack(spacing: 10) {
                Button {
                    state.isPlaying.toggle()
                } label: {
                    Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 32, height: 32)
                        .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(ZReelTheme.void)
                }
                .buttonStyle(.plain)

                HStack(spacing: 6) {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(ZReelTheme.textSecondary)
                    Slider(value: $state.volumePercent, in: 0...200)
                        .frame(width: 90)
                        .tint(state.volumePercent > 100 ? .red : ZReelTheme.tungsten)
                    Text("\(Int(state.volumePercent))%")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(state.volumePercent > 100 ? .red : ZReelTheme.tungsten)
                        .frame(width: 38, alignment: .leading)
                }

                Spacer()

                Button {
                    let rates = [1.0, 1.25, 1.5, 2.0, 0.75]
                    if let idx = rates.firstIndex(of: state.playbackRate) {
                        state.playbackRate = rates[(idx + 1) % rates.count]
                    } else {
                        state.playbackRate = 1.0
                    }
                    state.showToast("倍速：\(String(format: "%.2gx", state.playbackRate))（保持原音调）")
                } label: {
                    Text("\(String(format: "%.2gx", state.playbackRate))")
                        .font(.system(size: 11, design: .monospaced))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)

                Button {
                    state.dualSubtitlesEnabled.toggle()
                } label: {
                    Text(state.dualSubtitlesEnabled ? "中英双语" : "单语字幕")
                        .font(.system(size: 11))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)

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
            }
        }
        .padding(14)
        .background(ZReelTheme.surface.opacity(0.88), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
    }

    private var inspectorDrawer: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(InspectorTab.allCases, id: \.self) { tab in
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
                        VStack(alignment: .leading, spacing: 10) {
                            Text("画面亮度 (\(Int(brightness * 100))%)").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
                            Slider(value: $brightness, in: 0.7...1.3).tint(ZReelTheme.tungsten)
                            Text("色彩饱和度 (\(Int(saturation * 100))%)").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
                            Slider(value: $saturation, in: 0.5...1.6).tint(ZReelTheme.tungsten)
                        }
                    case .audio:
                        VStack(alignment: .leading, spacing: 12) {
                            Text("8 段快速音频均衡器").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
                            HStack(alignment: .bottom, spacing: 8) {
                                ForEach(Array(eqBands.enumerated()), id: \.offset) { _, val in
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(LinearGradient(colors: [ZReelTheme.tungsten, ZReelTheme.tungsten.opacity(0.35)], startPoint: .top, endPoint: .bottom))
                                        .frame(height: 76 * val)
                                }
                            }
                            .frame(height: 82, alignment: .bottom)
                            .padding(10)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))

                            HStack(spacing: 8) {
                                Button("IMAX 低音") { eqBands = [0.85, 0.72, 0.50, 0.55, 0.62, 0.60, 0.55, 0.48] }
                                Button("夜间人声") { eqBands = [0.35, 0.42, 0.60, 0.86, 0.90, 0.78, 0.52, 0.40] }
                            }
                            .buttonStyle(.bordered)
                        }
                    case .subtitle:
                        VStack(alignment: .leading, spacing: 10) {
                            Text("字幕字号 (\(Int(state.subtitleFontSize)) pt)").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
                            Slider(value: $state.subtitleFontSize, in: 13...24).tint(ZReelTheme.tungsten)
                            Toggle("开启中英双语字幕", isOn: $state.dualSubtitlesEnabled)
                                .toggleStyle(.switch)
                        }
                    case .stream:
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Rust zreel-engine 流状态")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(ZReelTheme.doubanGreen)
                            Text("端口：127.0.0.1:19527\n协议：HTTP 206 Partial Content\n解码：Apple VideoToolbox HEVC 10-bit")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(ZReelTheme.textSecondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(ZReelTheme.doubanGreen.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(14)
            }
        }
        .background(ZReelTheme.surface)
    }

    private func specChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(ZReelTheme.dolbySilver.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(ZReelTheme.dolbySilver.opacity(0.28), lineWidth: 1))
            .foregroundStyle(ZReelTheme.dolbySilver)
    }

    private func formattedTime(ratio: Double) -> String {
        let total = 166 * 60
        let cur = Int(Double(total) * ratio)
        return String(format: "%02d:%02d:%02d / 02:46:00", cur / 3600, (cur % 3600) / 60, cur % 60)
    }
}
