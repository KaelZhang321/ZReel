import SwiftUI
import ZReelCore

/// Extracted Apple CMS v10 (HLS VOD) / Torznab / RSS / Custom JSON Aggregator Workspace view.
struct AggregatorWorkspaceView: View {
    @Bindable var state: AppState
    @State private var newPluginName: String = ""
    @State private var newPluginKind: FeedPluginKind = .appleCMS
    @State private var newPluginURL: String = ""
    @State private var newPluginKey: String = ""
    @State private var subscriptionInput: String = ""
    @State private var isImportingSubscription: Bool = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                VStack(spacing: 6) {
                    HStack(spacing: 10) {
                        TextField("跨苹果CMS / Torznab / RSS / JSON 插件流式聚合搜索（如 沙丘2 / Dune 2024）...", text: $state.aggregatorQuery)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5))
                            .onSubmit { Task { await state.runAggregatorSearch() } }

                        Picker("排序", selection: $state.aggregatorSort) {
                            ForEach(AggregatorSortOrder.allCases) { order in
                                Text(order.rawValue).tag(order)
                            }
                        }
                        .frame(width: 110)
                        .onChange(of: state.aggregatorSort) { _, newSort in
                            state.aggregatorResults = FeedAggregatorService.sortResults(state.aggregatorResults, by: newSort)
                        }

                        Button {
                            Task { await state.runAggregatorSearch() }
                        } label: {
                            HStack(spacing: 5) {
                                if state.isSearchingAggregator { ProgressView().controlSize(.mini) }
                                Text("流式跨源搜")
                            }
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(ZReelTheme.void)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 7))
                        }
                        .buttonStyle(.plain)
                        .disabled(state.isSearchingAggregator)
                        .help("并发搜索所有已启用源站，快源结果实时先出")
                    }

                    if !state.aggregatorSearchStatus.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: state.isSearchingAggregator ? "dot.radiowaves.left.and.right" : "checkmark.circle.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(state.isSearchingAggregator ? ZReelTheme.tungsten : ZReelTheme.doubanGreen)
                            Text(state.aggregatorSearchStatus)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(ZReelTheme.textSecondary)
                            Spacer()
                            Toggle("M3U8 切片去广告代理", isOn: $state.hlsAdFilterEnabled)
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                                .font(.system(size: 10.5))
                                .help("通过本地 Rust Sidecar 自动过滤 M3U8 切片中插播的广告段落")
                        }
                    }
                }
                .padding(14)
                .background(ZReelTheme.surface)
                .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }

                ScrollView {
                    LazyVStack(spacing: 10) {
                        if state.aggregatorResults.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "antenna.radiowaves.left.and.right")
                                    .font(.system(size: 32))
                                    .foregroundStyle(ZReelTheme.textMuted)
                                Text("在右侧添加苹果 CMS v10 点播源、LibreTV / TVBox JSON 订阅，或 Jackett / Prowlarr (Torznab) 插件后，即可一站式流式聚合搜索、M3U8 去广告秒播与入库。")
                                    .font(.callout)
                                    .foregroundStyle(ZReelTheme.textSecondary)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: 460)
                            }
                            .padding(.top, 70)
                        }

                        ForEach(state.aggregatorResults) { res in
                            HStack(spacing: 12) {
                                if let poster = res.posterURL, !poster.isEmpty {
                                    CachedPosterView(urlString: poster, accentHex: "#E8A849")
                                        .frame(width: 44, height: 62)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(ZReelTheme.hairline, lineWidth: 1))
                                }

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(res.parsed.cleanTitle)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(ZReelTheme.textPrimary)
                                            .lineLimit(1)

                                        if res.sourceType == .hlsStream {
                                            Text(res.episodes.count > 1 ? "HLS · \(res.episodes.count)集" : "HLS 点播")
                                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(Color.cyan.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                                                .foregroundStyle(Color.cyan)
                                        } else {
                                            Text(res.parsed.resolution)
                                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(ZReelTheme.dolbySilver.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                                                .foregroundStyle(ZReelTheme.dolbySilver)
                                        }

                                        if res.parsed.dynamicRange != "SDR" {
                                            Text(res.parsed.dynamicRange)
                                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(ZReelTheme.tungsten.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                                                .foregroundStyle(ZReelTheme.tungsten)
                                        }

                                        Text(res.pluginName)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(ZReelTheme.textMuted)

                                        if let ms = res.latencyMs {
                                            Text("\(ms)ms")
                                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(latencyColor(ms).opacity(0.16), in: Capsule())
                                                .foregroundStyle(latencyColor(ms))
                                        }
                                    }

                                    Text(res.title)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(ZReelTheme.textSecondary)
                                        .lineLimit(1)

                                    if res.sourceType == .hlsStream {
                                        Text("\(res.year.map { "\($0) · " } ?? "")\(res.remarks.isEmpty ? "在线直连流" : res.remarks) · Rust 去广告代理就绪")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(Color.cyan.opacity(0.9))
                                    } else {
                                        Text("体积：\(res.formattedSize) · 做种：\(res.seeders) Seeders · \(res.parsed.videoCodec) · \(res.parsed.audioCodec)")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(ZReelTheme.doubanGreen)
                                    }
                                }
                                Spacer()
                                Button("▶ 秒播") {
                                    state.playAggregatedResult(res)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(res.sourceType == .hlsStream ? Color.cyan : ZReelTheme.tungsten)
                                .foregroundStyle(ZReelTheme.void)
                                .controlSize(.small)
                                .help(res.sourceType == .hlsStream ? "通过 Rust 去广告代理立即硬解播放 HLS 流" : "立即通过 P2P 引擎边下边播")

                                Button("★ 入库") {
                                    state.collectAggregatedResult(res)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .help("收藏至个人片库（若库内已有同名影片则自动附加为备用切换源）")
                            }
                            .padding(12)
                            .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairline, lineWidth: 1))
                        }
                    }
                    .padding(14)
                }
            }

            Divider().overlay(ZReelTheme.hairline)

            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Label("聚合源与订阅管理", systemImage: "puzzlepiece.extension.fill")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(ZReelTheme.tungsten)
                    Spacer()
                    Button {
                        Task { await state.testAllFeedPluginsLatency() }
                    } label: {
                        HStack(spacing: 4) {
                            if state.isProbingPlugins { ProgressView().controlSize(.mini) }
                            Text("批量测活")
                        }
                        .font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(state.isProbingPlugins || state.feedPlugins.isEmpty)
                    .help("并发检测所有源站的 HTTP 响应延迟（ms）")
                }

                // LibreTV / TVBox JSON Subscription Importer
                VStack(alignment: .leading, spacing: 6) {
                    Text("一键导入 LibreTV / TVBox 订阅")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.cyan)
                    TextField("粘贴订阅 JSON URL 或直接粘贴 JSON 文本...", text: $subscriptionInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                    HStack {
                        Button {
                            let raw = subscriptionInput
                            Task {
                                isImportingSubscription = true
                                await state.importFeedSubscription(from: raw)
                                isImportingSubscription = false
                                subscriptionInput = ""
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if isImportingSubscription { ProgressView().controlSize(.mini) }
                                Text("解析导入源站")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.cyan)
                        .foregroundStyle(ZReelTheme.void)
                        .controlSize(.small)
                        .disabled(isImportingSubscription || subscriptionInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()
                        Text("兼容 api_site / sites")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(ZReelTheme.textMuted)
                    }
                }
                .padding(10)
                .background(Color.cyan.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.cyan.opacity(0.28), lineWidth: 1))

                // Single Plugin Form
                VStack(alignment: .leading, spacing: 7) {
                    TextField("插件名称（如 自建点播源 / Prowlarr）", text: $newPluginName)
                        .textFieldStyle(.roundedBorder)
                    Picker("协议类型", selection: $newPluginKind) {
                        ForEach(FeedPluginKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }
                    TextField("接口 URL（苹果CMS api.php / Torznab / RSS）", text: $newPluginURL)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                    SecureField("API Key（可选）", text: $newPluginKey)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                    Button("添加单个插件") {
                        state.addFeedPlugin(name: newPluginName, kind: newPluginKind, endpointURL: newPluginURL, apiKey: newPluginKey)
                        newPluginName = ""
                        newPluginURL = ""
                        newPluginKey = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ZReelTheme.tungsten)
                    .foregroundStyle(ZReelTheme.void)
                    .controlSize(.small)
                }
                .padding(10)
                .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZReelTheme.hairline, lineWidth: 1))

                Divider().overlay(ZReelTheme.hairline)

                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(state.feedPlugins) { plugin in
                            HStack(spacing: 8) {
                                Toggle("", isOn: Binding(
                                    get: { plugin.isEnabled },
                                    set: { _ in state.toggleFeedPlugin(plugin) }
                                ))
                                .toggleStyle(.switch)
                                .labelsHidden()
                                .controlSize(.mini)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(plugin.name)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .lineLimit(1)
                                    Text(plugin.kind.rawValue)
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(ZReelTheme.textMuted)
                                }
                                Spacer()
                                if let ms = state.pluginLatencyMap[plugin.id] {
                                    Text(ms > 0 ? "\(ms)ms" : "超时")
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background((ms > 0 ? latencyColor(ms) : Color.red).opacity(0.16), in: Capsule())
                                        .foregroundStyle(ms > 0 ? latencyColor(ms) : Color.red)
                                }
                                Button {
                                    state.deleteFeedPlugin(plugin)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                        .foregroundStyle(ZReelTheme.textMuted)
                                }
                                .buttonStyle(.plain)
                                .help("删除该聚合源插件")
                            }
                            .padding(8)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }
            }
            .padding(14)
            .frame(width: 336)
            .background(ZReelTheme.surface)
        }
    }

    private func latencyColor(_ ms: Int) -> Color {
        if ms <= 450 { return ZReelTheme.doubanGreen }
        if ms <= 1200 { return ZReelTheme.tungsten }
        return .orange
    }
}
