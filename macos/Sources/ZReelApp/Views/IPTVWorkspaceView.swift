import SwiftUI
import ZReelCore

/// Native IPTV Live TV workspace with M3U/M3U8 subscription import, grouping, favorites, and XMLTV EPG guide.
struct IPTVWorkspaceView: View {
    @Bindable var state: AppState
    @State private var m3uInput: String = ""
    @State private var epgURLInput: String = ""
    @State private var searchText: String = ""
    @State private var selectedGroup: String = "全部"
    @State private var favoritesOnly: Bool = false

    private var allGroups: [String] {
        let groups = Array(Set(state.iptvChannels.map(\.groupTitle))).sorted()
        return ["全部"] + groups
    }

    private var filteredChannels: [IPTVChannel] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return state.iptvChannels.filter { ch in
            if favoritesOnly && !ch.isFavorite { return false }
            if selectedGroup != "全部" && ch.groupTitle != selectedGroup { return false }
            if !q.isEmpty {
                return ch.name.localizedCaseInsensitiveContains(q)
                    || ch.groupTitle.localizedCaseInsensitiveContains(q)
            }
            return true
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    HStack(spacing: 10) {
                        TextField("搜索直播频道（如 CCTV / 卫视 / 体育）...", text: $searchText)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))

                        Toggle("仅看收藏", isOn: $favoritesOnly)
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .font(.system(size: 11))

                        Text("共 \(filteredChannels.count) / \(state.iptvChannels.count) 台")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(ZReelTheme.textMuted)
                    }

                    if allGroups.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(allGroups, id: \.self) { grp in
                                    let active = selectedGroup == grp
                                    Button(grp) {
                                        selectedGroup = grp
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10.5, weight: active ? .bold : .medium))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(active ? Color.cyan.opacity(0.2) : Color.white.opacity(0.05), in: Capsule())
                                    .foregroundStyle(active ? Color.cyan : ZReelTheme.textSecondary)
                                }
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
                .background(ZReelTheme.surface)
                .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }

                if filteredChannels.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "tv.and.mediabox")
                            .font(.system(size: 32))
                            .foregroundStyle(ZReelTheme.textMuted)
                        Text(state.iptvChannels.isEmpty
                             ? "在右侧导入 .m3u / .m3u8 直播订阅链接或粘贴频道文本，即可在原生剧场流畅观看 IPTV 直播。"
                             : "当前筛选条件下没有匹配的频道")
                            .font(.callout)
                            .foregroundStyle(ZReelTheme.textSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 420)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 250, maximum: 340), spacing: 10)],
                            spacing: 10
                        ) {
                            ForEach(filteredChannels) { ch in
                                channelCard(ch)
                            }
                        }
                        .padding(14)
                    }
                }
            }

            Divider().overlay(ZReelTheme.hairline)

            VStack(alignment: .leading, spacing: 12) {
                Label("IPTV 订阅与 EPG 节目单", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(Color.cyan)

                VStack(alignment: .leading, spacing: 7) {
                    Text("导入 M3U / M3U8 频道源")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ZReelTheme.textPrimary)
                    TextField("粘贴 M3U 链接或直接粘贴 #EXTM3U 文本...", text: $m3uInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                    HStack {
                        Button {
                            let raw = m3uInput
                            Task {
                                await state.importIPTV(from: raw)
                                m3uInput = ""
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if state.isLoadingIPTV { ProgressView().controlSize(.mini) }
                                Text("解析导入频道")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.cyan)
                        .foregroundStyle(ZReelTheme.void)
                        .controlSize(.small)
                        .disabled(state.isLoadingIPTV || m3uInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        if !state.iptvChannels.isEmpty {
                            Button("清空") {
                                state.clearAllIPTVChannels()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
                .padding(10)
                .background(Color.cyan.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.cyan.opacity(0.28), lineWidth: 1))

                VStack(alignment: .leading, spacing: 7) {
                    Text("XMLTV EPG 电子节目单（可选）")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ZReelTheme.tungsten)
                    TextField("输入 XMLTV .xml 节目单链接...", text: $epgURLInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                    Button {
                        Task { await state.loadIPTVEPG(from: epgURLInput) }
                    } label: {
                        HStack(spacing: 4) {
                            if state.isLoadingEPG { ProgressView().controlSize(.mini) }
                            Text("同步 EPG 节目单")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(state.isLoadingEPG || epgURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if !state.iptvEPGMap.isEmpty {
                        Text("已载入 EPG：覆盖 \(state.iptvEPGMap.count) 个频道节目表")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(ZReelTheme.doubanGreen)
                    }
                }
                .padding(10)
                .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZReelTheme.hairline, lineWidth: 1))

                Text("版权中立：ZReel 不内置任何电视台流地址，仅解析并硬解播放用户自行导入的 M3U 订阅与 XMLTV EPG。")
                    .font(.caption2)
                    .foregroundStyle(ZReelTheme.textMuted)

                Spacer()
            }
            .padding(14)
            .frame(width: 320)
            .background(ZReelTheme.surface)
        }
        .onAppear {
            if epgURLInput.isEmpty {
                epgURLInput = state.iptvEPGURL
            }
        }
    }

    private func channelCard(_ ch: IPTVChannel) -> some View {
        let epg = IPTVService.currentAndNextProgram(for: ch, in: state.iptvEPGMap)
        return HStack(spacing: 10) {
            if let logo = ch.logoURL, !logo.isEmpty {
                CachedPosterView(urlString: logo, accentHex: "#38BDF8")
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(ZReelTheme.hairline, lineWidth: 1))
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.cyan.opacity(0.14))
                    .frame(width: 40, height: 40)
                    .overlay(Image(systemName: "tv").foregroundStyle(Color.cyan))
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(ch.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(ZReelTheme.textPrimary)
                        .lineLimit(1)
                    Text(ch.groupTitle)
                        .font(.system(size: 9, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.white.opacity(0.06), in: Capsule())
                        .foregroundStyle(ZReelTheme.textMuted)
                }

                if let cur = epg.current {
                    Text("正在播出：\(cur.title)")
                        .font(.system(size: 10))
                        .foregroundStyle(ZReelTheme.doubanGreen)
                        .lineLimit(1)
                } else {
                    Text(ch.streamURL)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(ZReelTheme.textMuted)
                        .lineLimit(1)
                }
                if let next = epg.next {
                    Text("即将播出：\(next.title)")
                        .font(.system(size: 9.5))
                        .foregroundStyle(ZReelTheme.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            Button {
                state.toggleIPTVFavorite(ch)
            } label: {
                Image(systemName: ch.isFavorite ? "star.fill" : "star")
                    .font(.system(size: 11))
                    .foregroundStyle(ch.isFavorite ? ZReelTheme.tungsten : ZReelTheme.textMuted)
            }
            .buttonStyle(.plain)
            .help(ch.isFavorite ? "取消收藏频道" : "收藏频道")

            Button("▶") {
                state.playIPTVChannel(ch)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.cyan)
            .foregroundStyle(ZReelTheme.void)
            .controlSize(.small)
            .help("在影院剧场直播观看 \(ch.name)")
        }
        .padding(10)
        .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairline, lineWidth: 1))
    }
}
