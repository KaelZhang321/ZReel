import SwiftUI
import ZReelCore

/// Rename & Rematch modal: lets users rename any misidentified movie/series and immediately
/// auto-rematch via Douban (CN) + IMDb (EN) + optional TMDB, or pick directly from live search candidates.
struct RematchSheetView: View {
    @Bindable var state: AppState
    let media: MediaItem

    @State private var titleInput: String
    @State private var yearInput: String
    @State private var mediaTypeInput: MediaType
    @State private var imdbInput: String
    @State private var doubanInput: String
    @State private var doubanCandidates: [DoubanEnrichedMetadata] = []
    @State private var imdbCandidates: [IMDbSearchCandidate] = []
    @State private var candidates: [TMDBSearchCandidate] = []
    @State private var isSearching = false
    @State private var isApplying = false
    @State private var errorHint: String?
    @State private var folderBreadcrumb: [String] = []
    @State private var folderSuggestions: [(raw: String, clean: String, year: Int?)] = []
    @State private var resolved115FileName: String?
    @State private var isLoading115Folder = false

    init(state: AppState, media: MediaItem) {
        self.state = state
        self.media = media
        let rawInitial = media.title.hasPrefix("待识别磁力") ? "" : media.title
        let cleaned = MediaFilenameParser.parse(rawInitial).cleanTitle
        let initialTitle = cleaned.isEmpty ? rawInitial : cleaned
        let currentYear = Calendar.current.component(.year, from: Date())
        let yearStr = (media.releaseYear >= 1900 && media.releaseYear < currentYear) ? String(media.releaseYear) : ""
        _titleInput = State(initialValue: initialTitle)
        _yearInput = State(initialValue: yearStr)
        _mediaTypeInput = State(initialValue: media.episodes.isEmpty ? media.mediaType : .tv)
        _imdbInput = State(initialValue: media.imdbId ?? "")
        _doubanInput = State(initialValue: media.doubanId ?? "")
    }

    private var sourceFilenameHint: String {
        if let resolved115FileName, !resolved115FileName.isEmpty {
            return resolved115FileName
        }
        if let firstEp = media.episodes.first, !firstEp.title.isEmpty {
            return firstEp.title
        }
        if media.overview.hasPrefix("来自 115") || media.overview.hasPrefix("本地目录") {
            return media.overview
        }
        return media.originalTitle.isEmpty ? media.title : media.originalTitle
    }

    private var has115Source: Bool {
        media.sources.contains(where: { $0.sourceType == .cloud115 })
            || media.episodes.contains(where: { $0.sourceType == .cloud115 })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Label("修改片名 & 重新匹配 · 当前置信度 \(media.matchConfidence)%", systemImage: "wand.and.stars")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(ZReelTheme.tungsten)
                    Text(sourceFilenameHint)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(ZReelTheme.textMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("取消") { state.rematchTargetMedia = nil }
                    .buttonStyle(.bordered)
            }
            .padding(16)
            .background(ZReelTheme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Section 0: 115 Folder Context Helper (when available)
                    if isLoading115Folder || !folderBreadcrumb.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "folder.fill.badge.gearshape")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.cyan)
                                Text("115 文件夹路径参考")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundStyle(.cyan)
                                Spacer()
                                if isLoading115Folder {
                                    ProgressView().controlSize(.mini)
                                }
                            }

                            if !folderBreadcrumb.isEmpty {
                                Text(folderBreadcrumb.joined(separator: "  /  "))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(ZReelTheme.textSecondary)
                                    .lineLimit(2)
                                    .textSelection(.enabled)
                            }

                            if !folderSuggestions.isEmpty {
                                FlowLayout(spacing: 6, rowSpacing: 6) {
                                    ForEach(Array(folderSuggestions.prefix(3).enumerated()), id: \.offset) { _, sug in
                                        Button {
                                            titleInput = sug.clean
                                            if let y = sug.year {
                                                yearInput = String(y)
                                            }
                                            Task { await runUnifiedSearch() }
                                        } label: {
                                            HStack(spacing: 4) {
                                                Image(systemName: "arrow.turn.down.right")
                                                    .font(.system(size: 9.5))
                                                Text("采用目录名：\(sug.clean)\(sug.year.map { " (\($0))" } ?? "")")
                                                    .font(.system(size: 11, weight: .semibold))
                                            }
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4.5)
                                            .background(Color.cyan.opacity(0.16), in: Capsule())
                                            .overlay(Capsule().stroke(Color.cyan.opacity(0.45), lineWidth: 1))
                                            .foregroundStyle(.cyan)
                                        }
                                        .buttonStyle(.plain)
                                        .help("将 115 文件夹名填入片名框并立即搜索豆瓣/IMDb 候选")
                                    }

                                    if let primary = folderSuggestions.first {
                                        Button {
                                            titleInput = primary.clean
                                            if let y = primary.year {
                                                yearInput = String(y)
                                            }
                                            isApplying = true
                                            Task {
                                                await state.renameAndAutoRematch(
                                                    for: media,
                                                    newTitle: primary.clean,
                                                    newYear: primary.year ?? Int(yearInput.trimmingCharacters(in: .whitespaces)),
                                                    newMediaType: mediaTypeInput,
                                                    imdbId: nil,
                                                    doubanURLOrId: nil
                                                )
                                                isApplying = false
                                            }
                                        } label: {
                                            HStack(spacing: 4) {
                                                Image(systemName: "sparkles")
                                                    .font(.system(size: 9.5))
                                                Text("一键按「\(primary.clean)」改名并匹配")
                                                    .font(.system(size: 11, weight: .bold))
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 4.5)
                                            .background(ZReelTheme.tungsten, in: Capsule())
                                            .foregroundStyle(ZReelTheme.void)
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isApplying)
                                    }
                                }
                            }
                        }
                        .padding(12)
                        .background(Color.cyan.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.cyan.opacity(0.28), lineWidth: 1))
                    }

                    // Section 1: Rename + One-click Auto Rematch OR Search Candidates
                    VStack(alignment: .leading, spacing: 10) {
                        Text("步骤 1：修改为正确片名（支持中/英文）")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(ZReelTheme.tungsten)

                        HStack(spacing: 8) {
                            TextField("输入正确片名，如：不死法医、权力的游戏、初吻...", text: $titleInput)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { Task { await runUnifiedSearch() } }
                            TextField("年份(可选)", text: $yearInput)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 82)
                            Picker("", selection: $mediaTypeInput) {
                                Text("电影").tag(MediaType.movie)
                                Text("剧集").tag(MediaType.tv)
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 106)
                        }

                        HStack(spacing: 8) {
                            Button {
                                isApplying = true
                                Task {
                                    await state.renameAndAutoRematch(
                                        for: media,
                                        newTitle: titleInput,
                                        newYear: Int(yearInput.trimmingCharacters(in: .whitespaces)),
                                        newMediaType: mediaTypeInput,
                                        imdbId: nil,
                                        doubanURLOrId: nil
                                    )
                                    isApplying = false
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    if isApplying {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "sparkles")
                                    }
                                    Text(isApplying ? "正在匹配..." : "改名并自动重新匹配（豆瓣 + IMDb）")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(ZReelTheme.tungsten)
                            .foregroundStyle(ZReelTheme.void)
                            .disabled(isApplying || isSearching || titleInput.trimmingCharacters(in: .whitespaces).isEmpty)

                            Button(isSearching ? "搜索中..." : "先搜候选再挑选") {
                                Task { await runUnifiedSearch() }
                            }
                            .buttonStyle(.bordered)
                            .disabled(isSearching || isApplying || titleInput.trimmingCharacters(in: .whitespaces).isEmpty)

                            Spacer()
                        }

                        Text("提示：直接点「改名并自动重新匹配」会清除旧的错误海报与评分，立即按新片名重新抓取；若存在同名翻拍/多版本，可点「先搜候选再挑选」。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(ZReelTheme.textMuted)
                    }
                    .padding(14)
                    .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairline, lineWidth: 1))

                    // Section 2: Unified Douban + IMDb + TMDB Candidate Picker
                    if isSearching || errorHint != nil || !doubanCandidates.isEmpty || !imdbCandidates.isEmpty || !candidates.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("候选结果（豆瓣中文 + IMDb 免 Key\(state.tmdbAPIKey.isEmpty ? "" : " + TMDB")）")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(ZReelTheme.tungsten)
                                Spacer()
                                if isSearching {
                                    ProgressView().controlSize(.small)
                                }
                            }

                            if let errorHint {
                                Text(errorHint)
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }

                            ForEach(doubanCandidates.prefix(5)) { cand in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text("豆瓣")
                                                .font(.system(size: 9.5, weight: .black))
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 1.5)
                                                .background(ZReelTheme.doubanGreen, in: RoundedRectangle(cornerRadius: 3))
                                                .foregroundStyle(ZReelTheme.void)
                                            Text(cand.title)
                                                .font(.system(size: 13, weight: .semibold))
                                            if let y = cand.releaseYear {
                                                Text("(\(y))")
                                                    .font(.system(size: 11, design: .monospaced))
                                                    .foregroundStyle(ZReelTheme.textSecondary)
                                            }
                                            Text(cand.mediaType == .tv ? "剧集" : "电影")
                                                .font(.system(size: 9.5, weight: .medium))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.white.opacity(0.08), in: Capsule())
                                                .foregroundStyle(ZReelTheme.textSecondary)
                                        }
                                        Text("豆瓣 ID \(cand.doubanId)\(cand.subTitle.isEmpty ? "" : " · " + cand.subTitle)")
                                            .font(.caption)
                                            .foregroundStyle(ZReelTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Button("选择补全") {
                                        isApplying = true
                                        Task {
                                            await state.applyDoubanCandidateRematch(for: media, candidate: cand)
                                            isApplying = false
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(isApplying)
                                }
                                .padding(10)
                                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                            }

                            ForEach(imdbCandidates.prefix(4)) { cand in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text("IMDb")
                                                .font(.system(size: 9.5, weight: .black))
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 1.5)
                                                .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 3))
                                                .foregroundStyle(ZReelTheme.void)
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
                                        Text("\(cand.id)\(cand.starring.isEmpty ? "" : " · 主演：" + cand.starring.prefix(3).joined(separator: " / "))")
                                            .font(.caption)
                                            .foregroundStyle(ZReelTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Button("选择补全") {
                                        isApplying = true
                                        Task {
                                            await state.applyIMDbCandidateRematch(for: media, candidate: cand)
                                            isApplying = false
                                        }
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(isApplying)
                                }
                                .padding(10)
                                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                            }

                            ForEach(candidates.prefix(3)) { cand in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text("TMDB")
                                                .font(.system(size: 9.5, weight: .black))
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 1.5)
                                                .background(Color.cyan, in: RoundedRectangle(cornerRadius: 3))
                                                .foregroundStyle(ZReelTheme.void)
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
                                    .disabled(isApplying)
                                }
                                .padding(10)
                                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                        .padding(14)
                        .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairline, lineWidth: 1))
                    }

                    // Section 3: Direct ID Binding or Offline Save
                    VStack(alignment: .leading, spacing: 10) {
                        Text("高级：直接绑定 IMDb ID / 豆瓣链接，或仅修改名称不联网")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(ZReelTheme.textSecondary)

                        TextField("IMDb ID（例如 tt3487382）", text: $imdbInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                        TextField("豆瓣链接或 ID（例如 https://movie.douban.com/subject/25884509/）", text: $doubanInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))

                        HStack {
                            Button("仅保存名称/ID（不联网）") {
                                state.applyManualRematch(
                                    for: media,
                                    title: titleInput,
                                    originalTitle: media.originalTitle,
                                    year: Int(yearInput) ?? media.releaseYear,
                                    imdbId: imdbInput,
                                    doubanURLOrId: doubanInput
                                )
                            }
                            .buttonStyle(.bordered)

                            Spacer()

                            if !imdbInput.trimmingCharacters(in: .whitespaces).isEmpty || !doubanInput.trimmingCharacters(in: .whitespaces).isEmpty {
                                Button("按填写的 ID 重新抓取海报与评分") {
                                    isApplying = true
                                    Task {
                                        await state.renameAndAutoRematch(
                                            for: media,
                                            newTitle: titleInput,
                                            newYear: Int(yearInput.trimmingCharacters(in: .whitespaces)),
                                            newMediaType: mediaTypeInput,
                                            imdbId: imdbInput,
                                            doubanURLOrId: doubanInput
                                        )
                                        isApplying = false
                                    }
                                }
                                .buttonStyle(.bordered)
                                .disabled(isApplying)
                            }
                        }
                    }
                    .padding(14)
                    .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairline, lineWidth: 1))
                }
                .padding(16)
            }
        }
        .frame(width: 620, height: 600)
        .background(ZReelTheme.void)
        .task(id: media.id) {
            guard has115Source else { return }
            isLoading115Folder = true
            let result = await state.fetch115FolderSuggestions(for: media)
            folderBreadcrumb = result.breadcrumb
            folderSuggestions = result.suggestedTitles
            resolved115FileName = result.fileName
            isLoading115Folder = false
        }
    }

    private func runUnifiedSearch() async {
        let q = titleInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        errorHint = nil
        defer { isSearching = false }

        let targetYear = Int(yearInput.trimmingCharacters(in: .whitespaces))
        let preferredType = mediaTypeInput
        let apiKey = state.tmdbAPIKey

        // Query Douban (Chinese/EN) + IMDb + optional TMDB concurrently
        async let doubanTask = DoubanSyncService.shared.searchCandidates(
            query: q,
            targetYear: targetYear,
            preferredType: preferredType
        )
        async let imdbTask: [IMDbSearchCandidate] = {
            (try? await IMDbLookupService.searchTitles(
                query: q,
                targetYear: targetYear,
                preferredType: preferredType
            )) ?? []
        }()
        async let tmdbTask: [TMDBSearchCandidate] = {
            guard !apiKey.isEmpty else { return [] }
            let client = TMDBClient(apiKey: apiKey)
            return (try? await client.searchMulti(query: q, targetYear: targetYear, preferredType: preferredType)) ?? []
        }()

        let (douban, imdb, tmdb) = await (doubanTask, imdbTask, tmdbTask)
        self.doubanCandidates = douban
        self.imdbCandidates = imdb
        self.candidates = tmdb

        if douban.isEmpty && imdb.isEmpty && tmdb.isEmpty {
            errorHint = "未找到匹配候选，请尝试更换简短中文名或英文原名（如 Forever），或直接粘贴豆瓣链接/IMDb ID。"
        }
    }
}
