import SwiftUI
import ZReelCore

struct LibrarySpaceView: View {
    @Bindable var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            if state.libraryViewStyle == .lightTable {
                if let media = state.selectedMedia {
                    heroFocusStage(media)
                }
            } else {
                timelineView
            }

            filmstripDock
        }
    }

    private func heroFocusStage(_ media: MediaItem) -> some View {
        HStack(alignment: .center, spacing: 28) {
            // Left: Editorial Movie Typography & Tri-Rating Ticket
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    badge("已入库 · \(media.sources.count) 源", color: ZReelTheme.doubanGreen)
                    if let first = media.sources.first {
                        badge("\(first.resolution) \(first.dynamicRange)", color: ZReelTheme.dolbySilver, mono: true)
                        badge(first.audioCodec, color: ZReelTheme.dolbySilver, mono: true)
                    }
                }

                Text(media.title)
                    .font(.system(size: 38, weight: .bold, design: .serif))
                    .foregroundStyle(ZReelTheme.textPrimary)

                Text("\(media.originalTitle) · \(media.releaseYear) · \(media.runtimeMinutes) MIN · \(media.director)")
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(ZReelTheme.textSecondary)

                triRatingTicket(media)

                Text(media.overview)
                    .font(.system(size: 13.5))
                    .lineSpacing(4)
                    .foregroundStyle(ZReelTheme.textSecondary)
                    .lineLimit(3)
                    .frame(maxWidth: 560, alignment: .leading)

                HStack(spacing: 10) {
                    Button {
                        state.play(media: media)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "play.fill")
                            Text(media.activity.formattedProgress.map { "继续播放 \($0)" } ?? "立即放映")
                        }
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(ZReelTheme.void)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)

                    Button {
                        state.toggleFavorite(for: media)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: media.activity.isFavorite ? "star.fill" : "star")
                            Text(media.activity.isFavorite ? "已收藏" : "收藏")
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(media.activity.isFavorite ? ZReelTheme.tungsten : ZReelTheme.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(media.activity.isFavorite ? ZReelTheme.tungsten.opacity(0.16) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(media.activity.isFavorite ? ZReelTheme.tungsten.opacity(0.5) : ZReelTheme.hairlineHi, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button {
                        state.activeSpace = .browser
                    } label: {
                        Text("去磁力猎手找更多源 →")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(ZReelTheme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
                            .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Right: Source Cartridge Rack
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("片源卡带仓 · SOURCE CARTRIDGES")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .tracking(0.8)
                        .foregroundStyle(ZReelTheme.textMuted)
                    Spacer()
                    Text("rqbit 实时探活")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(ZReelTheme.doubanGreen)
                }

                ForEach(media.sources) { source in
                    sourceCartridge(media: media, source: source)
                }
            }
            .frame(width: 420)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func triRatingTicket(_ media: MediaItem) -> some View {
        HStack(spacing: 0) {
            if let imdb = media.imdbRating {
                HStack(spacing: 7) {
                    Text("IMDb")
                        .font(.system(size: 10, weight: .black))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(ZReelTheme.tungsten, in: RoundedRectangle(cornerRadius: 3))
                        .foregroundStyle(ZReelTheme.void)
                    Text(String(format: "%.1f", imdb.score))
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                    Text(imdb.formattedVotes)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(ZReelTheme.textMuted)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)

                Divider().frame(height: 22).overlay(ZReelTheme.hairlineHi)
            }

            if let douban = media.doubanRating {
                HStack(spacing: 7) {
                    Text("豆瓣")
                        .font(.system(size: 10, weight: .black))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(ZReelTheme.doubanGreen, in: RoundedRectangle(cornerRadius: 3))
                        .foregroundStyle(ZReelTheme.void)
                    Text(String(format: "%.1f", douban.score))
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                    Text(douban.formattedVotes)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(ZReelTheme.textMuted)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)

                Divider().frame(height: 22).overlay(ZReelTheme.hairlineHi)
            }

            HStack(spacing: 4) {
                Text("我的")
                    .font(.system(size: 10.5))
                    .foregroundStyle(ZReelTheme.textSecondary)
                ForEach(1...5, id: \.self) { star in
                    Button {
                        state.setRating(star, for: media)
                    } label: {
                        Image(systemName: star <= media.activity.userRating ? "star.fill" : "star")
                            .font(.system(size: 11))
                            .foregroundStyle(star <= media.activity.userRating ? ZReelTheme.tungsten : ZReelTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
        .background(ZReelTheme.cartridge.opacity(0.9), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
    }

    private func sourceCartridge(media: MediaItem, source: MediaSource) -> some View {
        let isLocal = source.sourceType == .localFile
        let badgeColor = isLocal ? ZReelTheme.doubanGreen : ZReelTheme.tungsten
        return Button {
            state.play(media: media, source: source)
        } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(badgeColor.opacity(0.14))
                    .frame(width: 34, height: 34)
                    .overlay(
                        Image(systemName: isLocal ? "internaldrive.fill" : "dot.radiowaves.left.and.right")
                            .font(.system(size: 14))
                            .foregroundStyle(badgeColor)
                    )
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(badgeColor.opacity(0.3), lineWidth: 1))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(source.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(ZReelTheme.textPrimary)
                        Text(isLocal ? "● 本地极速" : "● 绿灯秒播")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(badgeColor)
                    }
                    Text(source.technicalSummary)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(ZReelTheme.textSecondary)
                        .lineLimit(1)
                }

                Spacer()

                Text(isLocal ? "▶ 播放" : "▶ 秒播")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(ZReelTheme.tungsten)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(ZReelTheme.tungsten.opacity(0.15), in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(ZReelTheme.tungsten.opacity(0.4), lineWidth: 1))
            }
            .padding(12)
            .background(ZReelTheme.cartridge.opacity(0.86), in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(ZReelTheme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var timelineView: some View {
        let grouped = Dictionary(grouping: state.mediaItems, by: \.releaseYear)
        let years = grouped.keys.sorted(by: >)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(years, id: \.self) { year in
                    HStack(alignment: .top, spacing: 20) {
                        Text(String(year))
                            .font(.system(size: 22, weight: .bold, design: .monospaced))
                            .foregroundStyle(ZReelTheme.tungsten)
                            .frame(width: 72, alignment: .leading)

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                            ForEach(grouped[year] ?? []) { item in
                                Button {
                                    state.selectedMediaId = item.id
                                    state.libraryViewStyle = .lightTable
                                } label: {
                                    HStack(spacing: 12) {
                                        RoundedRectangle(cornerRadius: 6)
                                            .fill(Color(hex: item.accentHex).opacity(0.45))
                                            .frame(width: 44, height: 60)
                                            .overlay(Text(item.frameCode).font(.caption2.monospaced()).foregroundStyle(.white))
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.title)
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundStyle(ZReelTheme.textPrimary)
                                            Text("\(item.originalTitle) · \(item.sources.count) 源")
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundStyle(ZReelTheme.textSecondary)
                                        }
                                        Spacer()
                                    }
                                    .padding(10)
                                    .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 10))
                                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(ZReelTheme.hairline, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Divider().overlay(ZReelTheme.hairline)
                }
            }
            .padding(28)
        }
    }

    private var filmstripDock: some View {
        VStack(spacing: 10) {
            HStack {
                Text("35MM 胶片导览带 · \(state.mediaItems.count) 部藏片")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ZReelTheme.textSecondary)
                Spacer()
                HStack(spacing: 3) {
                    ForEach(LibraryViewStyle.allCases, id: \.self) { style in
                        Button(style.rawValue) {
                            state.libraryViewStyle = style
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(state.libraryViewStyle == style ? Color.white.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(state.libraryViewStyle == style ? ZReelTheme.textPrimary : ZReelTheme.textSecondary)
                    }
                }
                .padding(2)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            }

            VStack(spacing: 8) {
                SprocketStrip()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(state.mediaItems) { item in
                            let selected = item.id == state.selectedMedia?.id
                            Button {
                                state.selectedMediaId = item.id
                            } label: {
                                HStack(spacing: 10) {
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(LinearGradient(colors: [Color(hex: item.accentHex), ZReelTheme.void], startPoint: .topLeading, endPoint: .bottomTrailing))
                                        .frame(width: 60, height: 84)
                                        .overlay(alignment: .bottomLeading) {
                                            Text(item.frameCode)
                                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                                .padding(4)
                                                .foregroundStyle(.white.opacity(0.85))
                                        }

                                    VStack(alignment: .leading, spacing: 6) {
                                        Text("\(item.releaseYear) · \(item.sources.count) 源")
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(ZReelTheme.textMuted)
                                        Text(item.title)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(ZReelTheme.textPrimary)
                                            .lineLimit(1)
                                        HStack(spacing: 8) {
                                            if let imdb = item.imdbRating {
                                                Text("IMDb \(String(format: "%.1f", imdb.score))")
                                                    .foregroundStyle(ZReelTheme.tungsten)
                                            }
                                            if let db = item.doubanRating {
                                                Text("豆 \(String(format: "%.1f", db.score))")
                                                    .foregroundStyle(ZReelTheme.doubanGreen)
                                            }
                                        }
                                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(8)
                                .frame(width: 248)
                                .background(ZReelTheme.cartridge, in: RoundedRectangle(cornerRadius: 9))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9)
                                        .stroke(selected ? ZReelTheme.tungsten : ZReelTheme.hairline, lineWidth: selected ? 1.6 : 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
                SprocketStrip()
            }
            .padding(10)
            .background(ZReelTheme.surface.opacity(0.92), in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(ZReelTheme.hairline, lineWidth: 1))
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 16)
        .padding(.top, 8)
    }

    private func badge(_ text: String, color: Color, mono: Bool = false) -> some View {
        Text(text)
            .font(mono ? .system(size: 10.5, weight: .semibold, design: .monospaced) : .system(size: 11, weight: .medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(color.opacity(0.32), lineWidth: 1))
            .foregroundStyle(color)
    }
}
