import SwiftUI
import ZReelCore

/// Extracted Torznab / RSS / Custom JSON Aggregator Workspace view.
struct AggregatorWorkspaceView: View {
    @Bindable var state: AppState
    @State private var newPluginName: String = ""
    @State private var newPluginKind: FeedPluginKind = .torznab
    @State private var newPluginURL: String = ""
    @State private var newPluginKey: String = ""

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    TextField("跨 Torznab / RSS / JSON 插件聚合搜索影片（如 Dune 2024 2160p）...", text: $state.aggregatorQuery)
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
                            Text("跨源搜索")
                        }
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(ZReelTheme.void)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .disabled(state.isSearchingAggregator)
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
                                Text("在右侧添加 Jackett / Prowlarr (Torznab)、RSS 或 JSON 订阅源后，即可一站式跨站搜索与追剧。")
                                    .font(.callout)
                                    .foregroundStyle(ZReelTheme.textSecondary)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: 420)
                            }
                            .padding(.top, 70)
                        }

                        ForEach(state.aggregatorResults) { res in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(res.parsed.cleanTitle)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(ZReelTheme.textPrimary)
                                        Text(res.parsed.resolution)
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(ZReelTheme.dolbySilver.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                                            .foregroundStyle(ZReelTheme.dolbySilver)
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
                                    }
                                    Text(res.title)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(ZReelTheme.textSecondary)
                                        .lineLimit(1)
                                    Text("体积：\(res.formattedSize) · 做种：\(res.seeders) Seeders · \(res.parsed.videoCodec) · \(res.parsed.audioCodec)")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(ZReelTheme.doubanGreen)
                                }
                                Spacer()
                                Button("▶ 秒播") {
                                    if res.uri.lowercased().hasPrefix("magnet:?") {
                                        state.playMagnetURI(res.uri)
                                    } else if let url = URL(string: res.uri) {
                                        state.playRemoteTorrentURL(url)
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(ZReelTheme.tungsten)
                                .foregroundStyle(ZReelTheme.void)
                                .controlSize(.small)

                                Button("★ 入库") {
                                    state.collectAggregatedResult(res)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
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

            VStack(alignment: .leading, spacing: 12) {
                Label("聚合源插件配置", systemImage: "puzzlepiece.extension.fill")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(ZReelTheme.tungsten)

                VStack(alignment: .leading, spacing: 7) {
                    TextField("插件名称（如 My Prowlarr）", text: $newPluginName)
                        .textFieldStyle(.roundedBorder)
                    Picker("协议类型", selection: $newPluginKind) {
                        ForEach(FeedPluginKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }
                    TextField("接口 URL（Torznab / RSS / JSON）", text: $newPluginURL)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                    SecureField("API Key（可选）", text: $newPluginKey)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                    Button("添加插件") {
                        state.addFeedPlugin(name: newPluginName, kind: newPluginKind, endpointURL: newPluginURL, apiKey: newPluginKey)
                        newPluginName = ""
                        newPluginURL = ""
                        newPluginKey = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ZReelTheme.tungsten)
                    .foregroundStyle(ZReelTheme.void)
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
                                    Text(plugin.kind.rawValue)
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(ZReelTheme.textMuted)
                                }
                                Spacer()
                                Button {
                                    state.deleteFeedPlugin(plugin)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                        .foregroundStyle(ZReelTheme.textMuted)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(8)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
                        }
                    }
                }
            }
            .padding(14)
            .frame(width: 320)
            .background(ZReelTheme.surface)
        }
    }
}
