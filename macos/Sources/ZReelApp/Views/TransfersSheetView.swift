import SwiftUI
import ZReelCore

/// Dedicated P2P Transfers & Cache Governance panel listing all concurrent Rust `librqbit` sessions.
struct TransfersSheetView: View {
    @Bindable var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("传输与缓存管理 · \(state.activeTorrents.count) 个任务", systemImage: "arrow.down.circle.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(ZReelTheme.tungsten)
                Spacer()
                Button("刷新缓存") {
                    Task { await state.refreshCacheStats() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("LRU 清理") {
                    Task { await state.pruneCacheNow() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("完成") { state.showingTransfersSheet = false }
                    .buttonStyle(.borderedProminent)
                    .tint(ZReelTheme.tungsten)
                    .foregroundStyle(ZReelTheme.void)
            }
            .padding(16)
            .background(ZReelTheme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }

            HStack(spacing: 12) {
                Label(state.engineConnected ? "引擎在线 (:\(state.enginePort))" : "引擎离线", systemImage: "bolt.horizontal.circle.fill")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(state.engineConnected ? ZReelTheme.doubanGreen : .orange)
                Spacer()
                Text("已用缓存：\(state.cacheStats?.formattedUsedSize ?? "—") / \(Int(state.cacheLimitGB)) GB（\(state.cacheStats?.fileCount ?? 0) 文件）")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(ZReelTheme.textSecondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(ZReelTheme.void.opacity(0.6))
            .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }

            if state.activeTorrents.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.system(size: 32))
                        .foregroundStyle(ZReelTheme.textMuted)
                    Text("当前没有进行中的 P2P 磁力/种子传输任务")
                        .font(.callout)
                        .foregroundStyle(ZReelTheme.textSecondary)
                    Text("在放映室添加磁力并播放，或从浏览器嗅探一键边下边播即可在此管理。")
                        .font(.caption)
                        .foregroundStyle(ZReelTheme.textMuted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(40)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(state.activeTorrents, id: \.infoHash) { torrent in
                            transferRow(torrent)
                        }
                    }
                    .padding(16)
                }
            }
        }
        .frame(width: 640, height: 460)
        .background(ZReelTheme.void)
        .onAppear {
            Task { await state.refreshCacheStats() }
        }
    }

    private func transferRow(_ torrent: EngineTorrentResponse) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(torrent.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ZReelTheme.textPrimary)
                        .lineLimit(1)
                    Text("Hash: \(torrent.infoHash.prefix(16))… · \(torrent.files.count) 文件 · 状态: \(torrent.state)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(ZReelTheme.textMuted)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("↓ \(torrent.formattedDownloadSpeed)  ↑ \(torrent.formattedUploadSpeed)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(ZReelTheme.doubanGreen)
                    Text("\(torrent.peers) Peers · \(Int(torrent.progressRatio * 100))%")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(ZReelTheme.textSecondary)
                }
            }

            ProgressView(value: torrent.progressRatio)
                .tint(torrent.finished ? ZReelTheme.doubanGreen : ZReelTheme.tungsten)

            HStack(spacing: 8) {
                Text("\(ByteCountFormatter.string(fromByteCount: torrent.progressBytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: torrent.totalBytes, countStyle: .file))")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(ZReelTheme.textSecondary)
                Spacer()
                Button("移除记录") {
                    Task {
                        try? await state.sidecarClient.deleteTorrent(idOrHash: torrent.infoHash, deleteFiles: false)
                        state.activeTorrents.removeAll { $0.infoHash == torrent.infoHash }
                        state.showToast("已移除任务记录：\(torrent.name)")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("删除含缓存") {
                    Task {
                        try? await state.sidecarClient.deleteTorrent(idOrHash: torrent.infoHash, deleteFiles: true)
                        state.activeTorrents.removeAll { $0.infoHash == torrent.infoHash }
                        await state.refreshCacheStats()
                        state.showToast("已删除任务及本地缓存：\(torrent.name)")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.red)
            }
        }
        .padding(12)
        .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairline, lineWidth: 1))
    }
}
