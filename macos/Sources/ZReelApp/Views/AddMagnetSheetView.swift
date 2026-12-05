import AppKit
import SwiftUI
import ZReelCore

/// Dedicated modal for pasting a `magnet:?` URI or 40-char InfoHash, previewing parsed title/badges,
/// automatically looking up & enriching metadata from IMDb, and saving into the Cinema Library.
struct AddMagnetSheetView: View {
    @Bindable var state: AppState
    @State private var magnetInput: String = ""
    @State private var customNameOverride: String = ""

    private var expandedMagnet: String? {
        MediaFilenameParser.expandBareInfoHashIfNeeded(magnetInput)
    }

    private var hasEmbeddedDisplayName: Bool {
        guard let uri = expandedMagnet else { return false }
        let dn = URLComponents(string: uri)?.queryItems?.first(where: { $0.name == "dn" })?.value ?? ""
        return !dn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isBareMagnetWithoutName: Bool {
        expandedMagnet != nil && !hasEmbeddedDisplayName && customNameOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var previewLabel: String {
        let override = customNameOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !override.isEmpty { return override }
        guard let uri = expandedMagnet else { return "" }
        return URLComponents(string: uri)?.queryItems?.first(where: { $0.name == "dn" })?.value?.removingPercentEncoding
            ?? MediaFilenameParser.extractInfoHash(from: uri)
            ?? ""
    }

    private var previewParsed: ParsedMediaFilename? {
        guard !previewLabel.isEmpty else { return nil }
        return MediaFilenameParser.parse(previewLabel)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("添加磁力 · 自动匹配 IMDb 入库", systemImage: "link.badge.plus")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(ZReelTheme.tungsten)
                Spacer()
                Button("关闭") { state.showingAddMagnetSheet = false }
                    .buttonStyle(.plain)
                    .foregroundStyle(ZReelTheme.textSecondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("磁力链接 (`magnet:?`) 或 40 位 InfoHash")
                        .font(.caption.bold())
                        .foregroundStyle(ZReelTheme.textSecondary)
                    Spacer()
                    Button {
                        if let raw = NSPasteboard.general.string(forType: .string) {
                            magnetInput = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    } label: {
                        Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                TextEditor(text: $magnetInput)
                    .font(.system(size: 11.5, design: .monospaced))
                    .frame(height: 76)
                    .padding(6)
                    .background(ZReelTheme.void, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(expandedMagnet != nil ? ZReelTheme.doubanGreen.opacity(0.6) : ZReelTheme.hairline, lineWidth: 1))

                Text("可选片名提示（若磁力链接不含 `dn=` 名称，可手填英文/中文片名与年份以精准匹配 IMDb）")
                    .font(.caption2)
                    .foregroundStyle(ZReelTheme.textMuted)
                TextField("如：Dune Part Two 2024", text: $customNameOverride)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
            }

            if isBareMagnetWithoutName {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(ZReelTheme.tungsten)
                        .padding(.top, 1)
                    Text("检测到裸磁力（不含 &dn= 片名）：入库时将先通过 DHT + 公网 Tracker 探测种子名（最多 18 秒）；若为冷门/无做种磁力，建议直接在上方填写片名以秒速匹配 IMDb。")
                        .font(.caption)
                        .foregroundStyle(ZReelTheme.textSecondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ZReelTheme.tungsten.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(ZReelTheme.tungsten.opacity(0.35), lineWidth: 1))
            } else if let parsed = previewParsed {
                VStack(alignment: .leading, spacing: 6) {
                    Text("实时文件名解析预览")
                        .font(.caption2.bold())
                        .foregroundStyle(ZReelTheme.textMuted)
                    HStack(spacing: 8) {
                        Text(parsed.cleanTitle)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(ZReelTheme.textPrimary)
                        if let year = parsed.releaseYear {
                            Text("\(year)")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(ZReelTheme.tungsten)
                        }
                        if let s = parsed.season, let e = parsed.episode {
                            Text(String(format: "S%02dE%02d", s, e))
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(ZReelTheme.tungsten.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
                                .foregroundStyle(ZReelTheme.tungsten)
                        }
                    }
                    Text("\(parsed.resolution) · \(parsed.dynamicRange) · \(parsed.videoCodec) · \(parsed.audioCodec)\(parsed.hasZhSub ? " · 中字" : "")")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(ZReelTheme.doubanGreen)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(ZReelTheme.hairline, lineWidth: 1))
            }

            if state.isIngestingMagnet {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(state.ingestStatusMessage.isEmpty ? "正在匹配 IMDb 并写入内容库..." : state.ingestStatusMessage)
                        .font(.caption)
                        .foregroundStyle(ZReelTheme.tungsten)
                }
            }

            HStack {
                if let uri = expandedMagnet {
                    Button {
                        Task { await state.syncMagnetTo115(magnetURI: uri) }
                    } label: {
                        Label(state.isSyncingTo115 ? "同步中..." : "同步到 115", systemImage: "icloud.and.arrow.up")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.bordered)
                    .disabled(state.isSyncingTo115)
                    .help("将此磁力推送至 115 网盘云离线下载")
                }
                Spacer()
                Button("入库并立即播放") {
                    let raw = magnetInput
                    let override = customNameOverride.isEmpty ? nil : customNameOverride
                    Task {
                        await state.ingestMagnetToLibrary(raw, overrideDisplayName: override, autoPlay: true)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(expandedMagnet == nil || state.isIngestingMagnet)

                Button {
                    let raw = magnetInput
                    let override = customNameOverride.isEmpty ? nil : customNameOverride
                    Task {
                        await state.ingestMagnetToLibrary(raw, overrideDisplayName: override, autoPlay: false)
                    }
                } label: {
                    Label("自动匹配 IMDb 并入库", systemImage: "sparkles")
                        .font(.system(size: 12.5, weight: .bold))
                }
                .buttonStyle(.borderedProminent)
                .tint(ZReelTheme.tungsten)
                .foregroundStyle(ZReelTheme.void)
                .disabled(expandedMagnet == nil || state.isIngestingMagnet)
            }
        }
        .padding(18)
        .frame(width: 520)
        .background(ZReelTheme.surface)
    }
}
