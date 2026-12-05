import AppKit
import SwiftUI
import ZReelCore

/// Top-3 IMDb candidate disambiguation sheet presented when a magnet's parsed title has < 85% match confidence
/// (e.g. remakes, short titles, or missing release year), letting the user confirm before saving into the library.
struct IMDbConfirmCandidateSheetView: View {
    @Bindable var state: AppState
    let pending: PendingMagnetIMDbConfirmation
    @State private var refineQuery: String = ""
    @State private var displayedCandidates: [IMDbSearchCandidate] = []
    @State private var isRefining: Bool = false

    private var activeCandidates: [IMDbSearchCandidate] {
        displayedCandidates.isEmpty ? pending.candidates : displayedCandidates
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("确认 IMDb 匹配影片 · 置信度需人工复核", systemImage: "sparkles.rectangle.stack")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(ZReelTheme.tungsten)
                Spacer()
                Button("取消") {
                    state.pendingIMDbConfirmation = nil
                }
                .buttonStyle(.plain)
                .foregroundStyle(ZReelTheme.textSecondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("解析自磁力：\(pending.parsed.cleanTitle)\(pending.parsed.releaseYear.map { " (\($0))" } ?? "")")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(ZReelTheme.textPrimary)
                Text("\(pending.parsed.resolution) · \(pending.parsed.dynamicRange) · \(pending.parsed.videoCodec) · \(pending.parsed.audioCodec)\(pending.parsed.hasZhSub ? " · 中字" : "")\(pending.fileSize > 0 ? " · " + ByteCountFormatter.string(fromByteCount: pending.fileSize, countStyle: .file) : "")")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(ZReelTheme.textSecondary)

                HStack(spacing: 6) {
                    TextField("更换关键词重新检索 IMDb（如英文原名 + 年份）...", text: $refineQuery)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5))
                        .onSubmit { Task { await runRefineSearch() } }
                    Button(isRefining ? "检索中..." : "重搜 IMDb") {
                        Task { await runRefineSearch() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isRefining || refineQuery.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(ZReelTheme.hairline, lineWidth: 1))
            .onAppear {
                if refineQuery.isEmpty { refineQuery = pending.parsed.cleanTitle }
            }

            VStack(spacing: 9) {
                ForEach(activeCandidates.prefix(3)) { cand in
                    Button {
                        state.pendingIMDbConfirmation = nil
                        Task {
                            await state.finalizeMagnetIngest(
                                magnetURI: pending.magnetURI,
                                infoHash: pending.infoHash,
                                rawLabel: pending.rawLabel,
                                parsed: pending.parsed,
                                selectedCandidate: cand,
                                autoPlay: pending.autoPlay,
                                fileSize: pending.fileSize,
                                fileIndex: pending.fileIndex
                            )
                        }
                    } label: {
                        HStack(spacing: 12) {
                            CandidatePosterThumb(urlString: cand.posterURL)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(cand.title)
                                        .font(.system(size: 13.5, weight: .bold))
                                        .foregroundStyle(ZReelTheme.textPrimary)
                                        .lineLimit(1)
                                    if let year = cand.releaseYear {
                                        Text("\(year)")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(ZReelTheme.tungsten)
                                    }
                                    Text(cand.mediaType == .tv ? "剧集" : "电影")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                                        .foregroundStyle(ZReelTheme.textSecondary)
                                }

                                Text("IMDb: \(cand.id)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(ZReelTheme.textMuted)

                                if !cand.starring.isEmpty {
                                    Text("主演：\(cand.starring.prefix(3).joined(separator: " / "))")
                                        .font(.system(size: 11))
                                        .foregroundStyle(ZReelTheme.textSecondary)
                                        .lineLimit(1)
                                }
                            }

                            Spacer(minLength: 8)

                            VStack(alignment: .trailing, spacing: 6) {
                                Text("\(cand.confidenceScore)% 匹配")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(ZReelTheme.tungsten.opacity(0.18), in: Capsule())
                                    .foregroundStyle(ZReelTheme.tungsten)

                                Text("选择入库 →")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(ZReelTheme.doubanGreen)
                            }
                        }
                        .padding(10)
                        .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                Text("未找到正确影片？可按原始片名入库后再手动纠偏。")
                    .font(.caption)
                    .foregroundStyle(ZReelTheme.textMuted)
                Spacer()
                Button("跳过 IMDb 直接入库") {
                    state.pendingIMDbConfirmation = nil
                    Task {
                        await state.finalizeMagnetIngest(
                            magnetURI: pending.magnetURI,
                            infoHash: pending.infoHash,
                            rawLabel: pending.rawLabel,
                            parsed: pending.parsed,
                            selectedCandidate: nil,
                            autoPlay: pending.autoPlay,
                            fileSize: pending.fileSize,
                            fileIndex: pending.fileIndex
                        )
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(18)
        .frame(width: 540)
        .background(ZReelTheme.surface)
    }

    private func runRefineSearch() async {
        let q = refineQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isRefining = true
        defer { isRefining = false }
        if let results = try? await IMDbLookupService.searchTitles(query: q, targetYear: pending.parsed.releaseYear) {
            displayedCandidates = Array(results.prefix(5))
        }
    }
}

private struct CandidatePosterThumb: View {
    let urlString: String?
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(ZReelTheme.void)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "film")
                    .font(.system(size: 16))
                    .foregroundStyle(ZReelTheme.textMuted)
            }
        }
        .frame(width: 48, height: 70)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(ZReelTheme.hairline, lineWidth: 1))
        .task(id: urlString) {
            guard let urlString, !urlString.isEmpty else { return }
            image = await PosterDiskCache.shared.image(for: urlString)
        }
    }
}
