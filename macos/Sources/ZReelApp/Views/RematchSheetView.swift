import SwiftUI
import ZReelCore

/// Low-Confidence Manual Rematch Inbox modal: searches TMDB Top-3 candidates or binds IMDb ID / Douban URL directly.
struct RematchSheetView: View {
    @Bindable var state: AppState
    let media: MediaItem

    @State private var searchQuery: String
    @State private var titleInput: String
    @State private var yearInput: String
    @State private var imdbInput: String
    @State private var doubanInput: String
    @State private var candidates: [TMDBSearchCandidate] = []
    @State private var isSearching = false
    @State private var errorHint: String?

    init(state: AppState, media: MediaItem) {
        self.state = state
        self.media = media
        _searchQuery = State(initialValue: media.title)
        _titleInput = State(initialValue: media.title)
        _yearInput = State(initialValue: String(media.releaseYear))
        _imdbInput = State(initialValue: media.imdbId ?? "")
        _doubanInput = State(initialValue: media.doubanId ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label("片名人工纠偏收件箱 · 置信度 \(media.matchConfidence)%", systemImage: "wand.and.stars")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(ZReelTheme.tungsten)
                    Text(media.originalTitle)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(ZReelTheme.textMuted)
                        .lineLimit(1)
                }
                Spacer()
                Button("取消") { state.rematchTargetMedia = nil }
                    .buttonStyle(.bordered)
            }
            .padding(16)
            .background(ZReelTheme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // TMDB Top-3 Candidate Search
                    VStack(alignment: .leading, spacing: 8) {
                        Text("方式 1：TMDB 候选一键绑定")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(ZReelTheme.tungsten)
                        HStack {
                            TextField("输入中英文片名搜索 TMDB...", text: $searchQuery)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { Task { await runTMDBSearch() } }
                            Button(isSearching ? "搜索中..." : "搜候选") {
                                Task { await runTMDBSearch() }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(ZReelTheme.tungsten)
                            .foregroundStyle(ZReelTheme.void)
                            .disabled(isSearching)
                        }

                        if let errorHint {
                            Text(errorHint)
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }

                        ForEach(candidates.prefix(3)) { cand in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(cand.title)
                                            .font(.system(size: 13, weight: .semibold))
                                        if let y = cand.releaseYear {
                                            Text("(\(y))")
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundStyle(ZReelTheme.textSecondary)
                                        }
                                        Text("匹配 \(cand.confidenceScore)%")
                                            .font(.system(size: 10, design: .monospaced))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(ZReelTheme.doubanGreen.opacity(0.16), in: Capsule())
                                            .foregroundStyle(ZReelTheme.doubanGreen)
                                    }
                                    Text(cand.overview.isEmpty ? cand.originalTitle : cand.overview)
                                        .font(.caption)
                                        .foregroundStyle(ZReelTheme.textSecondary)
                                        .lineLimit(2)
                                }
                                Spacer()
                                Button("选择此片") {
                                    state.applyManualRematch(
                                        for: media,
                                        title: cand.title,
                                        originalTitle: cand.originalTitle,
                                        year: cand.releaseYear ?? media.releaseYear,
                                        imdbId: imdbInput,
                                        doubanURLOrId: doubanInput,
                                        tmdbCandidate: cand
                                    )
                                }
                                .buttonStyle(.bordered)
                            }
                            .padding(10)
                            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(14)
                    .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairline, lineWidth: 1))

                    // Manual Direct Binding (Title / IMDb ID / Douban URL)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("方式 2：手动填写片名 / IMDb ID / 豆瓣链接")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(ZReelTheme.tungsten)

                        HStack {
                            TextField("片名", text: $titleInput)
                                .textFieldStyle(.roundedBorder)
                            TextField("年份", text: $yearInput)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 80)
                        }
                        TextField("IMDb ID（例如 tt15239678）", text: $imdbInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                        TextField("豆瓣链接或 ID（例如 https://movie.douban.com/subject/35603727/）", text: $doubanInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))

                        HStack {
                            Spacer()
                            Button("保存并标记已确认") {
                                state.applyManualRematch(
                                    for: media,
                                    title: titleInput,
                                    originalTitle: media.originalTitle,
                                    year: Int(yearInput) ?? media.releaseYear,
                                    imdbId: imdbInput,
                                    doubanURLOrId: doubanInput
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(ZReelTheme.tungsten)
                            .foregroundStyle(ZReelTheme.void)
                        }
                    }
                    .padding(14)
                    .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairline, lineWidth: 1))
                }
                .padding(16)
            }
        }
        .frame(width: 560, height: 500)
        .background(ZReelTheme.void)
    }

    private func runTMDBSearch() async {
        let client = TMDBClient(apiKey: state.tmdbAPIKey)
        guard client.isConfigured else {
            errorHint = "尚未填写 TMDB API Key，请先在暗房设置中配置，或直接使用下方方式 2 手动绑定。"
            return
        }
        isSearching = true
        errorHint = nil
        defer { isSearching = false }
        do {
            candidates = try await client.searchMulti(query: searchQuery, targetYear: Int(yearInput), preferredType: media.mediaType)
            if candidates.isEmpty { errorHint = "未找到匹配候选，请尝试更换英文原名。" }
        } catch {
            errorHint = error.localizedDescription
        }
    }
}
