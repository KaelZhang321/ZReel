import AppKit
import SwiftUI
import ZReelCore

struct LibrarySpaceView: View {
    @Bindable var state: AppState
    @State private var showingNewCollectionPopover = false
    @State private var newCollectionName = ""
    @State private var newCollectionIsSmart = false
    @State private var smartMinDouban: Double = 8.0
    @State private var smartRequire4K: Bool = false
    @State private var smartRequireLocal: Bool = false
    @State private var inlineMagnetInput: String = ""
    @State private var hoveredSourceId: String?
    @State private var hoveredGridId: String?
    @State private var hoveredFilmstripId: String?
    @State private var selectedSeasonByMedia: [String: Int] = [:]
    @AppStorage("zreel.filmstripCollapsed") private var isFilmstripCollapsed: Bool = false

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let hPad: CGFloat = w < 980 ? 18 : 28

            ZStack(alignment: .top) {
                if state.libraryViewStyle == .lightTable, let media = state.selectedMedia {
                    CachedBackdropBannerView(media: media)
                        .frame(width: w, height: min(440, h * 0.65))
                        .clipped()
                }

                VStack(spacing: 0) {
                    filterActionBar(width: w, hPad: hPad)

                    switch state.libraryViewStyle {
                    case .lightTable:
                        if let media = state.selectedMedia {
                            heroFocusStage(media, width: w, height: h, hPad: hPad)
                        } else {
                            emptyStateView(width: w)
                        }
                    case .grid:
                        if state.filteredMediaItems.isEmpty {
                            emptyStateView(width: w)
                        } else {
                            gridView(hPad: hPad)
                        }
                    case .timeline:
                        if state.filteredMediaItems.isEmpty {
                            emptyStateView(width: w)
                        } else {
                            timelineView(hPad: hPad)
                        }
                    }

                    if !state.mediaItems.isEmpty && state.libraryViewStyle == .lightTable {
                        filmstripDock(compact: h < 720)
                    }
                }
            }
            .frame(width: w, height: h)
        }
        .focusable(!state.mediaItems.isEmpty)
        .focusEffectDisabled()
        .onKeyPress { press in
            handleFilmstripKeyPress(press)
        }
    }

    private func handleFilmstripKeyPress(_ press: KeyPress) -> KeyPress.Result {
        guard !state.filteredMediaItems.isEmpty, state.libraryViewStyle == .lightTable else {
            return .ignored
        }
        let items = state.filteredMediaItems
        let currentIdx = items.firstIndex(where: { $0.id == state.selectedMedia?.id }) ?? 0
        if press.key == .leftArrow {
            let prev = items[(currentIdx - 1 + items.count) % items.count]
            withAnimation(.easeOut(duration: 0.2)) {
                state.selectedMediaId = prev.id
            }
            return .handled
        } else if press.key == .rightArrow {
            let next = items[(currentIdx + 1) % items.count]
            withAnimation(.easeOut(duration: 0.2)) {
                state.selectedMediaId = next.id
            }
            return .handled
        } else if press.key == .return, let current = state.selectedMedia {
            state.play(media: current)
            return .handled
        }
        return .ignored
    }

    // MARK: - Responsive Filter & Action Bar

    private func filterActionBar(width: CGFloat, hPad: CGFloat) -> some View {
        let showExpandedTools = width >= 1180
        return HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(LibraryFilter.allCases) { filter in
                        let active = state.libraryFilter == filter && state.selectedCollectionId == nil
                        Button(filter == .needsReview && state.lowConfidenceCount > 0 ? "\(filter.rawValue) (\(state.lowConfidenceCount))" : filter.rawValue) {
                            state.selectedCollectionId = nil
                            state.libraryFilter = filter
                            if let first = state.filteredMediaItems.first {
                                state.selectedMediaId = first.id
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: active ? .semibold : .regular))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(active ? ZReelTheme.tungsten.opacity(0.18) : Color.white.opacity(0.04), in: Capsule())
                        .overlay(Capsule().stroke(active ? ZReelTheme.tungsten.opacity(0.42) : ZReelTheme.hairline, lineWidth: 1))
                        .foregroundStyle(active ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
                    }

                    // Collections Menu
                    Menu {
                        Button("全部影片") { state.selectedCollectionId = nil }
                        if !state.collections.isEmpty {
                            Divider()
                            ForEach(state.collections) { col in
                                let matchCount = col.isSmart
                                    ? state.mediaItems.filter { col.matches($0) }.count
                                    : col.mediaIds.count
                                Button("\(col.isSmart ? "⚡ " : "")\(col.name) (\(matchCount))") {
                                    state.selectedCollectionId = col.id
                                }
                            }
                        }
                        Divider()
                        Button("+ 新建片单 / 动态智能片单...") {
                            showingNewCollectionPopover = true
                        }
                    } label: {
                        let activeCol = state.collections.first { $0.id == state.selectedCollectionId }
                        Label(activeCol?.name ?? "片单", systemImage: activeCol?.isSmart == true ? "sparkles.rectangle.stack" : "rectangle.stack")
                            .font(.system(size: 11, weight: activeCol != nil ? .bold : .medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(activeCol != nil ? ZReelTheme.tungsten.opacity(0.18) : Color.white.opacity(0.04), in: Capsule())
                            .overlay(Capsule().stroke(activeCol != nil ? ZReelTheme.tungsten.opacity(0.42) : ZReelTheme.hairline, lineWidth: 1))
                            .foregroundStyle(activeCol != nil ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .popover(isPresented: $showingNewCollectionPopover) {
                        newCollectionPopoverContent
                    }

                    if let person = state.activeDirectorFilter {
                        Button {
                            state.activeDirectorFilter = nil
                        } label: {
                            HStack(spacing: 4) {
                                Text("影人：\(person)")
                                Image(systemName: "xmark.circle.fill")
                            }
                            .font(.system(size: 10.5, weight: .semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                            .background(ZReelTheme.doubanGreen.opacity(0.18), in: Capsule())
                            .foregroundStyle(ZReelTheme.doubanGreen)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 7) {
                // Inline Library Quick Search
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                        .foregroundStyle(ZReelTheme.textMuted)
                    TextField("搜片库...", text: $state.librarySearchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .frame(width: width >= 1120 ? 118 : 78)
                    if !state.librarySearchQuery.isEmpty {
                        Button {
                            state.librarySearchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(ZReelTheme.textMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZReelTheme.hairline, lineWidth: 1))

                // View Style Switcher (promoted from bottom dock so Grid/Timeline are 100% full-height)
                HStack(spacing: 2) {
                    ForEach(LibraryViewStyle.allCases, id: \.self) { style in
                        let active = state.libraryViewStyle == style
                        Button {
                            withAnimation(.easeOut(duration: 0.18)) {
                                state.libraryViewStyle = style
                            }
                        } label: {
                            Image(systemName: viewStyleSymbol(style))
                                .font(.system(size: 10.5, weight: active ? .bold : .medium))
                                .frame(width: 24, height: 22)
                                .background(active ? ZReelTheme.tungsten.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 5))
                                .foregroundStyle(active ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .help(style.rawValue)
                    }
                }
                .padding(2)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZReelTheme.hairline, lineWidth: 1))

                Menu {
                    ForEach(LibrarySortOrder.allCases) { order in
                        Button("\(state.librarySortOrder == order ? "✓ " : "")\(order.rawValue)") {
                            state.librarySortOrder = order
                        }
                    }
                } label: {
                    Label(state.librarySortOrder.rawValue, systemImage: "arrow.up.arrow.down")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZReelTheme.hairline, lineWidth: 1))
                        .foregroundStyle(ZReelTheme.textSecondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button {
                    state.showingAddMagnetSheet = true
                } label: {
                    Label("添加磁力", systemImage: "plus.circle.fill")
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(ZReelTheme.void)
                }
                .buttonStyle(.plain)
                .fixedSize()

                if showExpandedTools {
                    Button {
                        state.pickAndImportZipComics()
                    } label: {
                        HStack(spacing: 5) {
                            if state.isImportingComics {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "books.vertical.fill")
                            }
                            Text(state.isImportingComics ? "导入中..." : "导入漫画")
                        }
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZReelTheme.hairline, lineWidth: 1))
                        .foregroundStyle(ZReelTheme.textPrimary)
                    }
                    .buttonStyle(.plain)
                    .disabled(state.isImportingComics)
                    .fixedSize()
                    .help("批量导入 .zip / .cbz 漫画及包含 ZIP 漫画的文件夹 (⌘⇧I)")

                    Button {
                        state.pickAndScanLocalDirectory()
                    } label: {
                        Label("扫描目录", systemImage: "folder.badge.plus")
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZReelTheme.hairline, lineWidth: 1))
                            .foregroundStyle(ZReelTheme.textPrimary)
                    }
                    .buttonStyle(.plain)
                    .fixedSize()

                    Button {
                        Task { await state.syncIMDbOfflineDataset() }
                    } label: {
                        HStack(spacing: 5) {
                            if state.isSyncingIMDb {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            Text(state.isSyncingIMDb
                                 ? "同步 IMDb (\(state.imdbSyncProgressRows / 1000)k)"
                                 : (state.imdbOfflineCount > 0 ? "IMDb \(state.imdbOfflineCount / 1000)k" : "IMDb 离线库"))
                        }
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(ZReelTheme.doubanGreen.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZReelTheme.doubanGreen.opacity(0.35), lineWidth: 1))
                        .foregroundStyle(ZReelTheme.doubanGreen)
                    }
                    .buttonStyle(.plain)
                    .disabled(state.isSyncingIMDb)
                    .fixedSize()
                }

                Menu {
                    Button("批量导入 ZIP 漫画 / 文件夹...") { state.pickAndImportZipComics() }
                    Button("扫描本地电影/剧集文件夹...") { state.pickAndScanLocalDirectory() }
                    Button("扫描 115 云盘目录全部入库...") { state.showingCloud115Sheet = true }
                    if !state.watchedCloud115Folders.isEmpty {
                        Button("增量刷新已监听的 \(state.watchedCloud115Folders.count) 个 115 目录") {
                            Task { await state.refreshAllWatchedCloud115Folders() }
                        }
                    }
                    Button("按 115 文件夹名统一片名与合集") {
                        Task { await state.unifyLibraryUsing115Folders() }
                    }
                    Button("一键补全缺失封面与评分（豆瓣+IMDb）") {
                        Task { await state.backfillMissingMetadataForLibrary() }
                    }
                    Button("一键整理片库（清广告 / 修剧名 / 合重片）") {
                        _ = state.deduplicateAndCleanLibrary(removeSmallAds: true, silent: false)
                    }
                    Divider()
                    Button("导入豆瓣 / IMDb CSV 片单...") { state.pickAndImportRatingsCSV() }
                    Button(state.imdbOfflineCount > 0 ? "更新 IMDb 离线评分库（当前 \(state.imdbOfflineCount / 1000)k）" : "同步 IMDb 离线评分库...") {
                        Task { await state.syncIMDbOfflineDataset() }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 12.5))
                        .frame(width: 26, height: 24)
                        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZReelTheme.hairline, lineWidth: 1))
                        .foregroundStyle(ZReelTheme.textSecondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("导入与片库工具")
            }
            .fixedSize()
        }
        .padding(.horizontal, hPad)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var newCollectionPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(newCollectionIsSmart ? "新建动态智能片单" : "新建自定义片单")
                .font(.caption.bold())
                .foregroundStyle(ZReelTheme.tungsten)
            TextField("如：豆瓣 8.5+ 4K 珍藏", text: $newCollectionName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 240)
            Toggle("启用动态智能规则（自动收录符合条件影片）", isOn: $newCollectionIsSmart)
                .toggleStyle(.switch)
                .font(.caption)
            if newCollectionIsSmart {
                HStack {
                    Text("豆瓣 ≥ \(String(format: "%.1f", smartMinDouban))")
                        .font(.caption2.monospaced())
                        .frame(width: 76, alignment: .leading)
                    Slider(value: $smartMinDouban, in: 0...9.5, step: 0.5)
                        .tint(ZReelTheme.tungsten)
                }
                Toggle("仅限 2160p (4K) 片源", isOn: $smartRequire4K)
                    .font(.caption2)
                Toggle("仅限已存本地硬盘片源", isOn: $smartRequireLocal)
                    .font(.caption2)
            }
            HStack {
                Spacer()
                Button("创建") {
                    if newCollectionIsSmart {
                        let rule = SmartCollectionRule(
                            minDoubanScore: smartMinDouban > 0 ? smartMinDouban : nil,
                            resolution: smartRequire4K ? "2160p" : nil,
                            sourceType: smartRequireLocal ? .localFile : nil
                        )
                        state.createSmartCollection(name: newCollectionName, rule: rule)
                    } else {
                        state.createCollection(name: newCollectionName)
                    }
                    newCollectionName = ""
                    showingNewCollectionPopover = false
                }
                .buttonStyle(.borderedProminent)
                .tint(ZReelTheme.tungsten)
                .foregroundStyle(ZReelTheme.void)
            }
        }
        .padding(12)
        .background(ZReelTheme.surface)
    }

    // MARK: - Editorial Darkroom Empty State

    private func emptyStateView(width: CGFloat) -> some View {
        let cardWidth = min(620, max(360, width - 48))
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 18) {
                if state.mediaItems.isEmpty {
                    VStack(spacing: 18) {
                        ZStack {
                            Circle()
                                .fill(ZReelTheme.tungsten.opacity(0.12))
                                .frame(width: 68, height: 68)
                            Image(systemName: "film.stack")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(ZReelTheme.tungsten)
                        }

                        VStack(spacing: 6) {
                            Text("私人胶片暗房已就绪")
                                .font(.system(size: 24, weight: .bold, design: .serif))
                                .foregroundStyle(ZReelTheme.textPrimary)
                            Text("粘贴磁力链接或 40 位 InfoHash，ZReel 自动清洗片名、直连 IMDb 补全海报/演职员/评分并归档入库")
                                .font(.system(size: 12.5))
                                .foregroundStyle(ZReelTheme.textSecondary)
                                .multilineTextAlignment(.center)
                        }

                        // 3-step pipeline strip
                        HStack(spacing: 10) {
                            workflowPill("01", "粘贴磁力 / 种子")
                            Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(ZReelTheme.textMuted)
                            workflowPill("02", "自动匹配 IMDb")
                            Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(ZReelTheme.textMuted)
                            workflowPill("03", "入库 / 边下边播")
                        }

                        HStack(spacing: 8) {
                            TextField("粘贴 magnet:?xt=urn:btih:... 或 40 位 InfoHash", text: $inlineMagnetInput)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(ZReelTheme.textPrimary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(ZReelTheme.void, in: RoundedRectangle(cornerRadius: 9))
                                .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
                                .onSubmit {
                                    let raw = inlineMagnetInput
                                    inlineMagnetInput = ""
                                    Task { await state.ingestMagnetToLibrary(raw, autoPlay: false) }
                                }

                            Button {
                                let raw = inlineMagnetInput
                                inlineMagnetInput = ""
                                Task { await state.ingestMagnetToLibrary(raw, autoPlay: false) }
                            } label: {
                                HStack(spacing: 5) {
                                    if state.isIngestingMagnet {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "sparkles")
                                    }
                                    Text(state.isIngestingMagnet ? "匹配中..." : "匹配 IMDb 入库")
                                }
                                .font(.system(size: 12.5, weight: .bold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 9))
                                .foregroundStyle(ZReelTheme.void)
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                            .disabled(inlineMagnetInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || state.isIngestingMagnet)
                        }

                        if state.isIngestingMagnet && !state.ingestStatusMessage.isEmpty {
                            Text(state.ingestStatusMessage)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(ZReelTheme.tungsten)
                        }

                        FlowLayout(spacing: 8, rowSpacing: 8) {
                            quickEmptyAction("粘贴剪贴板磁力", icon: "doc.on.clipboard") {
                                if let raw = NSPasteboard.general.string(forType: .string) {
                                    inlineMagnetInput = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                                }
                            }
                            quickEmptyAction("打开高级磁力弹窗", icon: "plus.circle") {
                                state.showingAddMagnetSheet = true
                            }
                            quickEmptyAction("通过 115 链接播放", icon: "icloud.and.arrow.down") {
                                state.showingCloud115Sheet = true
                            }
                            quickEmptyAction("扫描本地电影文件夹", icon: "folder.badge.plus") {
                                state.pickAndScanLocalDirectory()
                            }
                            quickEmptyAction("批量导入 ZIP 漫画 / 文件夹", icon: "books.vertical") {
                                state.pickAndImportZipComics()
                            }
                            quickEmptyAction("前往磁力猎手浏览器", icon: "safari") {
                                state.activeSpace = .browser
                            }
                        }
                    }
                    .padding(28)
                    .frame(width: cardWidth)
                    .background(ZReelTheme.surface.opacity(0.82), in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
                } else {
                    Image(systemName: "film.stack")
                        .font(.system(size: 38))
                        .foregroundStyle(ZReelTheme.textMuted)
                    Text("当前筛选条件下暂无影片")
                        .font(.headline)
                        .foregroundStyle(ZReelTheme.textSecondary)
                    Button("查看全部藏片") {
                        state.selectedCollectionId = nil
                        state.activeDirectorFilter = nil
                        state.libraryFilter = .all
                    }
                    .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 420)
            .padding(.vertical, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func workflowPill(_ num: String, _ text: String) -> some View {
        HStack(spacing: 5) {
            Text(num)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(ZReelTheme.tungsten)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ZReelTheme.textSecondary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.04), in: Capsule())
        .overlay(Capsule().stroke(ZReelTheme.hairline, lineWidth: 1))
    }

    private func quickEmptyAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(ZReelTheme.textSecondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 6.5)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(ZReelTheme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Fully Responsive Hero Focus Stage

    private func heroFocusStage(_ media: MediaItem, width: CGFloat, height: CGFloat, hPad: CGFloat) -> some View {
        let isWide = width >= 1080
        let posterW = min(186, max(128, width * (isWide ? 0.145 : 0.18)))
        let posterH = posterW * 1.48
        let rackWidth = min(380, max(280, width * 0.29))

        return ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                if isWide {
                    HStack(alignment: .top, spacing: 24) {
                        posterCard(media, width: posterW, height: posterH)
                        editorialDetailsColumn(media, titleSize: width >= 1260 ? 34 : 28)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        sourceCartridgeRack(media, maxListHeight: max(200, height * 0.34))
                            .frame(width: rackWidth)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(alignment: .top, spacing: 18) {
                            posterCard(media, width: posterW, height: posterH)
                            editorialDetailsColumn(media, titleSize: 26)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        sourceCartridgeRack(media, maxListHeight: 220)
                            .frame(maxWidth: .infinity)
                    }
                }

                let unexpanded115Count: Int = {
                    guard media.mediaType == .tv else { return 0 }
                    let c115 = media.sources.filter { $0.sourceType == .cloud115 }.count
                    return (c115 > 1 && media.episodes.count < c115) ? c115 : 0
                }()

                if unexpanded115Count > 0 {
                    unexpanded115EpisodesBanner(media, sourceCount: unexpanded115Count)
                }

                if !media.episodes.isEmpty {
                    tvSeasonsAndEpisodesSection(media)
                }
            }
            .padding(.horizontal, hPad)
            .padding(.vertical, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func editorialDetailsColumn(_ media: MediaItem, titleSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            FlowLayout(spacing: 6, rowSpacing: 6) {
                badge("已入库 · \(media.sources.count) 源", color: ZReelTheme.doubanGreen)
                if media.mediaType == .comic {
                    badge("ZIP 漫画 · \(media.pageCount) 页", color: ZReelTheme.tungsten, mono: true)
                    if !media.seriesName.isEmpty {
                        badge("目录：\(media.seriesName)", color: ZReelTheme.doubanGreen)
                    }
                }
                if !media.episodes.isEmpty {
                    let seasons = Set(media.episodes.map(\.seasonNumber)).count
                    badge("剧集 · 共 \(seasons) 季 \(media.episodes.count) 集", color: .cyan, mono: true)
                }
                if let first = media.sources.first {
                    badge("\(first.resolution) \(first.dynamicRange)", color: ZReelTheme.dolbySilver, mono: true)
                    badge(first.audioCodec, color: ZReelTheme.dolbySilver, mono: true)
                }
                if media.activity.watchStatus != .none {
                    badge(media.activity.watchStatus.displayName, color: ZReelTheme.tungsten)
                }
                if media.needsManualReview {
                    Button {
                        state.rematchTargetMedia = media
                    } label: {
                        badge("待确认 \(media.matchConfidence)% · 点此纠偏", color: .orange)
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(media.title)
                .font(.system(size: titleSize, weight: .bold, design: .serif))
                .foregroundStyle(ZReelTheme.textPrimary)
                .lineLimit(2)

            FlowLayout(spacing: 6, rowSpacing: 4) {
                Text("\(media.originalTitle)\(media.originalTitle.isEmpty ? "" : " · ")\(media.releaseYear) · \(media.runtimeMinutes) MIN")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(ZReelTheme.textSecondary)
                if !media.director.isEmpty {
                    Button("· 导演 \(media.director)") {
                        state.activeDirectorFilter = (state.activeDirectorFilter == media.director) ? nil : media.director
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(ZReelTheme.tungsten)
                    .help("点击筛选该导演的全部藏片")
                }
            }

            if !media.cast.isEmpty {
                FlowLayout(spacing: 6, rowSpacing: 5) {
                    Text("主演")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ZReelTheme.textMuted)
                        .padding(.vertical, 2)
                    ForEach(media.cast.prefix(5), id: \.self) { actor in
                        let selected = state.activeDirectorFilter == actor
                        Button(actor) {
                            state.activeDirectorFilter = selected ? nil : actor
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(selected ? ZReelTheme.tungsten.opacity(0.22) : Color.white.opacity(0.05), in: Capsule())
                        .foregroundStyle(selected ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
                        .help("点击反查「\(actor)」参演的全部片库藏片")
                    }
                }
            }

            triRatingTicket(media)

            if !media.overview.isEmpty {
                Text(media.overview)
                    .font(.system(size: 12.5))
                    .lineSpacing(4)
                    .foregroundStyle(ZReelTheme.textSecondary)
                    .lineLimit(3)
                    .frame(maxWidth: 560, alignment: .leading)
            }

            FlowLayout(spacing: 8, rowSpacing: 8) {
                let bestSrc = state.preferredSource(for: media)
                let prefer115 = bestSrc?.sourceType == .cloud115
                let resumeEp = resolveResumeEpisode(for: media)
                Button {
                    if media.mediaType == .comic {
                        state.openComic(media)
                    } else if let ep = resumeEp {
                        state.activePlayingMedia = media
                        state.activeEpisodeList = media.episodes
                        state.playEpisode(ep)
                    } else {
                        state.play(media: media)
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: media.mediaType == .comic ? "book.pages.fill" : (prefer115 ? "icloud.and.arrow.down.fill" : "play.fill"))
                        if media.mediaType == .comic {
                            let savedPage = Int(media.activity.progressSeconds)
                            Text(savedPage > 0 ? "继续阅读 第 \(savedPage + 1) 页" : "立即阅读 (\(media.pageCount) 页)")
                        } else if let ep = resumeEp {
                            Text("继续观看 \(ep.codeLabel)")
                        } else if let progress = media.activity.formattedProgress {
                            Text(prefer115 ? "115 继续播放 \(progress)" : "继续播放 \(progress)")
                        } else if let firstEp = media.episodes.first {
                            Text(prefer115 ? "115 放映 \(firstEp.codeLabel)" : "放映 \(firstEp.codeLabel)")
                        } else {
                            Text(prefer115 ? "115 高速放映" : "立即放映")
                        }
                    }
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(ZReelTheme.void)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8.5)
                    .background(prefer115 ? Color.cyan : ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
                .help(prefer115 ? "优先使用 115 网盘高速云端片流播放" : "按最优片源优先级开始放映（本地 > 115 云端 > HLS > 磁力 P2P）")

                if let magnetSrc = media.sources.first(where: { $0.sourceType == .magnet }) {
                    Button {
                        Task { await state.syncMagnetTo115(magnetURI: magnetSrc.uri, media: media) }
                    } label: {
                        HStack(spacing: 5) {
                            if state.isSyncingTo115 {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "icloud.and.arrow.up")
                            }
                            Text(state.isSyncingTo115 ? "同步中..." : "同步到 115")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.cyan)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(Color.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.cyan.opacity(0.45), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(state.isSyncingTo115)
                    .help("将磁力同步到 115 网盘云离线，秒传后自动挂载 115 高速片源")
                }

                Button {
                    state.toggleFavorite(for: media)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: media.activity.isFavorite ? "star.fill" : "star")
                        Text(media.activity.isFavorite ? "已收藏" : "收藏")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(media.activity.isFavorite ? ZReelTheme.tungsten : ZReelTheme.textPrimary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(media.activity.isFavorite ? ZReelTheme.tungsten.opacity(0.16) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(media.activity.isFavorite ? ZReelTheme.tungsten.opacity(0.5) : ZReelTheme.hairlineHi, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    state.editingNotesMedia = media
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: media.activity.notes.isEmpty ? "square.and.pencil" : "text.quote")
                        Text(media.activity.notes.isEmpty ? "写笔记" : "影评")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(media.activity.notes.isEmpty ? ZReelTheme.textPrimary : ZReelTheme.tungsten)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Menu {
                    if state.collections.filter({ !$0.isSmart }).isEmpty {
                        Button("先新建片单...") { showingNewCollectionPopover = true }
                    } else {
                        ForEach(state.collections.filter { !$0.isSmart }) { col in
                            let included = col.mediaIds.contains(media.id)
                            Button("\(included ? "✓ " : "")\(col.name)") {
                                state.toggleMedia(media, inCollection: col)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "rectangle.stack.badge.plus")
                        Text("加入片单")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ZReelTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Menu {
                    ForEach([WatchStatus.wanted, .watching, .watched, .none], id: \.self) { status in
                        Button(status.displayName) {
                            state.setWatchStatus(status, for: media)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bookmark")
                        Text(media.activity.watchStatus == .none ? "标记状态" : media.activity.watchStatus.displayName)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ZReelTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button {
                    state.rematchTargetMedia = media
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "pencil.and.sparkles")
                        Text("改名 / 匹配")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ZReelTheme.tungsten)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(ZReelTheme.tungsten.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZReelTheme.tungsten.opacity(0.4), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("修改影片名称并立即按新片名重新匹配豆瓣/IMDb 封面与评分")

                Menu {
                    Button("修改片名并重新匹配（豆瓣 + IMDb）...") {
                        state.rematchTargetMedia = media
                    }
                    if media.mediaType == .tv && media.sources.contains(where: { $0.sourceType == .cloud115 }) {
                        Button("按 115 目录展开/刷新分季选集") {
                            Task { await state.expandCloud115SourcesToEpisodes(for: media) }
                        }
                    }
                    Button("IMDb + 豆瓣自动补全信息与海报") {
                        Task { await state.enrichWithIMDb(for: media) }
                    }
                    Button("TMDB 刮削中文元数据与高清海报") {
                        Task { await state.scrapeTMDB(for: media) }
                    }
                    Button("OMDb 同步烂番茄 & Metascore") {
                        Task { await state.syncOMDbRatings(for: media) }
                    }
                    Button("豆瓣公开通道匹配 ID") {
                        Task { await state.syncDoubanPublic(for: media) }
                    }
                    Divider()
                    Button("导出 Kodi / Jellyfin .nfo 文件...") {
                        state.exportNFO(for: media)
                    }
                    Divider()
                    Button("从内容库移除该影片", role: .destructive) {
                        state.deleteMediaItem(media)
                    }
                } label: {
                    HStack(spacing: 5) {
                        if state.isScrapingTMDB {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text("评分与纠偏")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ZReelTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(.top, 4)
        }
    }

    // MARK: - Unexpanded 115 Flat-Source TV Helper Banner

    private func unexpanded115EpisodesBanner(_ media: MediaItem, sourceCount: Int) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 16))
                .foregroundStyle(.cyan)
                .frame(width: 34, height: 34)
                .background(Color.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 2) {
                Text("检测到 \(sourceCount) 个 115 分集片源尚未展开为分季选集")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(ZReelTheme.textPrimary)
                Text("点击右侧按钮，自动按 115 目录与文件名（SE01.01 / S01E01 / 第01集）解析出完整分季选集并精简片源列表")
                    .font(.system(size: 11))
                    .foregroundStyle(ZReelTheme.textSecondary)
            }

            Spacer(minLength: 8)

            Button {
                Task { await state.expandCloud115SourcesToEpisodes(for: media) }
            } label: {
                HStack(spacing: 5) {
                    if state.isScanning115Folder {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "wand.and.stars")
                    }
                    Text(state.isScanning115Folder ? "正在展开..." : "一键展开分季选集")
                }
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(ZReelTheme.void)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.cyan, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .disabled(state.isScanning115Folder)
        }
        .padding(12)
        .background(Color.cyan.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.cyan.opacity(0.35), lineWidth: 1))
    }

    // MARK: - Multi-Season TV Series Browser (Series -> Season Tabs -> Episodes Grid)

    private func tvSeasonsAndEpisodesSection(_ media: MediaItem) -> some View {
        let grouped = EpisodeOrderingService.groupBySeason(media.episodes)
        let activeSeason = selectedSeasonByMedia[media.id]
            ?? (state.activePlayingMedia?.id == media.id ? state.activeEpisode?.seasonNumber : nil)
            ?? grouped.first?.season
            ?? 1
        let activeEpisodes = grouped.first(where: { $0.season == activeSeason })?.episodes
            ?? grouped.first?.episodes
            ?? []

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Label("分季选集 · 共 \(grouped.count) 季 \(media.episodes.count) 集", systemImage: "tv.fill")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(ZReelTheme.tungsten)

                Spacer()

                if let firstEp = activeEpisodes.first {
                    Button {
                        state.activePlayingMedia = media
                        state.activeEpisodeList = media.episodes
                        state.playEpisode(firstEp)
                    } label: {
                        Label("从第 \(activeSeason) 季第 \(firstEp.episodeNumber) 集开始放映", systemImage: "play.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(ZReelTheme.void)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(ZReelTheme.tungsten, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            // Season selector tabs
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(grouped, id: \.season) { group in
                        let isSelected = group.season == activeSeason
                        Button {
                            withAnimation(.easeOut(duration: 0.16)) {
                                selectedSeasonByMedia[media.id] = group.season
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text("第 \(group.season) 季")
                                    .font(.system(size: 12, weight: isSelected ? .bold : .medium))
                                Text("\(group.episodes.count) 集")
                                    .font(.system(size: 10, design: .monospaced))
                                    .opacity(0.8)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(isSelected ? ZReelTheme.tungsten.opacity(0.22) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(isSelected ? ZReelTheme.tungsten.opacity(0.6) : ZReelTheme.hairline, lineWidth: 1))
                            .foregroundStyle(isSelected ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Episodes grid for the chosen season
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 220, maximum: 300), spacing: 10)],
                spacing: 10
            ) {
                ForEach(activeEpisodes) { ep in
                    let isPlayingThis = state.activePlayingMedia?.id == media.id && state.activeEpisode?.id == ep.id
                    let is115 = ep.sourceType == .cloud115
                    let badgeAccent: Color = isPlayingThis ? ZReelTheme.tungsten : (is115 ? .cyan : ZReelTheme.doubanGreen)
                    Button {
                        state.activePlayingMedia = media
                        state.activeEpisodeList = media.episodes
                        state.playEpisode(ep)
                    } label: {
                        HStack(spacing: 10) {
                            Text(String(format: "E%02d", ep.episodeNumber))
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .frame(width: 40, height: 34)
                                .background(badgeAccent.opacity(isPlayingThis ? 0.28 : 0.14), in: RoundedRectangle(cornerRadius: 7))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(badgeAccent.opacity(0.45), lineWidth: 1))
                                .foregroundStyle(badgeAccent)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(ep.title)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(ZReelTheme.textPrimary)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Text(ep.codeLabel)
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(ZReelTheme.textMuted)
                                    Text(episodeSourceLabel(ep.sourceType))
                                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(badgeAccent)
                                    if ep.fileSize > 0 {
                                        Text(ByteCountFormatter.string(fromByteCount: ep.fileSize, countStyle: .file))
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundStyle(ZReelTheme.textMuted)
                                    }
                                }
                            }
                            Spacer(minLength: 4)
                            Image(systemName: isPlayingThis ? "waveform" : "play.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(badgeAccent)
                        }
                        .padding(9)
                        .background(isPlayingThis ? ZReelTheme.tungsten.opacity(0.14) : ZReelTheme.cartridge.opacity(0.92), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(isPlayingThis ? ZReelTheme.tungsten.opacity(0.6) : ZReelTheme.hairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("播放 \(media.title) \(ep.codeLabel)")
                }
            }
        }
        .padding(14)
        .background(ZReelTheme.surface.opacity(0.86), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
    }

    private func episodeSourceLabel(_ type: SourceType) -> String {
        switch type {
        case .cloud115: return "115 云端"
        case .localFile: return "本地"
        case .hlsStream: return "HLS"
        case .torrent: return "种子"
        case .magnet: return "磁力"
        case .zipComic: return "ZIP 漫画"
        }
    }

    private func sourceCartridgeRack(_ media: MediaItem, maxListHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("片源卡带仓 · \(media.sources.count) 源")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(ZReelTheme.textMuted)
                Spacer()
                Text(state.engineConnected ? "librqbit 在线" : "本地直读")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(ZReelTheme.doubanGreen)
            }

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(media.sources) { source in
                        sourceCartridge(media: media, source: source)
                    }
                }
            }
            .frame(maxHeight: maxListHeight)
        }
    }

    private func posterCard(_ media: MediaItem, width: CGFloat, height: CGFloat) -> some View {
        CachedPosterView(media: media, width: width, height: height, cornerRadius: 11)
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
            .shadow(color: Color(hex: media.accentHex).opacity(0.28), radius: 22, y: 10)
    }

    private func triRatingTicket(_ media: MediaItem) -> some View {
        FlowLayout(spacing: 8, rowSpacing: 6) {
            if let imdb = media.imdbRating {
                HStack(spacing: 6) {
                    Text("IMDb")
                        .font(.system(size: 10, weight: .black))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 3))
                        .foregroundStyle(ZReelTheme.void)
                    Text(String(format: "%.1f", imdb.score))
                        .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                    if imdb.voteCount > 0 {
                        Text(imdb.formattedVotes)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(ZReelTheme.textMuted)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(ZReelTheme.cartridge.opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
            }

            if let douban = media.doubanRating {
                HStack(spacing: 6) {
                    Text("豆瓣")
                        .font(.system(size: 10, weight: .black))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(ZReelTheme.doubanGreen, in: RoundedRectangle(cornerRadius: 3))
                        .foregroundStyle(ZReelTheme.void)
                    Text(String(format: "%.1f", douban.score))
                        .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                    if douban.voteCount > 0 {
                        Text(douban.formattedVotes)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(ZReelTheme.textMuted)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(ZReelTheme.cartridge.opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
            }

            if let rt = media.rottenTomatoesRating {
                HStack(spacing: 5) {
                    Text("RT")
                        .font(.system(size: 9.5, weight: .black))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Color.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 3))
                        .foregroundStyle(.white)
                    Text("\(Int(rt.score))%")
                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(ZReelTheme.cartridge.opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
            }

            if let meta = media.metacriticRating {
                HStack(spacing: 5) {
                    Text("MC")
                        .font(.system(size: 9.5, weight: .black))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.78), in: RoundedRectangle(cornerRadius: 3))
                        .foregroundStyle(.white)
                    Text("\(Int(meta.score))")
                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(ZReelTheme.cartridge.opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
            }

            HStack(spacing: 4) {
                Text("我的")
                    .font(.system(size: 10.5))
                    .foregroundStyle(ZReelTheme.textSecondary)
                ForEach(1...5, id: \.self) { star in
                    Button {
                        state.setRating(star, for: media)
                    } label: {
                        Image(systemName: star <= media.activity.userRating ? "star.fill" : "star")
                            .font(.system(size: 11))
                            .foregroundStyle(star <= media.activity.userRating ? ZReelTheme.tungsten : ZReelTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(ZReelTheme.cartridge.opacity(0.9), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
        }
    }

    private func sourceCartridge(media: MediaItem, source: MediaSource) -> some View {
        let isLocal = source.sourceType == .localFile || source.sourceType == .zipComic
        let isZipComic = source.sourceType == .zipComic
        let isCloud115 = source.sourceType == .cloud115
        let isHLS = source.sourceType == .hlsStream
        let localExists = isLocal ? (state.sourceAvailabilityMap[source.uri] ?? source.isAvailable) : true
        let badgeColor: Color = (isCloud115 || isHLS)
            ? .cyan
            : (isLocal ? (localExists ? ZReelTheme.doubanGreen : Color.orange) : ZReelTheme.tungsten)
        let iconName = isZipComic
            ? "doc.zipper"
            : (isCloud115 ? "icloud.fill" : (isHLS ? "play.tv.fill" : (isLocal ? "internaldrive.fill" : "dot.radiowaves.left.and.right")))
        let statusTag = isZipComic
            ? "● 本地 ZIP"
            : (isCloud115 ? "● 115 云端" : (isHLS ? "● HLS 点播" : (isLocal ? (localExists ? "● 就绪" : "● 离线") : "● 磁力流")))
        let playLabel = isZipComic ? "阅读" : (isCloud115 ? "▶ 115 播" : (isHLS ? "▶ HLS 播" : (isLocal ? "▶ 播放" : "▶ 秒播")))
        let isHovered = hoveredSourceId == source.id

        return HStack(spacing: 6) {
            Button {
                state.play(media: media, source: source)
            } label: {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(badgeColor.opacity(0.14))
                        .frame(width: 34, height: 34)
                        .overlay(
                            Image(systemName: iconName)
                                .font(.system(size: 14))
                                .foregroundStyle(badgeColor)
                        )
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(badgeColor.opacity(0.3), lineWidth: 1))

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(source.displayName)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(ZReelTheme.textPrimary)
                                .lineLimit(1)
                            Text(statusTag)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(badgeColor)
                        }
                        Text(source.technicalSummary)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(ZReelTheme.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Text(playLabel)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(isHovered ? ZReelTheme.void : badgeColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(isHovered ? badgeColor : badgeColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(badgeColor.opacity(0.45), lineWidth: 1))
                }
            }
            .buttonStyle(.plain)

            if source.sourceType == .magnet {
                Button {
                    Task { await state.syncMagnetTo115(magnetURI: source.uri, media: media) }
                } label: {
                    Image(systemName: "icloud.and.arrow.up")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.cyan)
                        .frame(width: 28, height: 28)
                        .background(Color.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.cyan.opacity(0.35), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(state.isSyncingTo115)
                .help("同步此磁力至 115 网盘离线下载")
            }
        }
        .padding(10)
        .background(isHovered ? ZReelTheme.cartridge : ZReelTheme.cartridge.opacity(0.84), in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(isHovered ? badgeColor.opacity(0.48) : ZReelTheme.hairline, lineWidth: 1))
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.14)) {
                hoveredSourceId = inside ? source.id : nil
            }
        }
        .contextMenu {
            Button("复制片源地址") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(source.uri, forType: .string)
                state.showToast("已复制片源地址")
            }
            if isLocal && localExists {
                Button("在 Finder 中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: source.uri)])
                }
            }
        }
    }

    // MARK: - Responsive Grid & Timeline Views

    private func gridView(hPad: CGFloat) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 152, maximum: 192), spacing: 18)], spacing: 20) {
                ForEach(state.filteredMediaItems) { item in
                    let hovered = hoveredGridId == item.id
                    Button {
                        state.selectedMediaId = item.id
                        state.libraryViewStyle = .lightTable
                    } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            ZStack(alignment: .topTrailing) {
                                CachedPosterView(media: item, width: 156, height: 226, cornerRadius: 10)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10)
                                            .stroke(
                                                hovered || item.id == state.selectedMedia?.id ? ZReelTheme.tungsten : ZReelTheme.hairline,
                                                lineWidth: hovered ? 1.6 : 1.1
                                            )
                                    )
                                if !item.episodes.isEmpty {
                                    let seasons = Set(item.episodes.map(\.seasonNumber)).count
                                    Text("\(seasons)季·\(item.episodes.count)集")
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(ZReelTheme.void.opacity(0.86), in: Capsule())
                                        .overlay(Capsule().stroke(Color.cyan.opacity(0.6), lineWidth: 1))
                                        .foregroundStyle(Color.cyan)
                                        .padding(6)
                                }
                            }
                            .scaleEffect(hovered ? 1.02 : 1.0)
                            .shadow(color: hovered ? Color(hex: item.accentHex).opacity(0.35) : .clear, radius: 14, y: 6)
                            Text(item.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(ZReelTheme.textPrimary)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text(String(item.releaseYear))
                                    .foregroundStyle(ZReelTheme.textMuted)
                                if let imdb = item.imdbRating {
                                    Text("IMDb \(String(format: "%.1f", imdb.score))")
                                        .foregroundStyle(ZReelTheme.tungsten)
                                }
                                if let db = item.doubanRating {
                                    Text("豆 \(String(format: "%.1f", db.score))")
                                        .foregroundStyle(ZReelTheme.doubanGreen)
                                }
                            }
                            .font(.system(size: 10, design: .monospaced))
                        }
                        .frame(width: 156, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .onHover { inside in
                        withAnimation(.easeOut(duration: 0.16)) {
                            hoveredGridId = inside ? item.id : nil
                        }
                    }
                    .contextMenu {
                        mediaQuickContextMenu(for: item)
                    }
                }
            }
            .padding(.horizontal, hPad)
            .padding(.vertical, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func timelineView(hPad: CGFloat) -> some View {
        let grouped = Dictionary(grouping: state.filteredMediaItems, by: \.releaseYear)
        let years = grouped.keys.sorted(by: >)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(years, id: \.self) { year in
                    HStack(alignment: .top, spacing: 18) {
                        Text(String(year))
                            .font(.system(size: 20, weight: .bold, design: .monospaced))
                            .foregroundStyle(ZReelTheme.tungsten)
                            .frame(width: 66, alignment: .leading)

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12)], spacing: 12) {
                            ForEach(grouped[year] ?? []) { item in
                                Button {
                                    state.selectedMediaId = item.id
                                    state.libraryViewStyle = .lightTable
                                } label: {
                                    HStack(spacing: 12) {
                                        CachedPosterView(media: item, width: 44, height: 62, cornerRadius: 6, showEditorialFallback: false)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.title)
                                                .font(.system(size: 13.5, weight: .semibold))
                                                .foregroundStyle(ZReelTheme.textPrimary)
                                                .lineLimit(1)
                                            Text("\(item.originalTitle)\(item.originalTitle.isEmpty ? "" : " · ")\(item.sources.count) 源")
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(ZReelTheme.textSecondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(10)
                                    .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 10))
                                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairline, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    mediaQuickContextMenu(for: item)
                                }
                            }
                        }
                    }
                    Divider().overlay(ZReelTheme.hairline)
                }
            }
            .padding(.horizontal, hPad)
            .padding(.vertical, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Style A: Full-Bleed Compact 35mm Poster Filmstrip Dock (Collapsible)

    private func viewStyleSymbol(_ style: LibraryViewStyle) -> String {
        switch style {
        case .lightTable: return "film.stack"
        case .grid: return "square.grid.2x2"
        case .timeline: return "calendar.day.timeline.left"
        }
    }

    private func resolveResumeEpisode(for media: MediaItem) -> Episode? {
        guard !media.episodes.isEmpty else { return nil }
        if let hist = state.watchHistory.first(where: { $0.mediaId == media.id }),
           let code = hist.episodeCode,
           let matched = media.episodes.first(where: { $0.codeLabel == code }) {
            return matched
        }
        return nil
    }

    private func filmstripDock(compact: Bool) -> some View {
        let frameW: CGFloat = compact ? 60 : 68
        let frameH: CGFloat = compact ? 84 : 98

        return VStack(spacing: 0) {
            // Ultra-slim header rail (edge-to-edge)
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(ZReelTheme.tungsten)
                        .frame(width: 5, height: 5)
                    Text("35MM 胶片带 · \(state.filteredMediaItems.count) / \(state.mediaItems.count) 部")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(ZReelTheme.textSecondary)
                }

                if state.filteredMediaItems.count > 1 && !isFilmstripCollapsed {
                    Text("← → 切胶片 · ↵ 放映")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(ZReelTheme.textMuted)
                }

                Spacer()

                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        isFilmstripCollapsed.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isFilmstripCollapsed ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                        Text(isFilmstripCollapsed ? "展开胶片带" : "收起")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.06), in: Capsule())
                    .foregroundStyle(ZReelTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .help(isFilmstripCollapsed ? "展开底部 35mm 胶片导览带" : "收起胶片带，留出更大空间浏览详情与分季剧集")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .background(ZReelTheme.void.opacity(0.92))
            .overlay(alignment: .top) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }

            if !isFilmstripCollapsed {
                VStack(spacing: 4) {
                    SprocketStrip()
                        .padding(.horizontal, 10)

                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 8) {
                                ForEach(state.filteredMediaItems) { item in
                                    let selected = item.id == state.selectedMedia?.id
                                    let hovered = hoveredFilmstripId == item.id
                                    let seasons = Set(item.episodes.map(\.seasonNumber)).count

                                    Button {
                                        withAnimation(.easeOut(duration: 0.18)) {
                                            state.selectedMediaId = item.id
                                        }
                                    } label: {
                                        ZStack(alignment: .bottomLeading) {
                                            CachedPosterView(
                                                media: item,
                                                width: frameW,
                                                height: frameH,
                                                cornerRadius: 6,
                                                showEditorialFallback: false
                                            )

                                            // Bottom legibility gradient scrim
                                            LinearGradient(
                                                stops: [
                                                    .init(color: .clear, location: 0.0),
                                                    .init(color: .black.opacity(0.25), location: 0.45),
                                                    .init(color: .black.opacity(0.88), location: 1.0)
                                                ],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            )
                                            .clipShape(RoundedRectangle(cornerRadius: 6))

                                            // Top-right micro rating or season badge
                                            VStack {
                                                HStack {
                                                    Spacer()
                                                    if !item.episodes.isEmpty {
                                                        Text("\(seasons)季")
                                                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                                            .padding(.horizontal, 4)
                                                            .padding(.vertical, 1.5)
                                                            .background(ZReelTheme.void.opacity(0.82), in: RoundedRectangle(cornerRadius: 3))
                                                            .foregroundStyle(Color.cyan)
                                                    } else if let score = item.imdbRating?.score ?? item.doubanRating?.score {
                                                        Text(String(format: "%.1f", score))
                                                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                                            .padding(.horizontal, 4)
                                                            .padding(.vertical, 1.5)
                                                            .background(ZReelTheme.void.opacity(0.82), in: RoundedRectangle(cornerRadius: 3))
                                                            .foregroundStyle(item.imdbRating != nil ? ZReelTheme.tungsten : ZReelTheme.doubanGreen)
                                                    }
                                                }
                                                .padding(3)
                                                Spacer()
                                            }

                                            // Bottom title + subtle watch progress hairline
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(item.title)
                                                    .font(.system(size: 9.5, weight: selected ? .bold : .medium))
                                                    .foregroundStyle(.white)
                                                    .lineLimit(1)
                                                    .shadow(color: .black, radius: 2)

                                                if item.activity.durationSeconds > 0 && item.activity.progressSeconds > 5 {
                                                    let ratio = min(1.0, max(0.05, item.activity.progressSeconds / item.activity.durationSeconds))
                                                    GeometryReader { pg in
                                                        ZStack(alignment: .leading) {
                                                            Capsule().fill(Color.white.opacity(0.22))
                                                            Capsule()
                                                                .fill(ZReelTheme.tungsten)
                                                                .frame(width: pg.size.width * ratio)
                                                        }
                                                    }
                                                    .frame(height: 2.5)
                                                }
                                            }
                                            .padding(.horizontal, 4)
                                            .padding(.bottom, 4)
                                        }
                                        .frame(width: frameW, height: frameH)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6)
                                                .stroke(
                                                    selected ? ZReelTheme.tungsten : (hovered ? Color.white.opacity(0.35) : ZReelTheme.hairline),
                                                    lineWidth: selected ? 2.0 : 1
                                                )
                                        )
                                        .shadow(color: selected ? ZReelTheme.tungsten.opacity(0.42) : .clear, radius: 8, y: 2)
                                        .offset(y: selected ? -2 : (hovered ? -1 : 0))
                                        .scaleEffect(hovered && !selected ? 1.03 : 1.0)
                                    }
                                    .buttonStyle(.plain)
                                    .id(item.id)
                                    .help("\(item.title) (\(item.releaseYear))\(item.episodes.isEmpty ? "" : " · 共 \(seasons) 季 \(item.episodes.count) 集")")
                                    .onHover { inside in
                                        withAnimation(.easeOut(duration: 0.14)) {
                                            hoveredFilmstripId = inside ? item.id : nil
                                        }
                                    }
                                    .contextMenu {
                                        mediaQuickContextMenu(for: item)
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 4)
                        }
                        .frame(height: frameH + 12)
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .black, location: 0.025),
                                    .init(color: .black, location: 0.975),
                                    .init(color: .clear, location: 1.0)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .onChange(of: state.selectedMediaId) { _, newId in
                            if let newId {
                                withAnimation(.easeOut(duration: 0.25)) {
                                    proxy.scrollTo(newId, anchor: .center)
                                }
                            }
                        }
                    }

                    SprocketStrip()
                        .padding(.horizontal, 10)
                }
                .padding(.vertical, 4)
                .background(ZReelTheme.surface.opacity(0.95))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func mediaQuickContextMenu(for item: MediaItem) -> some View {
        Button("修改片名并重新匹配...") {
            state.selectedMediaId = item.id
            state.rematchTargetMedia = item
        }
        Button("立即放映") {
            state.play(media: item)
        }
        Button("自动补全封面与评分（豆瓣+IMDb）") {
            Task { await state.enrichWithIMDb(for: item) }
        }
        Divider()
        Button("从内容库移除", role: .destructive) {
            state.deleteMediaItem(item)
        }
    }

    private func badge(_ text: String, color: Color, mono: Bool = false) -> some View {
        Text(text)
            .font(mono ? .system(size: 10.5, weight: .semibold, design: .monospaced) : .system(size: 11, weight: .medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(color.opacity(0.32), lineWidth: 1))
            .foregroundStyle(color)
    }
}
