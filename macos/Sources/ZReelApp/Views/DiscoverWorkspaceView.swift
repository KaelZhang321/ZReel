import SwiftUI
import ZReelCore

/// Independent zero-API-key Trending Discover view (Douban Hot Movies/TV + Bangumi Daily Calendar).
/// Strictly separated from the user's personal cinema library.
struct DiscoverWorkspaceView: View {
    @Bindable var state: AppState
    @State private var filterText: String = ""

    private var visibleCards: [TrendingMediaCard] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return state.trendingCards }
        return state.trendingCards.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.originalTitle.localizedCaseInsensitiveContains(q)
                || $0.sourceBadge.localizedCaseInsensitiveContains(q)
        }
    }

    private var currentDoubanTags: [String] {
        switch state.trendingCategory {
        case .doubanMovies: return TrendingDiscoverService.doubanMovieTags
        case .doubanTV: return TrendingDiscoverService.doubanTVTags
        case .bangumiToday: return []
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        ForEach(TrendingCategory.allCases) { cat in
                            let active = state.trendingCategory == cat
                            Button {
                                Task { await state.loadTrending(category: cat) }
                            } label: {
                                Label(cat.rawValue, systemImage: cat.systemImage)
                                    .font(.system(size: 11.5, weight: active ? .bold : .medium))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(active ? ZReelTheme.tungsten.opacity(0.2) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(active ? ZReelTheme.tungsten.opacity(0.5) : ZReelTheme.hairline, lineWidth: 1))
                                    .foregroundStyle(active ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Spacer()

                    TextField("筛选当前榜单...", text: $filterText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5))
                        .frame(width: 180)

                    Button {
                        Task { await state.loadTrending(forceRefresh: true) }
                    } label: {
                        HStack(spacing: 4) {
                            if state.isLoadingTrending { ProgressView().controlSize(.mini) }
                            Image(systemName: "arrow.clockwise")
                            Text("刷新")
                        }
                        .font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(state.isLoadingTrending)
                }

                if !currentDoubanTags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(currentDoubanTags, id: \.self) { tag in
                                let active = state.trendingDoubanTag == tag
                                Button(tag) {
                                    Task { await state.loadTrending(tag: tag) }
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 10.5, weight: active ? .bold : .medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(active ? ZReelTheme.doubanGreen.opacity(0.2) : Color.white.opacity(0.05), in: Capsule())
                                .overlay(Capsule().stroke(active ? ZReelTheme.doubanGreen.opacity(0.55) : ZReelTheme.hairline, lineWidth: 1))
                                .foregroundStyle(active ? ZReelTheme.doubanGreen : ZReelTheme.textSecondary)
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .background(ZReelTheme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }

            if state.isLoadingTrending && state.trendingCards.isEmpty {
                VStack(spacing: 12) {
                    ProgressView().tint(ZReelTheme.tungsten)
                    Text("正在拉取 \(state.trendingCategory.rawValue)...")
                        .font(.callout)
                        .foregroundStyle(ZReelTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = state.trendingErrorMessage, state.trendingCards.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 28))
                        .foregroundStyle(ZReelTheme.tungsten)
                    Text(err)
                        .font(.callout)
                        .foregroundStyle(ZReelTheme.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    Button("重试加载") {
                        Task { await state.loadTrending(forceRefresh: true) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ZReelTheme.tungsten)
                    .foregroundStyle(ZReelTheme.void)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 158, maximum: 200), spacing: 14)],
                        spacing: 16
                    ) {
                        ForEach(visibleCards) { card in
                            trendingCardView(card)
                        }
                    }
                    .padding(18)
                }
            }
        }
        .background(ZReelTheme.void)
        .task {
            if state.trendingCards.isEmpty {
                await state.loadTrending()
            }
        }
    }

    private func trendingCardView(_ card: TrendingMediaCard) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                CachedPosterView(urlString: card.posterURL, accentHex: "#E8A849")
                    .aspectRatio(2 / 3, contentMode: .fill)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairline, lineWidth: 1))

                if let score = card.score {
                    Text(String(format: "★ %.1f", score))
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(ZReelTheme.void.opacity(0.86), in: Capsule())
                        .overlay(Capsule().stroke(ZReelTheme.tungsten.opacity(0.55), lineWidth: 1))
                        .foregroundStyle(ZReelTheme.tungsten)
                        .padding(7)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(card.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ZReelTheme.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 4) {
                    Text(card.sourceBadge)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(ZReelTheme.doubanGreen)
                        .lineLimit(1)
                    if let y = card.year {
                        Text("· \(y)")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(ZReelTheme.textMuted)
                    }
                }
            }

            HStack(spacing: 6) {
                Button {
                    state.searchTrendingInAggregator(card)
                } label: {
                    Label("搜片源", systemImage: "magnifyingglass")
                        .font(.system(size: 10.5, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(ZReelTheme.void)
                }
                .buttonStyle(.plain)
                .help("一键切换至聚合源搜索《\(card.title)》")

                Button {
                    Task { await state.addTrendingCardToWanted(card) }
                } label: {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 10.5))
                        .frame(width: 28, height: 24)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
                        .foregroundStyle(ZReelTheme.doubanGreen)
                }
                .buttonStyle(.plain)
                .help("将《\(card.title)》加入放映室「想看」片单（自动补全详情与封面）")
            }
        }
        .padding(9)
        .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(ZReelTheme.hairline, lineWidth: 1))
    }
}
