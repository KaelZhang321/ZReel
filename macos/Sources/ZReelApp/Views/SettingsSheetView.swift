import SwiftUI
import ZReelCore

struct SettingsSheetView: View {
    @Bindable var state: AppState
    @State private var adblockDomainsText: String = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("ZReel 暗房控制台 · v1.0", systemImage: "gearshape.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(ZReelTheme.tungsten)
                Spacer()
                Button("完成") { state.showingSettings = false }
                    .buttonStyle(.borderedProminent)
                    .tint(ZReelTheme.tungsten)
                    .foregroundStyle(ZReelTheme.void)
            }
            .padding(16)
            .background(ZReelTheme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Section 1: Rust librqbit Sidecar & Cache Governance
                    sectionCard(title: "Rust P2P 引擎与 LRU 缓存治理 (librqbit)") {
                        HStack {
                            Circle()
                                .fill(state.engineConnected ? ZReelTheme.doubanGreen : Color.red)
                                .frame(width: 8, height: 8)
                            Text(state.engineConnected ? "运行中：\(state.engineVersionText)" : "未连接：\(state.engineVersionText)")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(ZReelTheme.textPrimary)
                            Spacer()
                            Button("重启引擎") {
                                Task { await state.restartSidecar() }
                            }
                            .buttonStyle(.bordered)
                        }

                        HStack {
                            Text("已用缓存：\(state.cacheStats?.formattedUsedSize ?? "计算中...")（\(state.cacheStats?.fileCount ?? 0) 文件）")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(ZReelTheme.textSecondary)
                            Spacer()
                            Button("刷新") { Task { await state.refreshCacheStats() } }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            Button("LRU 立即清理") { Task { await state.pruneCacheNow() } }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }

                        HStack {
                            Text("缓存上限：\(Int(state.cacheLimitGB)) GB")
                                .font(.caption)
                                .foregroundStyle(ZReelTheme.textSecondary)
                                .frame(width: 105, alignment: .leading)
                            Slider(value: $state.cacheLimitGB, in: 5...100, step: 5)
                                .tint(ZReelTheme.tungsten)
                        }

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("流式转永久保存目录")
                                    .font(.caption.bold())
                                Text(state.permanentSaveDir)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(ZReelTheme.textMuted)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button("更改目录") { state.pickPermanentSaveDirectory() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }

                    // Section 1.5: 115 Cloud Drive Offline Sync & Direct Stream Playback
                    sectionCard(title: "115 网盘云离线同步与直链播放（Keychain 加密保存）") {
                        HStack {
                            Circle()
                                .fill(state.cloud115Account != nil ? ZReelTheme.doubanGreen : (state.hasCloud115Configured ? ZReelTheme.tungsten : Color.gray))
                                .frame(width: 8, height: 8)
                            if let acc = state.cloud115Account {
                                Text("已连接：\(acc.displayName)\(acc.isVIP ? " · VIP" : "")（UID \(acc.uid)）")
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(ZReelTheme.doubanGreen)
                            } else if state.hasCloud115Configured {
                                Text("已保存 Cookie（点击「验证连接」测试登录态）")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(ZReelTheme.tungsten)
                            } else {
                                Text("未配置（配置后可将磁力一键秒传到 115 并满速播放）")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(ZReelTheme.textSecondary)
                            }
                            Spacer()
                            Button("打开 115 面板") {
                                state.showingSettings = false
                                state.showingCloud115Sheet = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("115 登录 Cookie（需包含 UID / CID / SEID）")
                                    .font(.caption)
                                    .foregroundStyle(ZReelTheme.textSecondary)
                                Spacer()
                                Button("粘贴剪贴板") {
                                    if let raw = NSPasteboard.general.string(forType: .string) {
                                        state.cloud115Cookie = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            SecureField("UID=...; CID=...; SEID=...;", text: $state.cloud115Cookie)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11, design: .monospaced))

                            HStack(spacing: 8) {
                                Text("离线保存目录 CID（选填）")
                                    .font(.caption)
                                    .foregroundStyle(ZReelTheme.textSecondary)
                                TextField("留空使用默认「云下载」目录", text: $state.cloud115TargetCID)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11, design: .monospaced))
                            }

                            HStack(spacing: 8) {
                                Button("验证 115 连接") {
                                    Task { await state.verifyCloud115Account() }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(ZReelTheme.tungsten)
                                .foregroundStyle(ZReelTheme.void)
                                .controlSize(.small)

                                Button("打开 115 网页登录") {
                                    state.open115WebLoginInBrowser()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)

                                Button("从内置浏览器一键同步 Cookie") {
                                    Task { await state.captureCloud115CookieFromBrowser() }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }

                    // Section 2: Player Keybinding Preset
                    sectionCard(title: "播放器快捷键预设 (VLC / IINA / PotPlayer)") {
                        Picker("快捷键预设", selection: $state.keybindingPreset) {
                            ForEach(KeybindingPreset.allCases) { preset in
                                Text(preset.rawValue).tag(preset)
                            }
                        }
                        .pickerStyle(.segmented)
                        Text(state.keybindingPreset.summary)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(ZReelTheme.textMuted)
                    }

                    // Section 3: Metadata, Ratings & Online Subtitles API Keys (Keychain Encrypted)
                    sectionCard(title: "多源 API 密钥（已由 macOS Keychain 加密保存）") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("TMDB API Key / Bearer Token（海报、简介与 imdb_id）").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
                            SecureField("输入免费 TMDB Key...", text: $state.tmdbAPIKey)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))

                            Text("OMDb API Key（补充烂番茄 Rotten Tomatoes & Metascore）").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
                            SecureField("输入免费 OMDb Key...", text: $state.omdbAPIKey)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))

                            Text("OpenSubtitles API Key（按哈希 / IMDb 自动匹配中英字幕）").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
                            SecureField("输入免费 OpenSubtitles Key...", text: $state.openSubtitlesAPIKey)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11.5, design: .monospaced))
                        }
                    }

                    // Section 4: IMDb Offline Dataset & Douban/IMDb CSV Import
                    sectionCard(title: "IMDb 离线评分库 & 豆瓣/IMDb 片单导入") {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("IMDb 本地索引：\(state.imdbOfflineCount) 部影片评分")
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(ZReelTheme.doubanGreen)
                                Text("直连 datasets.imdbws.com，断网毫秒查分")
                                    .font(.caption)
                                    .foregroundStyle(ZReelTheme.textMuted)
                            }
                            Spacer()
                            Button(state.isSyncingIMDb ? "同步中 (\(state.imdbSyncProgressRows))..." : "同步离线库") {
                                Task { await state.syncIMDbOfflineDataset() }
                            }
                            .buttonStyle(.bordered)
                            .disabled(state.isSyncingIMDb)
                        }

                        Divider().overlay(ZReelTheme.hairline)

                        HStack {
                            Text("支持导入豆瓣备份 CSV 或 IMDb Export CSV")
                                .font(.caption)
                                .foregroundStyle(ZReelTheme.textSecondary)
                            Spacer()
                            Button("选择 CSV 导入") { state.pickAndImportRatingsCSV() }
                                .buttonStyle(.bordered)
                        }
                    }

                    // Section 5: Cross-Device Cloud Sync (iCloud Drive / WebDAV) & Kodi .nfo
                    sectionCard(title: "跨设备轻量同步 (iCloud Drive / WebDAV) & .nfo 导出") {
                        HStack(spacing: 8) {
                            Text("iCloud Drive 快照同步（仅元数据，不同步视频本体）")
                                .font(.caption)
                                .foregroundStyle(ZReelTheme.textSecondary)
                            Spacer()
                            Button("上传快照") { state.pushICloudSnapshot() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            Button("拉取合并") { state.pullICloudSnapshot() }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }

                        Divider().overlay(ZReelTheme.hairline)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("WebDAV（坚果云 / 群晖 NAS / Nextcloud）")
                                .font(.caption.bold())
                                .foregroundStyle(ZReelTheme.textSecondary)
                            TextField("WebDAV 目录 URL（如 https://dav.jianguoyun.com/dav/ZReel/）", text: $state.webdavURL)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11, design: .monospaced))
                            HStack {
                                TextField("用户名", text: $state.webdavUsername)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11))
                                SecureField("应用密码（Keychain 保存）", text: $state.webdavPassword)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11))
                            }
                            HStack {
                                Button(state.isCloudSyncing ? "同步中..." : "推送至 WebDAV") {
                                    Task { await state.pushWebDAVSnapshot() }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(state.isCloudSyncing)

                                Button("从 WebDAV 拉取合并") {
                                    Task { await state.pullWebDAVSnapshot() }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(state.isCloudSyncing)

                                Spacer()

                                Button("批量导出 Kodi .nfo") {
                                    state.exportAllNFO()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }

                    // Section 6: Privacy, P2P Proxy / Kill-Switch & Touch ID App Lock
                    sectionCard(title: "隐私保护、P2P 代理 (SOCKS5 / Kill-Switch) 与应用锁") {
                        HStack {
                            Toggle("启动应用时启用 \(AppLockService.biometryLabel()) / 系统密码锁定", isOn: $state.appLockEnabled)
                                .toggleStyle(.switch)
                            Spacer()
                            Button("立即锁定") {
                                state.showingSettings = false
                                state.lockNow()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Divider().overlay(ZReelTheme.hairline)

                        VStack(alignment: .leading, spacing: 6) {
                            Text("P2P SOCKS5 代理（重启 Rust 引擎后生效）").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
                            TextField("socks5://127.0.0.1:7890", text: $state.p2pSocksProxy)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11, design: .monospaced))

                            Text("VPN Kill-Switch 网卡绑定（如 utun3，VPN 断开即自动阻断 P2P）").font(.caption).foregroundStyle(ZReelTheme.textSecondary)
                            TextField("留空使用系统默认网卡", text: $state.p2pBindDevice)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11, design: .monospaced))

                            HStack(spacing: 12) {
                                HStack {
                                    Text("下载限速：\(state.p2pDownloadLimitMBps > 0 ? String(format: "%.0f MB/s", state.p2pDownloadLimitMBps) : "不限")")
                                        .font(.caption2.monospaced())
                                        .frame(width: 112, alignment: .leading)
                                    Slider(value: $state.p2pDownloadLimitMBps, in: 0...100, step: 5)
                                        .tint(ZReelTheme.tungsten)
                                }
                                HStack {
                                    Text("上传限速：\(state.p2pUploadLimitMBps > 0 ? String(format: "%.0f MB/s", state.p2pUploadLimitMBps) : "不限")")
                                        .font(.caption2.monospaced())
                                        .frame(width: 112, alignment: .leading)
                                    Slider(value: $state.p2pUploadLimitMBps, in: 0...50, step: 2)
                                        .tint(ZReelTheme.doubanGreen)
                                }
                            }

                            HStack {
                                Toggle("匿名模式（禁用 DHT 与局域网 LSD 广播）", isOn: $state.p2pAnonymousMode)
                                    .toggleStyle(.switch)
                                    .font(.caption)
                                Spacer()
                                Button("应用并重启引擎") {
                                    Task { await state.restartSidecar() }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }

                        Divider().overlay(ZReelTheme.hairline)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("自定义广告拦截域名 / EasyList 规则（每行一个域名，热编译至 WKContentRuleList）")
                                    .font(.caption)
                                    .foregroundStyle(ZReelTheme.textSecondary)
                                Spacer()
                                Button("保存并热编译") {
                                    state.saveCustomAdblockDomains(rawText: adblockDomainsText)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            TextEditor(text: $adblockDomainsText)
                                .font(.system(size: 11, design: .monospaced))
                                .frame(height: 64)
                                .padding(4)
                                .background(ZReelTheme.void, in: RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(ZReelTheme.hairline, lineWidth: 1))
                        }
                        .onAppear {
                            adblockDomainsText = state.customAdblockDomains.joined(separator: "\n")
                        }

                        Divider().overlay(ZReelTheme.hairline)

                        HStack {
                            Text("一键清除内置浏览器所有 Cookie、本地存储与浏览历史")
                                .font(.caption)
                                .foregroundStyle(ZReelTheme.textSecondary)
                            Spacer()
                            Button("清除浏览器数据") {
                                Task { await state.clearBrowserPrivacyData() }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Divider().overlay(ZReelTheme.hairline)

                        HStack {
                            Text("清空当前本地内容库（当前共 \(state.mediaItems.count) 部条目，不删除硬盘视频文件）")
                                .font(.caption)
                                .foregroundStyle(ZReelTheme.textSecondary)
                            Spacer()
                            Button("清空内容库", role: .destructive) {
                                state.clearEntireLibrary()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(state.mediaItems.isEmpty)
                        }
                    }

                    // Section 7: Watched Local Directories
                    sectionCard(title: "本地与外置磁盘目录纳管 (\(state.watchedDirectories.count))") {
                        if state.watchedDirectories.isEmpty {
                            Text("尚未添加本地电影目录，点击下方按钮扫描本地硬盘或外置 SSD。")
                                .font(.caption)
                                .foregroundStyle(ZReelTheme.textMuted)
                        } else {
                            ForEach(state.watchedDirectories) { dir in
                                HStack {
                                    Image(systemName: dir.isMounted ? "externaldrive.fill" : "externaldrive.badge.xmark")
                                        .foregroundStyle(dir.isMounted ? ZReelTheme.doubanGreen : .orange)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(dir.label)
                                                .font(.system(size: 12, weight: .medium))
                                            if !dir.isMounted {
                                                Text("磁盘未连接")
                                                    .font(.caption2)
                                                    .foregroundStyle(.orange)
                                            }
                                        }
                                        Text(dir.path)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(ZReelTheme.textMuted)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Button("重扫") {
                                        state.scanLocalDirectory(URL(fileURLWithPath: dir.path))
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(!dir.isMounted)
                                }
                            }
                        }

                        Button {
                            state.pickAndScanLocalDirectory()
                        } label: {
                            Label("添加并扫描本地文件夹", systemImage: "folder.badge.plus")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(18)
            }
        }
        .frame(width: 600, height: 600)
        .background(ZReelTheme.void)
        .onAppear {
            Task { await state.refreshCacheStats() }
        }
    }

    private func sectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(ZReelTheme.tungsten)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairline, lineWidth: 1))
    }
}
