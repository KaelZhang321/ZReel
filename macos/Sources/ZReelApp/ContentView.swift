import SwiftUI
import UniformTypeIdentifiers
import ZReelCore

enum MiniStageCorner {
    case topLeading, topTrailing, bottomLeading, bottomTrailing

    var alignment: Alignment {
        switch self {
        case .topLeading: return .topLeading
        case .topTrailing: return .topTrailing
        case .bottomLeading: return .bottomLeading
        case .bottomTrailing: return .bottomTrailing
        }
    }
}

struct ContentView: View {
    @Bindable var state: AppState
    @State private var miniStageCorner: MiniStageCorner = .bottomTrailing
    @State private var miniStageDragOffset: CGSize = .zero

    var body: some View {
        GeometryReader { windowGeo in
            let winWidth = windowGeo.size.width
            ZStack {
                ZReelTheme.void.ignoresSafeArea()

                // Ambient Cinema Glow synced to selected movie accent
                ambientGlowLayer
                    .ignoresSafeArea()
                    .animation(.easeOut(duration: 0.45), value: state.selectedMedia?.accentHex)

                VStack(spacing: 0) {
                    topCommandBar(windowWidth: winWidth)

                    ZStack {
                        switch state.activeSpace {
                        case .library:
                            LibrarySpaceView(state: state)
                        case .discover:
                            DiscoverWorkspaceView(state: state)
                        case .browser:
                            BrowserSpaceView(state: state)
                        case .iptv:
                            IPTVWorkspaceView(state: state)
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
                    omniCommandOverlay(windowWidth: winWidth)
                }

                if state.isIngestingMagnet && !state.showingAddMagnetSheet {
                    VStack {
                        Spacer()
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small).tint(ZReelTheme.tungsten)
                            Text(state.ingestStatusMessage.isEmpty ? "正在解析磁力并匹配 IMDb..." : state.ingestStatusMessage)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(ZReelTheme.textPrimary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(ZReelTheme.cartridge.opacity(0.96), in: Capsule())
                        .overlay(Capsule().stroke(ZReelTheme.tungsten.opacity(0.55), lineWidth: 1))
                        .shadow(color: .black.opacity(0.5), radius: 14)
                        .padding(.bottom, state.toastMessage == nil ? 22 : 66)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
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

                if state.isAppLocked {
                    appLockOverlay
                }

                if !state.hasAcceptedCompliance {
                    ComplianceGateOverlay {
                        state.hasAcceptedCompliance = true
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: state.activeSpace)
        .animation(.easeInOut(duration: 0.2), value: state.toastMessage)
        .sheet(isPresented: $state.showingSettings) {
            SettingsSheetView(state: state)
        }
        .sheet(isPresented: $state.showingAddMagnetSheet) {
            AddMagnetSheetView(state: state)
        }
        .sheet(isPresented: $state.showingCloud115Sheet) {
            Cloud115SheetView(state: state)
        }
        .sheet(isPresented: $state.showingTransfersSheet) {
            TransfersSheetView(state: state)
        }
        .sheet(isPresented: $state.showingWatchHistorySheet) {
            WatchHistorySheetView(state: state)
        }
        .sheet(item: $state.rematchTargetMedia) { media in
            RematchSheetView(state: state, media: media)
        }
        .sheet(item: $state.pendingIMDbConfirmation) { pending in
            IMDbConfirmCandidateSheetView(state: state, pending: pending)
        }
        .sheet(item: $state.editingNotesMedia) { media in
            NotesEditorSheetView(state: state, media: media)
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleFileDrop(providers)
        }
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        let matching = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !matching.isEmpty else {
            return false
        }
        Task {
            var droppedURLs: [URL] = []
            for provider in matching {
                let url: URL? = await withCheckedContinuation { cont in
                    _ = provider.loadObject(ofClass: URL.self) { loaded, _ in
                        cont.resume(returning: loaded)
                    }
                }
                if let url { droppedURLs.append(url) }
            }
            guard !droppedURLs.isEmpty else { return }

            await MainActor.run {
                var comicCandidates: [URL] = []
                var videoDirs: [URL] = []

                for url in droppedURLs {
                    let ext = url.pathExtension.lowercased()
                    var isDir: ObjCBool = false
                    let existsAsDir = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue

                    if existsAsDir {
                        let discoveredComics = ComicBatchImporter.discoverArchives(in: [url]).archives
                        if !discoveredComics.isEmpty {
                            comicCandidates.append(url)
                        }
                        if discoveredComics.isEmpty || droppedURLs.count == 1 {
                            let hasVideos = (try? FileManager.default.subpathsOfDirectory(atPath: url.path))?
                                .contains(where: { LocalDirectoryScanner.videoExtensions.contains((($0 as NSString).pathExtension).lowercased()) }) ?? false
                            if hasVideos || discoveredComics.isEmpty {
                                videoDirs.append(url)
                            }
                        }
                    } else if ZipComicArchive.supportedArchiveExtensions.contains(ext) {
                        comicCandidates.append(url)
                    } else if ext == "torrent" {
                        state.openTorrentFile(url)
                    } else if SubtitleParser.supportedExtensions.contains(ext) {
                        do {
                            try state.playerEngine.loadExternalSubtitle(url: url)
                            state.showToast("已拖入外挂字幕：\(url.lastPathComponent)")
                        } catch {
                            state.showToast("字幕解析失败：\(error.localizedDescription)")
                        }
                    } else if LocalDirectoryScanner.videoExtensions.contains(ext) {
                        state.openLocalVideoFile(url)
                    } else {
                        state.showToast("不支持的文件格式：.\(ext)")
                    }
                }

                if !comicCandidates.isEmpty {
                    state.importComicURLs(comicCandidates)
                }
                for dir in videoDirs {
                    state.scanLocalDirectory(dir)
                }
            }
        }
        return true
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

    private func topCommandBar(windowWidth: CGFloat) -> some View {
        let showFullOmni = windowWidth >= 1220
        let showEngineLabel = windowWidth >= 1120
        let showAllSpaceLabels = windowWidth >= 1020
        let showHistoryLabel = windowWidth >= 980
        return HStack(spacing: windowWidth >= 1040 ? 10 : 6) {
            // Leave breathing room for macOS window traffic lights
            Spacer().frame(width: 64)

            HStack(spacing: 7) {
                RoundedRectangle(cornerRadius: 5)
                    .fill(LinearGradient(colors: [ZReelTheme.tungsten, Color(hex: "#B57322")], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 20, height: 20)
                    .overlay(
                        Image(systemName: "film.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(ZReelTheme.void)
                    )
                if windowWidth >= 980 {
                    Text("ZREEL")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .tracking(1.6)
                        .foregroundStyle(ZReelTheme.textPrimary)
                }
            }
            .fixedSize()

            Spacer(minLength: 4)

            // 5-Mode Spatial Switcher (responsive on narrow windows)
            HStack(spacing: 2) {
                ForEach(SpatialMode.allCases) { mode in
                    let isActive = state.activeSpace == mode
                    Button {
                        state.activeSpace = mode
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: mode.systemImage)
                                .font(.system(size: 11, weight: .semibold))
                            if showAllSpaceLabels || isActive {
                                Text(mode.rawValue)
                                    .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                            }
                            if mode == .browser && !state.sniffedMagnets.isEmpty {
                                Text("\(state.sniffedMagnets.count)")
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 4.5)
                                    .padding(.vertical, 1)
                                    .background(ZReelTheme.doubanGreen.opacity(0.22), in: Capsule())
                                    .foregroundStyle(ZReelTheme.doubanGreen)
                            }
                        }
                        .padding(.horizontal, windowWidth >= 1100 ? 11 : 8)
                        .padding(.vertical, 6)
                        .background(isActive ? ZReelTheme.tungsten.opacity(0.18) : .clear, in: Capsule())
                        .overlay(Capsule().stroke(isActive ? ZReelTheme.tungsten.opacity(0.42) : .clear, lineWidth: 1))
                        .foregroundStyle(isActive ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .help(mode.rawValue)
                }
            }
            .padding(3)
            .background(Color.white.opacity(0.05), in: Capsule())
            .overlay(Capsule().stroke(ZReelTheme.hairline, lineWidth: 1))
            .fixedSize()
            .layoutPriority(2)

            Spacer(minLength: 4)

            // Omni-Magnet Pill trigger
            Button {
                state.showingOmniCommand = true
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                    if showFullOmni {
                        Text("搜片 / 粘磁力 / 输网址")
                            .font(.system(size: 11.5))
                            .lineLimit(1)
                    }
                    Text("⌘K")
                        .font(.system(size: 10, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(ZReelTheme.textPrimary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5.5)
                .background(Color.white.opacity(0.05), in: Capsule())
                .overlay(Capsule().stroke(ZReelTheme.hairline, lineWidth: 1))
                .foregroundStyle(ZReelTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .fixedSize()

            if state.appLockEnabled {
                Button {
                    state.lockNow()
                } label: {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11))
                        .frame(width: 26, height: 26)
                        .background(Color.white.opacity(0.05), in: Circle())
                        .foregroundStyle(ZReelTheme.tungsten)
                }
                .buttonStyle(.plain)
                .help("立即锁定 ZReel")
            }

            Button {
                state.refreshWatchHistory()
                state.showingWatchHistorySheet = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 11))
                    if showHistoryLabel {
                        Text("历史")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    if !state.watchHistory.isEmpty {
                        Text("\(state.watchHistory.count)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.05), in: Capsule())
                .overlay(Capsule().stroke(ZReelTheme.hairline, lineWidth: 1))
                .foregroundStyle(state.watchHistory.isEmpty ? ZReelTheme.textSecondary : ZReelTheme.tungsten)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("观影历史与断点续播")

            Button {
                state.showingCloud115Sheet = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "icloud.and.arrow.down.fill")
                        .font(.system(size: 11))
                    Text("115")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(state.hasCloud115Configured ? Color.cyan.opacity(0.14) : Color.white.opacity(0.05), in: Capsule())
                .overlay(Capsule().stroke(state.hasCloud115Configured ? Color.cyan.opacity(0.45) : ZReelTheme.hairline, lineWidth: 1))
                .foregroundStyle(state.hasCloud115Configured ? Color.cyan : ZReelTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("115 网盘 · 通过 115 链接播放与离线同步")

            Button {
                state.showingTransfersSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 11))
                    if !state.activeTorrents.isEmpty {
                        Text("\(state.activeTorrents.count)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.05), in: Capsule())
                .overlay(Capsule().stroke(ZReelTheme.hairline, lineWidth: 1))
                .foregroundStyle(state.activeTorrents.isEmpty ? ZReelTheme.textSecondary : ZReelTheme.doubanGreen)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("传输队列与缓存管理")

            // Sidecar pulse chip (click to open console/settings)
            Button {
                state.showingSettings = true
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(state.engineConnected ? ZReelTheme.doubanGreen : Color.orange)
                        .frame(width: 6, height: 6)
                    if showEngineLabel {
                        Text(state.engineSpeedText)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(state.engineConnected ? ZReelTheme.doubanGreen : ZReelTheme.tungsten)
                            .lineLimit(1)
                    }
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(ZReelTheme.textSecondary)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.04), in: Capsule())
                .overlay(Capsule().stroke(ZReelTheme.hairline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
        .background(ZReelTheme.void.opacity(0.76))
        .overlay(alignment: .bottom) {
            Rectangle().fill(ZReelTheme.hairline).frame(height: 1)
        }
    }

    private var miniStageOverlay: some View {
        GeometryReader { geo in
            ZStack(alignment: miniStageCorner.alignment) {
                Color.clear
                VStack(spacing: 0) {
                    ZStack(alignment: .bottomTrailing) {
                        TheaterVideoSurfaceView(
                            player: state.playerEngine.avPlayer,
                            fillMode: true
                        )
                        .frame(width: 280, height: 158)
                        .background(Color.black)

                        Button {
                            state.togglePlayPause()
                        } label: {
                            Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 11, weight: .bold))
                                .frame(width: 26, height: 26)
                                .background(ZReelTheme.void.opacity(0.76), in: Circle())
                                .foregroundStyle(ZReelTheme.tungsten)
                        }
                        .buttonStyle(.plain)
                        .padding(8)
                    }

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("正在播放：\(state.activePlayingMedia?.title ?? "")")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(ZReelTheme.textPrimary)
                                .lineLimit(1)
                            Text("拖拽吸附四角 · 点击返回剧场")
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
                .frame(width: 280)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(ZReelTheme.tungsten.opacity(0.5), lineWidth: 1))
                .shadow(color: .black.opacity(0.65), radius: 22)
                .padding(.top, 64)
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
                .offset(miniStageDragOffset)
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { value in
                            miniStageDragOffset = value.translation
                        }
                        .onEnded { value in
                            let currentX: CGFloat = (miniStageCorner == .topLeading || miniStageCorner == .bottomLeading) ? 160 : (geo.size.width - 160)
                            let currentY: CGFloat = (miniStageCorner == .topLeading || miniStageCorner == .topTrailing) ? 160 : (geo.size.height - 160)
                            let targetX = currentX + value.predictedEndTranslation.width
                            let targetY = currentY + value.predictedEndTranslation.height
                            let isLeft = targetX < geo.size.width * 0.5
                            let isTop = targetY < geo.size.height * 0.5
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                                if isTop && isLeft {
                                    miniStageCorner = .topLeading
                                } else if isTop {
                                    miniStageCorner = .topTrailing
                                } else if isLeft {
                                    miniStageCorner = .bottomLeading
                                } else {
                                    miniStageCorner = .bottomTrailing
                                }
                                miniStageDragOffset = .zero
                            }
                        }
                )
                .onTapGesture { state.activeSpace = .theater }
            }
        }
    }

    private func omniCommandOverlay(windowWidth: CGFloat) -> some View {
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
                    if let expandedMagnet = MediaFilenameParser.expandBareInfoHashIfNeeded(state.omniQuery) {
                        let parsed = MediaFilenameParser.parse(expandedMagnet)
                        VStack(spacing: 6) {
                            Button {
                                state.showingOmniCommand = false
                                Task { await state.ingestMagnetToLibrary(expandedMagnet, autoPlay: false) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("解析并自动匹配 IMDb 入库：\(parsed.cleanTitle)")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(ZReelTheme.tungsten)
                                        Text("\(parsed.resolution) · \(parsed.dynamicRange) · \(parsed.videoCodec)\(parsed.releaseYear.map { " · \($0)" } ?? "")")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(ZReelTheme.textSecondary)
                                    }
                                    Spacer()
                                    Text("IMDb 补全入库 ↵")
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

                            Button {
                                state.showingOmniCommand = false
                                Task { await state.ingestMagnetToLibrary(expandedMagnet, autoPlay: true) }
                            } label: {
                                HStack {
                                    Text("入库并立即边下边播")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(ZReelTheme.doubanGreen)
                                    Spacer()
                                    Text("▶ 立即起播")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(ZReelTheme.doubanGreen)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(ZReelTheme.doubanGreen.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            Button {
                                state.showingOmniCommand = false
                                Task { await state.syncMagnetTo115(magnetURI: expandedMagnet) }
                            } label: {
                                HStack {
                                    Text("同步到 115 网盘云离线下载")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(Color.cyan)
                                    Spacer()
                                    Text("☁ 同步 115")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(Color.cyan)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Color.cyan.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    } else if Cloud115Service.parse115Link(state.omniQuery) != nil {
                        let raw115 = state.omniQuery
                        VStack(spacing: 6) {
                            Button {
                                state.showingOmniCommand = false
                                state.omniQuery = ""
                                Task { await state.playCloud115Link(raw115, saveToLibrary: false) }
                            } label: {
                                HStack {
                                    Label("通过 115 链接立即播放", systemImage: "icloud.and.arrow.down.fill")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(Color.cyan)
                                    Spacer()
                                    Text("▶ 立即播放 ↵")
                                        .font(.caption2.monospaced())
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.cyan.opacity(0.2), in: Capsule())
                                        .foregroundStyle(Color.cyan)
                                }
                                .padding(10)
                                .background(Color.cyan.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                            }
                            .buttonStyle(.plain)

                            Button {
                                state.showingOmniCommand = false
                                state.omniQuery = ""
                                Task { await state.playCloud115Link(raw115, saveToLibrary: true) }
                            } label: {
                                HStack {
                                    Text("匹配 IMDb 并以 115 片源入库播放")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(ZReelTheme.tungsten)
                                    Spacer()
                                    Text("入库 + 播放")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(ZReelTheme.tungsten)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(ZReelTheme.tungsten.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        let filtered = state.mediaItems.filter {
                            state.omniQuery.isEmpty
                                || $0.title.localizedCaseInsensitiveContains(state.omniQuery)
                                || $0.originalTitle.localizedCaseInsensitiveContains(state.omniQuery)
                                || $0.director.localizedCaseInsensitiveContains(state.omniQuery)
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

                        if !state.omniQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                            HStack(spacing: 8) {
                                Button("在聚合源中搜索「\(state.omniQuery)」→") {
                                    state.aggregatorQuery = state.omniQuery
                                    state.browserSubMode = .aggregator
                                    state.activeSpace = .browser
                                    state.showingOmniCommand = false
                                    Task { await state.runAggregatorSearch() }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                if !state.tmdbAPIKey.isEmpty {
                                    Button("查 TMDB 全球库") {
                                        Task { await state.searchOmniTMDB() }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                            .padding(.top, 4)

                            ForEach(state.omniTMDBResults.prefix(3)) { cand in
                                HStack {
                                    Text("[TMDB] \(cand.title)")
                                        .font(.system(size: 12, weight: .medium))
                                    if let y = cand.releaseYear {
                                        Text("(\(y))").font(.caption).foregroundStyle(ZReelTheme.textMuted)
                                    }
                                    Spacer()
                                    Text("★ \(String(format: "%.1f", cand.voteAverage))")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(ZReelTheme.tungsten)
                                }
                                .padding(7)
                                .background(Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 7))
                            }
                        }
                    }
                }
                .padding(12)
            }
            .frame(width: min(560, max(360, windowWidth - 48)))
            .background(ZReelTheme.surface.opacity(0.97), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(ZReelTheme.tungsten.opacity(0.4), lineWidth: 1))
            .shadow(color: .black.opacity(0.75), radius: 36)
            .padding(.top, 92)
        }
    }

    private var appLockOverlay: some View {
        ZStack {
            ZReelTheme.void.opacity(0.96).ignoresSafeArea()
            VStack(spacing: 16) {
                RoundedRectangle(cornerRadius: 14)
                    .fill(LinearGradient(colors: [ZReelTheme.tungsten, Color(hex: "#B57322")], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 56, height: 56)
                    .overlay(
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(ZReelTheme.void)
                    )
                Text("ZReel 私人影院已锁定")
                    .font(.system(size: 20, weight: .bold, design: .serif))
                    .foregroundStyle(ZReelTheme.textPrimary)
                Text("使用 \(AppLockService.biometryLabel()) 验证身份以访问片库与播放记录")
                    .font(.callout)
                    .foregroundStyle(ZReelTheme.textSecondary)
                Button {
                    Task { await state.unlockWithBiometrics() }
                } label: {
                    Label("使用 \(AppLockService.biometryLabel()) 解锁", systemImage: "touchid")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(ZReelTheme.void)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
            .padding(32)
            .background(ZReelTheme.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(ZReelTheme.tungsten.opacity(0.35), lineWidth: 1))
        }
        .task {
            await state.unlockWithBiometrics()
        }
    }

    private func handleOmniSubmit() {
        let q = state.omniQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if let magnet = MediaFilenameParser.expandBareInfoHashIfNeeded(q) {
            state.showingOmniCommand = false
            state.omniQuery = ""
            Task { await state.ingestMagnetToLibrary(magnet, autoPlay: false) }
        } else if Cloud115Service.parse115Link(q) != nil {
            state.showingOmniCommand = false
            state.omniQuery = ""
            Task { await state.playCloud115Link(q, saveToLibrary: false) }
        } else if q.lowercased().hasPrefix("http://") || q.lowercased().hasPrefix("https://") {
            state.browserURLString = q
            state.activeSpace = .browser
            state.showingOmniCommand = false
        }
    }
}
