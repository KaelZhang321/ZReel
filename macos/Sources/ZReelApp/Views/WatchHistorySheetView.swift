import SwiftUI
import ZReelCore

/// Dedicated Watch History drawer with exact timestamps, progress bars, source badges, and 1-click resume.
struct WatchHistorySheetView: View {
    @Bindable var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label("观影历史 · 断点续播", systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(ZReelTheme.tungsten)
                Text("\(state.watchHistory.count) 条")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(ZReelTheme.textMuted)
                Spacer()
                if !state.watchHistory.isEmpty {
                    Button("清空历史") {
                        state.clearAllWatchHistory()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Button("关闭") {
                    state.showingWatchHistorySheet = false
                }
                .buttonStyle(.plain)
                .foregroundStyle(ZReelTheme.textSecondary)
            }
            .padding(16)
            .background(ZReelTheme.void.opacity(0.65))
            .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }

            if state.watchHistory.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "clock.badge.questionmark")
                        .font(.system(size: 32))
                        .foregroundStyle(ZReelTheme.textMuted)
                    Text("暂无观影记录")
                        .font(.headline)
                        .foregroundStyle(ZReelTheme.textSecondary)
                    Text("在影院剧场播放任意本地、115、HLS 或磁力片源后，系统会自动记录精确播放进度与分集。")
                        .font(.caption)
                        .foregroundStyle(ZReelTheme.textMuted)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(state.watchHistory) { entry in
                            HStack(spacing: 12) {
                                if let poster = entry.posterURL, !poster.isEmpty {
                                    CachedPosterView(urlString: poster, accentHex: "#E8A849")
                                        .frame(width: 44, height: 64)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(ZReelTheme.hairline, lineWidth: 1))
                                } else {
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(ZReelTheme.cartridge)
                                        .frame(width: 44, height: 64)
                                        .overlay(Image(systemName: "film").foregroundStyle(ZReelTheme.textMuted))
                                }

                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 6) {
                                        Text(entry.title)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(ZReelTheme.textPrimary)
                                            .lineLimit(1)

                                        if let ep = entry.episodeCode, !ep.isEmpty {
                                            Text(ep)
                                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(ZReelTheme.tungsten.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
                                                .foregroundStyle(ZReelTheme.tungsten)
                                        }

                                        Text(sourceBadgeLabel(entry.sourceType))
                                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(sourceBadgeColor(entry.sourceType).opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                                            .foregroundStyle(sourceBadgeColor(entry.sourceType))
                                    }

                                    Text(entry.sourceLabel)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(ZReelTheme.textMuted)
                                        .lineLimit(1)

                                    HStack(spacing: 8) {
                                        ProgressView(value: entry.progressRatio)
                                            .progressViewStyle(.linear)
                                            .tint(ZReelTheme.tungsten)
                                            .frame(width: 140)
                                        Text("\(formatTime(entry.positionSeconds)) / \(formatTime(entry.durationSeconds))")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(ZReelTheme.textSecondary)
                                    }
                                }

                                Spacer()

                                Button("▶ 续播") {
                                    state.resumeWatchHistoryEntry(entry)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(ZReelTheme.tungsten)
                                .foregroundStyle(ZReelTheme.void)
                                .controlSize(.small)

                                Button {
                                    state.deleteWatchHistoryEntry(entry)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                        .foregroundStyle(ZReelTheme.textMuted)
                                }
                                .buttonStyle(.plain)
                                .help("删除此条观影记录")
                            }
                            .padding(11)
                            .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairline, lineWidth: 1))
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(width: 600, height: 480)
        .background(ZReelTheme.surface)
        .onAppear {
            state.refreshWatchHistory()
        }
    }

    private func sourceBadgeLabel(_ type: SourceType) -> String {
        switch type {
        case .localFile: return "本地"
        case .zipComic: return "漫画"
        case .cloud115: return "115"
        case .hlsStream: return "HLS"
        case .torrent: return "种子"
        case .magnet: return "磁力"
        }
    }

    private func sourceBadgeColor(_ type: SourceType) -> Color {
        switch type {
        case .localFile, .zipComic: return ZReelTheme.doubanGreen
        case .cloud115, .hlsStream: return .cyan
        case .torrent, .magnet: return ZReelTheme.tungsten
        }
    }

    private func formatTime(_ sec: Double) -> String {
        guard sec.isFinite && sec > 0 else { return "00:00" }
        let total = Int(sec)
        if total >= 3600 {
            return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
