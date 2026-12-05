import SwiftUI
import ZReelCore

struct ContentView: View {
    @Bindable var state: AppState

    var body: some View {
        ZStack {
            ZReelTheme.void.ignoresSafeArea()

            // Ambient Cinema Glow synced to selected movie accent
            ambientGlowLayer
                .ignoresSafeArea()
                .animation(.easeOut(duration: 0.45), value: state.selectedMedia?.accentHex)

            VStack(spacing: 0) {
                topCommandBar

                ZStack {
                    switch state.activeSpace {
                    case .library:
                        LibrarySpaceView(state: state)
                    case .browser:
                        BrowserSpaceView(state: state)
                    case .theater:
                        TheaterSpaceView(state: state)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if state.showMiniStage {
                miniStageOverlay
            }

            if state.showingOmniCommand {
                omniCommandOverlay
            }

            if let toast = state.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(ZReelTheme.textPrimary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(ZReelTheme.cartridge.opacity(0.95), in: Capsule())
                        .overlay(Capsule().stroke(ZReelTheme.tungsten.opacity(0.45), lineWidth: 1))
                        .shadow(color: .black.opacity(0.45), radius: 14)
                        .padding(.bottom, 22)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: state.activeSpace)
        .animation(.easeInOut(duration: 0.2), value: state.toastMessage)
    }

    private var ambientGlowLayer: some View {
        let accent = Color(hex: state.selectedMedia?.accentHex ?? "#E8A849")
        return ZStack {
            RadialGradient(
                colors: [accent.opacity(0.24), .clear],
                center: UnitPoint(x: 0.22, y: 0.14),
                startRadius: 20,
                endRadius: 580
            )
            RadialGradient(
                colors: [ZReelTheme.tungsten.opacity(0.10), .clear],
                center: UnitPoint(x: 0.86, y: 0.18),
                startRadius: 10,
                endRadius: 460
            )
        }
    }

    private var topCommandBar: some View {
        HStack(spacing: 14) {
            // Leave breathing room for macOS window traffic lights
            Spacer().frame(width: 68)

            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(LinearGradient(colors: [ZReelTheme.tungsten, Color(hex: "#B57322")], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 20, height: 20)
                    .overlay(
                        Image(systemName: "film.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(ZReelTheme.void)
                    )
                Text("ZREEL")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .tracking(1.6)
                    .foregroundStyle(ZReelTheme.textPrimary)
            }

            Spacer()

            // 3-Mode Spatial Switcher
            HStack(spacing: 2) {
                ForEach(SpatialMode.allCases) { mode in
                    let isActive = state.activeSpace == mode
                    Button {
                        state.activeSpace = mode
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: mode.systemImage)
                                .font(.system(size: 11, weight: .semibold))
                            Text(mode.rawValue)
                                .font(.system(size: 12, weight: .medium))
                            if mode == .browser && !state.sniffedMagnets.isEmpty {
                                Text("\(state.sniffedMagnets.count)")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(ZReelTheme.doubanGreen.opacity(0.22), in: Capsule())
                                    .foregroundStyle(ZReelTheme.doubanGreen)
                            }
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6)
                        .background(isActive ? ZReelTheme.tungsten.opacity(0.18) : .clear, in: Capsule())
                        .overlay(Capsule().stroke(isActive ? ZReelTheme.tungsten.opacity(0.42) : .clear, lineWidth: 1))
                        .foregroundStyle(isActive ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Color.white.opacity(0.05), in: Capsule())
            .overlay(Capsule().stroke(ZReelTheme.hairline, lineWidth: 1))

            Spacer()

            // Omni-Magnet Pill trigger
            Button {
                state.showingOmniCommand = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                    Text("搜片 / 粘磁力 / 输网址")
                        .font(.system(size: 11.5))
                    Text("⌘K")
                        .font(.system(size: 10, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(ZReelTheme.textPrimary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5.5)
                .background(Color.white.opacity(0.05), in: Capsule())
                .overlay(Capsule().stroke(ZReelTheme.hairline, lineWidth: 1))
                .foregroundStyle(ZReelTheme.textSecondary)
            }
            .buttonStyle(.plain)

            // Sidecar pulse chip
            HStack(spacing: 6) {
                Circle()
                    .fill(state.engineConnected ? ZReelTheme.doubanGreen : ZReelTheme.tungsten)
                    .frame(width: 6, height: 6)
                Text(state.engineConnected ? state.engineSpeedText : "Engine 就绪")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(state.engineConnected ? ZReelTheme.doubanGreen : ZReelTheme.tungsten)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.04), in: Capsule())
            .overlay(Capsule().stroke(ZReelTheme.hairline, lineWidth: 1))
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
        .background(ZReelTheme.void.opacity(0.76))
        .overlay(alignment: .bottom) {
            Rectangle().fill(ZReelTheme.hairline).frame(height: 1)
        }
    }

    private var miniStageOverlay: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                VStack(spacing: 0) {
                    ZStack {
                        LinearGradient(
                            colors: [Color(hex: state.activePlayingMedia?.accentHex ?? "#E8A849").opacity(0.55), ZReelTheme.void],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image(systemName: state.isPlaying ? "waveform" : "pause.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(ZReelTheme.tungsten)
                    }
                    .frame(height: 92)

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("正在播放：\(state.activePlayingMedia?.title ?? "")")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(ZReelTheme.textPrimary)
                                .lineLimit(1)
                            Text("点击返回影院剧场")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(ZReelTheme.doubanGreen)
                        }
                        Spacer()
                        Button {
                            state.closeMiniStage()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .padding(6)
                                .background(Color.white.opacity(0.08), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    .background(ZReelTheme.surface)
                }
                .frame(width: 256)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(ZReelTheme.tungsten.opacity(0.5), lineWidth: 1))
                .shadow(color: .black.opacity(0.65), radius: 22)
                .onTapGesture { state.activeSpace = .theater }
                .padding(20)
            }
        }
    }

    private var omniCommandOverlay: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.62)
                .ignoresSafeArea()
                .onTapGesture { state.showingOmniCommand = false }

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(ZReelTheme.tungsten)
                    TextField("粘贴 magnet:? 链接、搜片名或输入网址...", text: $state.omniQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .foregroundStyle(ZReelTheme.textPrimary)
                        .onSubmit { handleOmniSubmit() }
                    Button("关闭") { state.showingOmniCommand = false }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(ZReelTheme.textSecondary)
                }
                .padding(14)

                Divider().overlay(ZReelTheme.hairline)

                VStack(alignment: .leading, spacing: 6) {
                    if state.omniQuery.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("magnet:?") {
                        let parsed = MediaFilenameParser.parse(state.omniQuery)
                        Button {
                            let q = state.omniQuery
                            state.showingOmniCommand = false
                            state.playMagnetURI(q)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("立即边下边播：\(parsed.cleanTitle)")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(ZReelTheme.tungsten)
                                    Text("\(parsed.resolution) · \(parsed.dynamicRange) · \(parsed.videoCodec)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(ZReelTheme.textSecondary)
                                }
                                Spacer()
                                Text("回车秒播 ↵")
                                    .font(.caption2.monospaced())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(ZReelTheme.tungsten.opacity(0.2), in: Capsule())
                                    .foregroundStyle(ZReelTheme.tungsten)
                            }
                            .padding(10)
                            .background(ZReelTheme.tungsten.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                        }
                        .buttonStyle(.plain)
                    } else {
                        let filtered = state.mediaItems.filter {
                            state.omniQuery.isEmpty
                                || $0.title.localizedCaseInsensitiveContains(state.omniQuery)
                                || $0.originalTitle.localizedCaseInsensitiveContains(state.omniQuery)
                        }
                        ForEach(filtered.prefix(5)) { item in
                            Button {
                                state.selectedMediaId = item.id
                                state.activeSpace = .library
                                state.showingOmniCommand = false
                            } label: {
                                HStack {
                                    Text(item.title)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(ZReelTheme.textPrimary)
                                    Text("\(item.originalTitle) (\(item.releaseYear))")
                                        .font(.system(size: 11))
                                        .foregroundStyle(ZReelTheme.textMuted)
                                    Spacer()
                                    if let imdb = item.imdbRating {
                                        Text("IMDb \(String(format: "%.1f", imdb.score))")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(ZReelTheme.tungsten)
                                    }
                                    if let db = item.doubanRating {
                                        Text("豆 \(String(format: "%.1f", db.score))")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(ZReelTheme.doubanGreen)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(12)
            }
            .frame(width: 560)
            .background(ZReelTheme.surface.opacity(0.97), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(ZReelTheme.tungsten.opacity(0.4), lineWidth: 1))
            .shadow(color: .black.opacity(0.75), radius: 36)
            .padding(.top, 92)
        }
    }

    private func handleOmniSubmit() {
        let q = state.omniQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if q.lowercased().hasPrefix("magnet:?") {
            state.showingOmniCommand = false
            state.playMagnetURI(q)
        } else if q.lowercased().hasPrefix("http://") || q.lowercased().hasPrefix("https://") {
            state.browserURLString = q
            state.activeSpace = .browser
            state.showingOmniCommand = false
        }
    }
}
