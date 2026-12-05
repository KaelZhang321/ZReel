import SwiftUI
import WebKit
import ZReelCore

struct BrowserTab: Identifiable, Equatable {
    let id: UUID
    var title: String
    var urlString: String
    var isIncognito: Bool
    var reloadToken: UUID

    init(
        id: UUID = UUID(),
        title: String = "新标签页",
        urlString: String = "https://movie.douban.com/explore",
        isIncognito: Bool = false
    ) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.isIncognito = isIncognito
        self.reloadToken = UUID()
    }
}

struct BrowserSpaceView: View {
    @Bindable var state: AppState
    @State private var urlInput: String = ""
    @State private var navCommand: WebNavCommand?
    @State private var showingHistoryPopover = false
    @State private var showingBookmarksPopover = false
    @State private var showXRayWing: Bool = true
    @State private var previewTorrent: EngineTorrentResponse?
    @State private var isProbingTorrentTree = false

    private let quickBookmarks: [(String, String)] = [
        ("豆瓣电影", "https://movie.douban.com/explore"),
        ("IMDb Top", "https://www.imdb.com/chart/top/"),
        ("TMDB 热门", "https://www.themoviedb.org/movie")
    ]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            VStack(spacing: 0) {
                modeAndTabHeader(width: w)

                switch state.browserSubMode {
                case .webBrowser:
                    browserTopBar

                    HStack(spacing: 0) {
                        if let activeTab = state.activeBrowserTab {
                            MagnetSniffingWebView(
                                tabId: activeTab.id,
                                urlString: activeTab.urlString,
                                isIncognito: activeTab.isIncognito,
                                reloadToken: activeTab.reloadToken,
                                doubanSyncToken: state.doubanSyncTriggerToken,
                                customAdblockDomains: state.customAdblockDomains,
                                adblockRulesVersion: state.adblockRulesVersion,
                                navCommand: $navCommand,
                                onTitleChanged: { title in
                                    state.updateBrowserTabTitle(tabId: activeTab.id, title: title)
                                },
                                onURLChanged: { newURL in
                                    state.updateBrowserTabURL(tabId: activeTab.id, urlString: newURL, triggerReload: false)
                                    urlInput = newURL
                                },
                                onPopupBlocked: {
                                    state.blockedAdsCount += 1
                                },
                                onMagnetSniffed: { links, pageURL in
                                    state.recordSniffedLinks(links, from: pageURL)
                                },
                                onMagnetClicked: { magnetURI in
                                    state.playMagnetURI(magnetURI)
                                },
                                onTorrentURLClicked: { torrentURL in
                                    state.playRemoteTorrentURL(torrentURL)
                                },
                                onDoubanSyncExtracted: { jsonPayload in
                                    state.handleDoubanBrowserPayload(jsonPayload)
                                }
                            )
                            .id(activeTab.id)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }

                        if showXRayWing {
                            Divider().overlay(ZReelTheme.hairline)

                            xrayRadarWing
                                .frame(width: min(340, max(250, w * 0.29)))
                        }
                    }
                case .aggregator:
                    AggregatorWorkspaceView(state: state)
                case .discover:
                    DiscoverWorkspaceView(state: state)
                case .iptv:
                    IPTVWorkspaceView(state: state)
                }
            }
            .frame(width: w, height: geo.size.height)
        }
        .onAppear {
            if urlInput.isEmpty { urlInput = state.browserURLString }
        }
        .onChange(of: state.activeBrowserTabId) { _, _ in
            urlInput = state.browserURLString
        }
    }

    private func modeAndTabHeader(width: CGFloat) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(BrowserSubMode.allCases) { mode in
                    let active = state.browserSubMode == mode
                    Button(mode.rawValue) {
                        state.browserSubMode = mode
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: active ? .bold : .medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(active ? ZReelTheme.tungsten.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(active ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            .fixedSize()

            switch state.browserSubMode {
            case .webBrowser:
                Divider().frame(height: 16).overlay(ZReelTheme.hairline)
                tabStripContent(showQuickBookmarks: width >= 1060)
            case .aggregator:
                Spacer()
                Text("已配置 \(state.feedPlugins.count) 个源站插件（版权中立 · 支持苹果CMS / LibreTV / Torznab）")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(ZReelTheme.textMuted)
                    .lineLimit(1)
            case .discover:
                Spacer()
                Text("零 Key 公开热播榜单 · 独立发现视图（不污染个人电影库）")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(ZReelTheme.textMuted)
                    .lineLimit(1)
            case .iptv:
                Spacer()
                Text("已导入 \(state.iptvChannels.count) 个直播频道 · 支持 M3U / XMLTV EPG")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(ZReelTheme.textMuted)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(ZReelTheme.void.opacity(0.92))
        .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }
    }

    private func tabStripContent(showQuickBookmarks: Bool) -> some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(state.browserTabs) { tab in
                        let isActive = tab.id == state.activeBrowserTabId
                        HStack(spacing: 6) {
                            Image(systemName: tab.isIncognito ? "eye.slash.fill" : "globe")
                                .font(.system(size: 10))
                                .foregroundStyle(tab.isIncognito ? .purple : (isActive ? ZReelTheme.tungsten : ZReelTheme.textMuted))
                            Text(tab.title)
                                .font(.system(size: 11, weight: isActive ? .semibold : .regular))
                                .foregroundStyle(isActive ? ZReelTheme.textPrimary : ZReelTheme.textSecondary)
                                .lineLimit(1)
                                .frame(maxWidth: 140, alignment: .leading)
                            if state.browserTabs.count > 1 {
                                Button {
                                    state.closeBrowserTab(tab.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(ZReelTheme.textMuted)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(isActive ? ZReelTheme.cartridge : Color.white.opacity(0.03), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(tab.isIncognito ? Color.purple.opacity(0.5) : (isActive ? ZReelTheme.tungsten.opacity(0.45) : ZReelTheme.hairline), lineWidth: 1))
                        .onTapGesture {
                            state.activeBrowserTabId = tab.id
                            urlInput = tab.urlString
                        }
                    }
                }
            }

            Button {
                state.addBrowserTab(incognito: false)
                urlInput = state.browserURLString
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(ZReelTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .help("新建普通标签页")

            Button {
                state.addBrowserTab(incognito: true)
                urlInput = state.browserURLString
            } label: {
                Image(systemName: "eye.slash")
                    .font(.system(size: 11))
                    .frame(width: 24, height: 24)
                    .background(Color.purple.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(.purple)
            }
            .buttonStyle(.plain)
            .help("新建无痕隐私标签页 (nonPersistent)")

            if showQuickBookmarks {
                Divider().frame(height: 16).overlay(ZReelTheme.hairline)

                HStack(spacing: 6) {
                    ForEach(quickBookmarks, id: \.0) { label, url in
                        Button(label) {
                            state.navigateActiveTab(to: url)
                            urlInput = url
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(ZReelTheme.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.04), in: Capsule())
                    }
                }
                .fixedSize()
            }
        }
    }

    private var isDoubanPage: Bool {
        state.browserURLString.localizedCaseInsensitiveContains("douban.com")
    }

    private var browserTopBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                navButton("chevron.left") { navCommand = .goBack }
                navButton("chevron.right") { navCommand = .goForward }
                navButton("arrow.clockwise") { state.reloadActiveTab() }
            }

            HStack(spacing: 8) {
                Image(systemName: state.activeBrowserTab?.isIncognito == true ? "eye.slash.fill" : "lock.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(state.activeBrowserTab?.isIncognito == true ? .purple : ZReelTheme.textMuted)
                TextField("输入网址、粘贴 magnet:? 或 40 位 InfoHash...", text: $urlInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(ZReelTheme.textPrimary)
                    .onSubmit {
                        let trimmed = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let magnet = MediaFilenameParser.expandBareInfoHashIfNeeded(trimmed) {
                            state.playMagnetURI(magnet)
                            return
                        }
                        let normalized = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
                        state.navigateActiveTab(to: normalized)
                        urlInput = normalized
                    }

                Button {
                    state.toggleBookmarkForActiveTab()
                } label: {
                    Image(systemName: state.isActiveTabBookmarked ? "star.fill" : "star")
                        .font(.system(size: 11))
                        .foregroundStyle(state.isActiveTabBookmarked ? ZReelTheme.tungsten : ZReelTheme.textMuted)
                }
                .buttonStyle(.plain)
                .help("收藏 / 取消当前页面书签")

                HStack(spacing: 4) {
                    Image(systemName: "shield.lefthalf.filled")
                    Text("拦截 \(state.blockedAdsCount)")
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(ZReelTheme.doubanGreen)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(ZReelTheme.doubanGreen.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(ZReelTheme.void, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZReelTheme.hairline, lineWidth: 1))

            Button {
                showingBookmarksPopover.toggle()
            } label: {
                Image(systemName: "books.vertical")
                    .font(.system(size: 11.5))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .help("书签收藏夹 (\(state.browserBookmarks.count))")
            .popover(isPresented: $showingBookmarksPopover) {
                bookmarksPopoverContent
            }

            Button {
                showingHistoryPopover.toggle()
            } label: {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 11.5))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .help("浏览历史 (\(state.browserHistory.count))")
            .popover(isPresented: $showingHistoryPopover) {
                historyPopoverContent
            }

            Button {
                state.inspectClipboardForMagnet()
            } label: {
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 11.5))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .help("从剪贴板识别磁力 / 40位哈希 / ed2k")

            Button {
                Task { await state.clearBrowserPrivacyData() }
            } label: {
                Image(systemName: "trash.slash")
                    .font(.system(size: 11.5))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .help("一键清除全部 Cookie、缓存与浏览历史")

            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showXRayWing.toggle()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "scope")
                        .font(.system(size: 11.5))
                    if !state.sniffedMagnets.isEmpty {
                        Text("\(state.sniffedMagnets.count)")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(showXRayWing ? ZReelTheme.tungsten.opacity(0.18) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                .foregroundStyle(showXRayWing ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
            }
            .buttonStyle(.plain)
            .help("展开 / 收起 X 光磁力雷达边栏")

            if isDoubanPage {
                Button {
                    state.triggerDoubanBrowserSync()
                } label: {
                    Label("同步当前豆瓣页/片单", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(ZReelTheme.void)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(ZReelTheme.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(ZReelTheme.hairline).frame(height: 1)
        }
    }

    private func navButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .frame(width: 26, height: 26)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                .foregroundStyle(ZReelTheme.textSecondary)
        }
        .buttonStyle(.plain)
    }

    private var xrayRadarWing: some View {
        VStack(spacing: 0) {
            HStack {
                Label("X 光磁力雷达 · \(state.sniffedMagnets.count) 条", systemImage: "scope")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(ZReelTheme.tungsten)
                Spacer()
                if !state.sniffedMagnets.isEmpty {
                    Button("清空") { state.sniffedMagnets.removeAll() }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5))
                        .foregroundStyle(ZReelTheme.textMuted)
                }
            }
            .padding(12)
            .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }

            ScrollView {
                LazyVStack(spacing: 10) {
                    if state.sniffedMagnets.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "waveform.path.ecg")
                                .font(.system(size: 24))
                                .foregroundStyle(ZReelTheme.textMuted)
                            Text("实时嗅探网页中的\nmagnet:? / .torrent / ed2k://")
                                .font(.system(size: 11.5))
                                .multilineTextAlignment(.center)
                                .foregroundStyle(ZReelTheme.textMuted)
                        }
                        .padding(.top, 48)
                    }

                    ForEach(state.sniffedMagnets) { item in
                        let existingMatch = state.existingLibraryMatch(for: item)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(item.parsed.cleanTitle)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(ZReelTheme.textPrimary)
                                    .lineLimit(1)
                                Spacer()
                                Text(item.parsed.resolution)
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(ZReelTheme.dolbySilver.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                                    .foregroundStyle(ZReelTheme.dolbySilver)
                            }

                            if let match = existingMatch {
                                HStack(spacing: 6) {
                                    Text(match.hasLocal ? "库内已有本地 \(match.highestRes)" : "库内已收藏")
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(ZReelTheme.doubanGreen.opacity(0.18), in: Capsule())
                                        .foregroundStyle(ZReelTheme.doubanGreen)
                                    if let imdb = match.media.imdbRating {
                                        Text("IMDb \(String(format: "%.1f", imdb.score))")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(ZReelTheme.tungsten)
                                    }
                                    if let db = match.media.doubanRating {
                                        Text("豆 \(String(format: "%.1f", db.score))")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(ZReelTheme.doubanGreen)
                                    }
                                    Spacer()
                                    Button("查看") {
                                        state.selectedMediaId = match.media.id
                                        state.activeSpace = .library
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(ZReelTheme.tungsten)
                                }
                            }

                            Text("\(item.parsed.dynamicRange) · \(item.parsed.videoCodec) · \(item.parsed.audioCodec)\(item.parsed.hasZhSub ? " · 中字" : "")")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(ZReelTheme.textSecondary)

                            HStack(spacing: 8) {
                                Button {
                                    if item.uri.lowercased().hasPrefix("magnet:?") {
                                        state.playMagnetURI(item.uri)
                                    } else if let url = URL(string: item.uri), url.scheme?.hasPrefix("http") == true {
                                        state.playRemoteTorrentURL(url)
                                    } else {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(item.uri, forType: .string)
                                        state.showToast("已复制链接至剪贴板")
                                    }
                                } label: {
                                    Text(item.uri.lowercased().hasPrefix("ed2k://") ? "复制 ed2k" : "▶ 边下边播")
                                        .font(.system(size: 11.5, weight: .bold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 7))
                                        .foregroundStyle(ZReelTheme.void)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    state.collectSniffedMagnet(item)
                                } label: {
                                    Text("★ IMDb 入库")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
                                        .foregroundStyle(ZReelTheme.textPrimary)
                                }
                                .buttonStyle(.plain)

                                if item.uri.lowercased().hasPrefix("magnet:?") {
                                    Button {
                                        Task {
                                            isProbingTorrentTree = true
                                            defer { isProbingTorrentTree = false }
                                            if let resp = try? await state.sidecarClient.submitMagnet(item.uri) {
                                                previewTorrent = resp
                                            } else {
                                                state.showToast("需 Rust 引擎在线才能预览种子文件树")
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "list.bullet.indent")
                                            .font(.system(size: 11.5))
                                            .frame(width: 28, height: 26)
                                            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
                                            .foregroundStyle(ZReelTheme.textSecondary)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isProbingTorrentTree)
                                    .help("预览种子内文件树")
                                }
                            }
                        }
                        .padding(11)
                        .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairline, lineWidth: 1))
                    }
                }
                .padding(12)
            }
        }
        .background(ZReelTheme.surface.opacity(0.96))
        .sheet(item: Binding(
            get: { previewTorrent.map { TorrentTreeSheetItem(torrent: $0) } },
            set: { if $0 == nil { previewTorrent = nil } }
        )) { wrapper in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("种子文件树预览 · \(wrapper.torrent.files.count) 项", systemImage: "list.bullet.indent")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(ZReelTheme.tungsten)
                    Spacer()
                    Button("关闭") { previewTorrent = nil }
                        .buttonStyle(.plain)
                        .foregroundStyle(ZReelTheme.textSecondary)
                }
                Text(wrapper.torrent.name)
                    .font(.caption.monospaced())
                    .foregroundStyle(ZReelTheme.textSecondary)
                    .lineLimit(2)
                Divider().overlay(ZReelTheme.hairline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(wrapper.torrent.files) { file in
                            HStack(spacing: 8) {
                                Image(systemName: file.isVideo ? "film" : (file.isSubtitle ? "captions.bubble" : "doc"))
                                    .foregroundStyle(file.isVideo ? ZReelTheme.tungsten : (file.isSubtitle ? ZReelTheme.doubanGreen : ZReelTheme.textMuted))
                                Text(file.name)
                                    .font(.system(size: 11.5))
                                    .lineLimit(1)
                                Spacer()
                                Text(file.formattedSize)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(ZReelTheme.textMuted)
                            }
                            .padding(7)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
            .padding(16)
            .frame(width: 520)
            .background(ZReelTheme.surface)
        }
    }

    private var bookmarksPopoverContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("书签收藏夹", systemImage: "star.fill")
                    .font(.caption.bold())
                    .foregroundStyle(ZReelTheme.tungsten)
                Spacer()
                Button(state.isActiveTabBookmarked ? "移除当前" : "+ 收藏当前页") {
                    state.toggleBookmarkForActiveTab()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            Divider().overlay(ZReelTheme.hairline)
            if state.browserBookmarks.isEmpty {
                Text("暂无自定义书签，可点击地址栏星标收藏常用影视站点。")
                    .font(.caption)
                    .foregroundStyle(ZReelTheme.textMuted)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(state.browserBookmarks) { bm in
                            HStack {
                                Button {
                                    state.navigateActiveTab(to: bm.url)
                                    urlInput = bm.url
                                    showingBookmarksPopover = false
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(bm.title).font(.caption.bold()).lineLimit(1)
                                        Text(bm.url).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(ZReelTheme.textMuted).lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                Button {
                                    state.deleteBookmark(bm)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9))
                                        .foregroundStyle(ZReelTheme.textMuted)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(6)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
        }
        .padding(12)
        .frame(width: 300)
        .background(ZReelTheme.surface)
    }

    private var historyPopoverContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("浏览历史", systemImage: "clock.arrow.circlepath")
                    .font(.caption.bold())
                    .foregroundStyle(ZReelTheme.tungsten)
                Spacer()
                if !state.browserHistory.isEmpty {
                    Button("清空") {
                        Task { await state.clearBrowserPrivacyData() }
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(ZReelTheme.textMuted)
                }
            }
            Divider().overlay(ZReelTheme.hairline)
            if state.browserHistory.isEmpty {
                Text("暂无浏览记录（无痕标签页不会写入历史）。")
                    .font(.caption)
                    .foregroundStyle(ZReelTheme.textMuted)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(state.browserHistory.prefix(30)) { item in
                            Button {
                                state.navigateActiveTab(to: item.url)
                                urlInput = item.url
                                showingHistoryPopover = false
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.caption).lineLimit(1)
                                    Text(item.url).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(ZReelTheme.textMuted).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(6)
                                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
        }
        .padding(12)
        .frame(width: 320)
        .background(ZReelTheme.surface)
    }
}

enum WebNavCommand: Equatable {
    case goBack
    case goForward
}

private enum ZReelAdBlockRules {
    static let identifier = "com.kaelzhang.zreel.adblock.dynamic"
    static let defaultDomains = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com",
        "adnxs.com", "popads.net", "popcash.net", "propellerads.com",
        "exoclick.com", "juicyads.com", "trafficjunky.net", "taboola.com", "outbrain.com"
    ]

    static func buildJSON(customDomains: [String]) -> String {
        let all = Array(Set(defaultDomains + customDomains))
            .map { $0.replacingOccurrences(of: ".", with: "\\\\.") }
            .sorted()
        let joined = all.joined(separator: "|")
        return """
        [
          {
            "trigger": { "url-filter": ".*(\(joined)).*" },
            "action": { "type": "block" }
          },
          {
            "trigger": { "url-filter": ".*", "resource-type": ["popup"] },
            "action": { "type": "block" }
          }
        ]
        """
    }
}

struct MagnetSniffingWebView: NSViewRepresentable {
    let tabId: UUID
    let urlString: String
    let isIncognito: Bool
    let reloadToken: UUID
    let doubanSyncToken: UUID?
    let customAdblockDomains: [String]
    let adblockRulesVersion: UUID
    @Binding var navCommand: WebNavCommand?
    let onTitleChanged: (String) -> Void
    let onURLChanged: (String) -> Void
    let onPopupBlocked: () -> Void
    let onMagnetSniffed: ([String], String) -> Void
    let onMagnetClicked: (String) -> Void
    let onTorrentURLClicked: (URL) -> Void
    let onDoubanSyncExtracted: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onTitleChanged: onTitleChanged,
            onURLChanged: onURLChanged,
            onPopupBlocked: onPopupBlocked,
            onMagnetSniffed: onMagnetSniffed,
            onMagnetClicked: onMagnetClicked,
            onTorrentURLClicked: onTorrentURLClicked
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        if isIncognito {
            config.websiteDataStore = .nonPersistent()
        }

        let scriptSource = """
        (function() {
            let lastSent = '';
            function scan() {
                const found = new Set();
                document.querySelectorAll('a[href^="magnet:?"], a[href^="ed2k://"]').forEach(a => found.add(a.href));
                document.querySelectorAll('a[href$=".torrent"], a[href*=".torrent?"]').forEach(a => found.add(a.href));
                const text = document.body ? document.body.innerText : '';
                const magMatches = text.match(/magnet:\\?xt=urn:btih:[a-zA-Z0-9]{32,40}[^\\s"'<>]*/g);
                if (magMatches) magMatches.forEach(m => found.add(m));
                const ed2kMatches = text.match(/ed2k:\\/\\/\\|file\\|[^\\s"'<>]+\\|\\//g);
                if (ed2kMatches) ed2kMatches.forEach(e => found.add(e));
                if (found.size > 0 && window.webkit && window.webkit.messageHandlers.zreelSniffer) {
                    const arr = Array.from(found);
                    const sig = arr.join('|');
                    if (sig !== lastSent) {
                        lastSent = sig;
                        window.webkit.messageHandlers.zreelSniffer.postMessage({
                            links: arr,
                            pageURL: window.location.href
                        });
                    }
                }
            }
            window.addEventListener('load', scan);
            setTimeout(scan, 800);
            document.addEventListener('copy', () => {
                const sel = (window.getSelection && window.getSelection().toString()) || '';
                const m = sel.match(/magnet:\\?xt=urn:btih:[a-zA-Z0-9]{32,40}[^\\s"'<>]*/g);
                if (m && m.length && window.webkit && window.webkit.messageHandlers.zreelSniffer) {
                    window.webkit.messageHandlers.zreelSniffer.postMessage({
                        links: m,
                        pageURL: window.location.href
                    });
                }
            });
            const observer = new MutationObserver(() => {
                clearTimeout(window.__zreelScanTimer);
                window.__zreelScanTimer = setTimeout(scan, 450);
            });
            if (document.documentElement) {
                observer.observe(document.documentElement, { childList: true, subtree: true });
            }
        })();
        """
        let userScript = WKUserScript(source: scriptSource, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        config.userContentController.addUserScript(userScript)
        config.userContentController.add(context.coordinator, name: "zreelSniffer")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.lastLoadedToken = reloadToken

        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: ZReelAdBlockRules.identifier,
            encodedContentRuleList: ZReelAdBlockRules.buildJSON(customDomains: customAdblockDomains)
        ) { ruleList, _ in
            if let ruleList {
                DispatchQueue.main.async {
                    webView.configuration.userContentController.removeAllContentRuleLists()
                    webView.configuration.userContentController.add(ruleList)
                }
            }
        }
        context.coordinator.lastAdblockVersion = adblockRulesVersion

        if let url = URL(string: urlString) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.lastAdblockVersion != adblockRulesVersion {
            context.coordinator.lastAdblockVersion = adblockRulesVersion
            WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: ZReelAdBlockRules.identifier,
                encodedContentRuleList: ZReelAdBlockRules.buildJSON(customDomains: customAdblockDomains)
            ) { ruleList, _ in
                if let ruleList {
                    DispatchQueue.main.async {
                        webView.configuration.userContentController.removeAllContentRuleLists()
                        webView.configuration.userContentController.add(ruleList)
                    }
                }
            }
        }

        if let cmd = navCommand {
            DispatchQueue.main.async {
                switch cmd {
                case .goBack: if webView.canGoBack { webView.goBack() }
                case .goForward: if webView.canGoForward { webView.goForward() }
                }
                navCommand = nil
            }
        }

        if context.coordinator.lastLoadedToken != reloadToken {
            context.coordinator.lastLoadedToken = reloadToken
            if let url = URL(string: urlString) {
                webView.load(URLRequest(url: url))
            }
        }

        if let syncToken = doubanSyncToken, context.coordinator.lastDoubanSyncToken != syncToken {
            context.coordinator.lastDoubanSyncToken = syncToken
            webView.evaluateJavaScript(DoubanSyncService.browserSyncScript) { result, _ in
                if let jsonStr = result as? String {
                    DispatchQueue.main.async {
                        onDoubanSyncExtracted(jsonStr)
                    }
                }
            }
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        let onTitleChanged: (String) -> Void
        let onURLChanged: (String) -> Void
        let onPopupBlocked: () -> Void
        let onMagnetSniffed: ([String], String) -> Void
        let onMagnetClicked: (String) -> Void
        let onTorrentURLClicked: (URL) -> Void
        var lastLoadedToken: UUID?
        var lastDoubanSyncToken: UUID?
        var lastAdblockVersion: UUID?

        init(
            onTitleChanged: @escaping (String) -> Void,
            onURLChanged: @escaping (String) -> Void,
            onPopupBlocked: @escaping () -> Void,
            onMagnetSniffed: @escaping ([String], String) -> Void,
            onMagnetClicked: @escaping (String) -> Void,
            onTorrentURLClicked: @escaping (URL) -> Void
        ) {
            self.onTitleChanged = onTitleChanged
            self.onURLChanged = onURLChanged
            self.onPopupBlocked = onPopupBlocked
            self.onMagnetSniffed = onMagnetSniffed
            self.onMagnetClicked = onMagnetClicked
            self.onTorrentURLClicked = onTorrentURLClicked
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "zreelSniffer",
                  let dict = message.body as? [String: Any],
                  let links = dict["links"] as? [String]
            else { return }
            let pageURL = dict["pageURL"] as? String ?? ""
            DispatchQueue.main.async {
                self.onMagnetSniffed(links, pageURL)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let title = webView.title, !title.isEmpty {
                DispatchQueue.main.async { self.onTitleChanged(title) }
            }
            if let urlStr = webView.url?.absoluteString {
                DispatchQueue.main.async { self.onURLChanged(urlStr) }
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url {
                if url.scheme?.lowercased() == "magnet" {
                    DispatchQueue.main.async { self.onMagnetClicked(url.absoluteString) }
                    return nil
                }
                if navigationAction.targetFrame == nil, url.host == webView.url?.host {
                    webView.load(navigationAction.request)
                    return nil
                }
            }
            DispatchQueue.main.async { self.onPopupBlocked() }
            return nil
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url {
                if url.scheme?.lowercased() == "magnet" {
                    let uri = url.absoluteString
                    DispatchQueue.main.async { self.onMagnetClicked(uri) }
                    decisionHandler(.cancel)
                    return
                }
                if url.pathExtension.lowercased() == "torrent" {
                    DispatchQueue.main.async { self.onTorrentURLClicked(url) }
                    decisionHandler(.cancel)
                    return
                }
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if let mime = navigationResponse.response.mimeType?.lowercased(),
               mime == "application/x-bittorrent",
               let url = navigationResponse.response.url {
                DispatchQueue.main.async { self.onTorrentURLClicked(url) }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}

private struct TorrentTreeSheetItem: Identifiable {
    var id: String { torrent.infoHash }
    let torrent: EngineTorrentResponse
}
