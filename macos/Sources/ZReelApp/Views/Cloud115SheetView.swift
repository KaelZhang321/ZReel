import AppKit
import SwiftUI
import ZReelCore

private enum Cloud115SheetTab: String, CaseIterable, Identifiable {
    case linkPlay = "115 链接播放"
    case offlineTasks = "离线任务同步"
    case cloudFiles = "云盘目录浏览"

    var id: String { rawValue }
}

struct Cloud115SheetView: View {
    @Bindable var state: AppState
    @State private var activeTab: Cloud115SheetTab = .linkPlay
    @State private var linkInput: String = ""
    @State private var titleHint: String = ""

    private var parsedLink: Cloud115LinkKind? {
        Cloud115Service.parse115Link(linkInput)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                Label("115 网盘 · 云离线与直链放映", systemImage: "icloud.and.arrow.down.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(ZReelTheme.tungsten)

                Spacer()

                HStack(spacing: 6) {
                    Circle()
                        .fill(state.cloud115Account != nil ? ZReelTheme.doubanGreen : (state.hasCloud115Configured ? ZReelTheme.tungsten : Color.gray))
                        .frame(width: 7, height: 7)
                    Text(state.cloud115Account?.displayName ?? (state.hasCloud115Configured ? "已配置 Cookie" : "未登录 115"))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(ZReelTheme.textSecondary)
                }

                Button("关闭") { state.showingCloud115Sheet = false }
                    .buttonStyle(.plain)
                    .foregroundStyle(ZReelTheme.textSecondary)
            }
            .padding(16)
            .background(ZReelTheme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }

            // Account quick bar if not verified
            if !state.hasCloud115Configured {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(ZReelTheme.tungsten)
                    Text("直接粘贴 115 直链 / .m3u8 可免登录播放；离线同步与云盘浏览需先登录 115 或配置 Cookie。")
                        .font(.caption)
                        .foregroundStyle(ZReelTheme.textSecondary)
                    Spacer()
                    Button("网页登录 115") { state.open115WebLoginInBrowser() }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    Button("同步浏览器 Cookie") {
                        Task { await state.captureCloud115CookieFromBrowser() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    Button("设置 Cookie") {
                        state.showingCloud115Sheet = false
                        state.showingSettings = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ZReelTheme.tungsten)
                    .foregroundStyle(ZReelTheme.void)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(ZReelTheme.tungsten.opacity(0.1))
                .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }
            }

            // Tab Switcher
            Picker("模式", selection: $activeTab) {
                ForEach(Cloud115SheetTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Group {
                switch activeTab {
                case .linkPlay:
                    linkPlayTab
                case .offlineTasks:
                    offlineTasksTab
                case .cloudFiles:
                    cloudFilesTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 640, height: 500)
        .background(ZReelTheme.void)
        .onChange(of: activeTab) { _, next in
            if next == .offlineTasks && state.hasCloud115Configured && state.cloud115OfflineTasks.isEmpty {
                Task { await state.refreshCloud115OfflineTasks() }
            } else if next == .cloudFiles && state.hasCloud115Configured && state.cloud115BrowserFiles.isEmpty {
                let cid = state.cloud115FolderStack.last?.cid ?? "0"
                Task { await state.loadCloud115Folder(cid: cid) }
            }
        }
    }

    // MARK: - Tab 1: Direct 115 Link Playback & Ingest

    private var linkPlayTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("粘贴 115 播放链接（支持 115 直链 / .m3u8 / pickcode / Alist 挂载链 / 115 分享链接）")
                        .font(.caption.bold())
                        .foregroundStyle(ZReelTheme.textSecondary)
                    Spacer()
                    Button {
                        if let raw = NSPasteboard.general.string(forType: .string) {
                            linkInput = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    } label: {
                        Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                TextEditor(text: $linkInput)
                    .font(.system(size: 11.5, design: .monospaced))
                    .frame(height: 86)
                    .padding(6)
                    .background(ZReelTheme.surface, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(parsedLink != nil ? ZReelTheme.doubanGreen.opacity(0.65) : ZReelTheme.hairline, lineWidth: 1))

                Text("可选片名（用于自动匹配 IMDb 海报与放映室展示）")
                    .font(.caption2)
                    .foregroundStyle(ZReelTheme.textMuted)
                TextField("如：奥本海默 2023 或 Oppenheimer 2023", text: $titleHint)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
            }

            if let kind = parsedLink {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(ZReelTheme.doubanGreen)
                    Text(describeParsedLink(kind))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(ZReelTheme.doubanGreen)
                        .lineLimit(2)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ZReelTheme.doubanGreen.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(ZReelTheme.doubanGreen.opacity(0.35), lineWidth: 1))
            } else if !linkInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("支持格式：https://...115cdn.com/...、https://...m3u8、115://pickcode/xxxx、https://115.com/?pickcode=xxxx、https://115.com/s/xxxx")
                    .font(.caption)
                    .foregroundStyle(ZReelTheme.tungsten)
            }

            Spacer()

            HStack {
                if state.hasCloud115Configured {
                    Button("验证 115 登录态") {
                        Task { await state.verifyCloud115Account() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer()
                Button("匹配 IMDb 并入库播放") {
                    let raw = linkInput
                    let hint = titleHint.isEmpty ? nil : titleHint
                    Task { await state.playCloud115Link(raw, titleHint: hint, saveToLibrary: true) }
                }
                .buttonStyle(.bordered)
                .disabled(parsedLink == nil)

                Button {
                    let raw = linkInput
                    let hint = titleHint.isEmpty ? nil : titleHint
                    Task { await state.playCloud115Link(raw, titleHint: hint, saveToLibrary: false) }
                } label: {
                    Label("立即通过 115 链接播放", systemImage: "play.fill")
                        .font(.system(size: 12.5, weight: .bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(ZReelTheme.tungsten)
                .foregroundStyle(ZReelTheme.void)
                .disabled(parsedLink == nil)
            }
        }
        .padding(16)
    }

    // MARK: - Tab 2: 115 Offline Task Queue

    private var offlineTasksTab: some View {
        VStack(spacing: 10) {
            HStack {
                Text("115 云端离线任务（共 \(state.cloud115OfflineTasks.count) 项）")
                    .font(.caption.bold())
                    .foregroundStyle(ZReelTheme.textSecondary)
                Spacer()
                Button {
                    Task { await state.refreshCloud115OfflineTasks() }
                } label: {
                    Label(state.isLoading115Tasks ? "刷新中..." : "刷新列表", systemImage: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(state.isLoading115Tasks || !state.hasCloud115Configured)
            }
            .padding(.horizontal, 16)

            if !state.hasCloud115Configured {
                emptyCloudPlaceholder("配置 115 Cookie 后即可查看云端离线进度并一键播放秒传影片")
            } else if state.isLoading115Tasks && state.cloud115OfflineTasks.isEmpty {
                Spacer()
                ProgressView("正在拉取 115 离线任务...")
                    .tint(ZReelTheme.tungsten)
                Spacer()
            } else if state.cloud115OfflineTasks.isEmpty {
                emptyCloudPlaceholder("暂无 115 离线任务，可在放映室对任意磁力点击「同步到 115」")
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(state.cloud115OfflineTasks) { task in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(task.name)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(ZReelTheme.textPrimary)
                                        .lineLimit(1)
                                    HStack(spacing: 8) {
                                        Text(task.statusLabel)
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(
                                                (task.isCompleted ? ZReelTheme.doubanGreen : (task.status == 1 ? Color.red : ZReelTheme.tungsten)).opacity(0.18),
                                                in: Capsule()
                                            )
                                            .foregroundStyle(task.isCompleted ? ZReelTheme.doubanGreen : (task.status == 1 ? Color.red : ZReelTheme.tungsten))
                                        Text(task.formattedSize)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(ZReelTheme.textMuted)
                                    }
                                }
                                Spacer()
                                if task.isCompleted {
                                    Button("入库") {
                                        Task { await state.playCloud115OfflineTask(task, saveToLibrary: true) }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .help("匹配 IMDb 并以 115 高速片源入库播放")

                                    Button("▶ 播放") {
                                        Task { await state.playCloud115OfflineTask(task, saveToLibrary: false) }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(ZReelTheme.tungsten)
                                    .foregroundStyle(ZReelTheme.void)
                                    .controlSize(.small)
                                    .help("直接通过 115 云端直链播放该影片")
                                }
                            }
                            .padding(10)
                            .background(ZReelTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairline, lineWidth: 1))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
        }
    }

    // MARK: - Tab 3: 115 Cloud Directory Browser

    private var cloudFilesTab: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                if state.cloud115FolderStack.count > 1 {
                    Button {
                        Task { await state.popCloud115Folder() }
                    } label: {
                        Label("返回上级", systemImage: "chevron.left")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Text(state.cloud115FolderStack.map(\.name).joined(separator: " / "))
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ZReelTheme.textSecondary)
                    .lineLimit(1)
                Spacer()

                if state.hasCloud115Configured {
                    Button {
                        let cur = state.cloud115FolderStack.last ?? ("0", "根目录")
                        state.scanCloud115Folder(cid: cur.cid, folderName: cur.name)
                    } label: {
                        HStack(spacing: 4) {
                            if state.isScanning115Folder {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "folder.badge.plus")
                            }
                            Text(state.isScanning115Folder ? "扫描中..." : "扫描当前目录全部入库")
                        }
                        .font(.caption.bold())
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.cyan)
                    .foregroundStyle(ZReelTheme.void)
                    .controlSize(.small)
                    .disabled(state.isScanning115Folder)
                    .help("递归扫描当前 115 目录与全部子文件夹，自动按美剧分季汇总与电影归类，并自动刮削豆瓣/IMDb 封面与评分")
                }

                Button {
                    let cid = state.cloud115FolderStack.last?.cid ?? "0"
                    Task { await state.loadCloud115Folder(cid: cid) }
                } label: {
                    Label(state.isLoading115Files ? "加载中..." : "刷新", systemImage: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(state.isLoading115Files || !state.hasCloud115Configured)
            }
            .padding(.horizontal, 16)

            if state.hasCloud115Configured && !state.watchedCloud115Folders.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.cyan)
                    Text("已监听目录:")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ZReelTheme.textSecondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(state.watchedCloud115Folders) { folder in
                                HStack(spacing: 4) {
                                    Button(folder.name) {
                                        state.scanCloud115Folder(cid: folder.cid, folderName: folder.name)
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(Color.cyan)
                                    .disabled(state.isScanning115Folder)
                                    .help("点击增量刷新 115 目录「\(folder.name)」")

                                    Button {
                                        state.removeWatchedCloud115Folder(cid: folder.cid)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 8, weight: .bold))
                                            .foregroundStyle(ZReelTheme.textMuted)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.cyan.opacity(0.1), in: Capsule())
                                .overlay(Capsule().stroke(Color.cyan.opacity(0.32), lineWidth: 1))
                            }
                        }
                    }
                    .frame(height: 26)
                    Button("全部同步") {
                        Task { await state.refreshAllWatchedCloud115Folders() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(state.isScanning115Folder)
                }
                .padding(.horizontal, 16)
            }

            if state.isScanning115Folder {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini).tint(Color.cyan)
                    Text(state.cloud115ScanStatusText.isEmpty ? "正在扫描 115 目录..." : state.cloud115ScanStatusText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.cyan)
                        .lineLimit(1)
                    Spacer()
                    Button("取消") {
                        state.cancelCloud115FolderScan()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.cyan.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.cyan.opacity(0.35), lineWidth: 1))
                .padding(.horizontal, 16)
            }

            if !state.hasCloud115Configured {
                emptyCloudPlaceholder("配置 115 Cookie 后即可直接浏览云盘目录并点播视频")
            } else if state.isLoading115Files && state.cloud115BrowserFiles.isEmpty {
                Spacer()
                ProgressView("正在读取 115 目录...")
                    .tint(ZReelTheme.tungsten)
                Spacer()
            } else if state.cloud115BrowserFiles.isEmpty {
                emptyCloudPlaceholder("当前目录暂无文件")
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(state.cloud115BrowserFiles) { item in
                            HStack(spacing: 10) {
                                Image(systemName: item.isDirectory ? "folder.fill" : (item.isVideo ? "film.fill" : "doc"))
                                    .font(.system(size: 14))
                                    .foregroundStyle(item.isDirectory ? ZReelTheme.tungsten : (item.isVideo ? ZReelTheme.doubanGreen : ZReelTheme.textMuted))
                                    .frame(width: 22)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.system(size: 12, weight: item.isVideo || item.isDirectory ? .semibold : .regular))
                                        .foregroundStyle(ZReelTheme.textPrimary)
                                        .lineLimit(1)
                                    if !item.isDirectory && !item.formattedSize.isEmpty {
                                        Text(item.formattedSize)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(ZReelTheme.textMuted)
                                    }
                                }

                                Spacer()

                                if item.isDirectory {
                                    Button("扫描入库") {
                                        state.scanCloud115Folder(cid: item.fileId, folderName: item.name)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(Color.cyan)
                                    .foregroundStyle(ZReelTheme.void)
                                    .controlSize(.small)
                                    .disabled(state.isScanning115Folder)
                                    .help("递归扫描「\(item.name)」内全部影片与多季剧集，汇总入库并自动匹配封面评分")

                                    Button("进入") {
                                        Task { await state.loadCloud115Folder(cid: item.fileId, name: item.name, pushToStack: true) }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                } else if item.isVideo {
                                    Button("入库") {
                                        Task { await state.ingestCloud115FileToLibrary(item) }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .help("添加至个人放映室并自动刮削豆瓣/IMDb 封面与评分")

                                    Button("▶ 播放") {
                                        Task { await state.playCloud115File(item, saveToLibrary: false) }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(ZReelTheme.tungsten)
                                    .foregroundStyle(ZReelTheme.void)
                                    .controlSize(.small)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(ZReelTheme.surface, in: RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZReelTheme.hairline, lineWidth: 1))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
        }
    }

    private func emptyCloudPlaceholder(_ message: String) -> some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "icloud")
                .font(.system(size: 32))
                .foregroundStyle(ZReelTheme.textMuted)
            Text(message)
                .font(.callout)
                .foregroundStyle(ZReelTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Spacer()
        }
    }

    private func describeParsedLink(_ kind: Cloud115LinkKind) -> String {
        switch kind {
        case .pickCode(let pc):
            return "已识别 115 PickCode：\(pc)（将自动解析高清 HLS / 原画直链播放）"
        case .directStream(let url, let name):
            return "已识别 115 直链流：\(name ?? url.host ?? url.absoluteString)"
        case .shareLink(let code, let pwd):
            return "已识别 115 分享链接：\(code)\(pwd.map { "（访问码 \($0)）" } ?? "")"
        }
    }
}
