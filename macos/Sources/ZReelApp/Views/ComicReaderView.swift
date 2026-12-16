import AppKit
import SwiftUI
import ZReelCore

private enum ComicReadLayout: String, CaseIterable {
    case single = "单页"
    case doublePage = "双页"
    case webtoon = "条漫"
}

struct ComicReaderView: View {
    @Bindable var state: AppState
    let comic: MediaItem
    let archive: ZipComicArchive

    @State private var layout: ComicReadLayout = .single
    @State private var rightToLeft: Bool = true
    @State private var pageCache: [Int: NSImage] = [:]

    private var totalPages: Int { archive.pages.count }

    var body: some View {
        ZStack {
            Color(hex: "#06070A").ignoresSafeArea()

            VStack(spacing: 0) {
                readerTopBar

                Group {
                    switch layout {
                    case .single:
                        singlePageStage
                    case .doublePage:
                        doublePageStage
                    case .webtoon:
                        webtoonStage
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if layout != .webtoon {
                    readerBottomBar
                }
            }
        }
        .onAppear {
            preloadAround(state.currentComicPageIndex)
        }
        .onChange(of: state.currentComicPageIndex) { _, newPage in
            preloadAround(newPage)
        }
    }

    private var readerTopBar: some View {
        HStack(spacing: 12) {
            Button {
                state.closeComicReader()
            } label: {
                Label("返回放映室", systemImage: "chevron.left")
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Text(comic.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(ZReelTheme.textPrimary)
                HStack(spacing: 8) {
                    if !comic.seriesName.isEmpty {
                        Text("目录：\(comic.seriesName)")
                    }
                    Text("ZIP 免解压直读 · 第 \(state.currentComicPageIndex + 1) / \(totalPages) 页")
                }
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(ZReelTheme.textSecondary)
            }

            Spacer()

            HStack(spacing: 3) {
                ForEach(ComicReadLayout.allCases, id: \.self) { mode in
                    Button(mode.rawValue) {
                        layout = mode
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(layout == mode ? ZReelTheme.tungsten.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(layout == mode ? ZReelTheme.tungsten : ZReelTheme.textSecondary)
                }
            }
            .padding(2)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))

            if layout != .webtoon {
                Button {
                    rightToLeft.toggle()
                } label: {
                    Text(rightToLeft ? "日漫 右→左" : "国漫 左→右")
                        .font(.system(size: 11, design: .monospaced))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                        .foregroundStyle(ZReelTheme.textPrimary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(ZReelTheme.surface.opacity(0.92))
        .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }
    }

    private var singlePageStage: some View {
        ZStack {
            pageImageView(at: state.currentComicPageIndex)
                .padding(14)

            HStack(spacing: 0) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { turnPage(delta: rightToLeft ? 1 : -1) }
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { turnPage(delta: rightToLeft ? -1 : 1) }
            }
        }
    }

    private var doublePageStage: some View {
        let first = state.currentComicPageIndex
        let second = first + 1 < totalPages ? first + 1 : nil
        return HStack(spacing: 4) {
            if rightToLeft {
                if let second {
                    pageImageView(at: second)
                }
                pageImageView(at: first)
            } else {
                pageImageView(at: first)
                if let second {
                    pageImageView(at: second)
                }
            }
        }
        .padding(14)
        .contentShape(Rectangle())
        .onTapGesture { turnPage(delta: 2) }
    }

    private var webtoonStage: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(0..<totalPages, id: \.self) { idx in
                    pageImageView(at: idx)
                        .frame(maxWidth: 880)
                        .onAppear {
                            loadPageIfNeeded(idx)
                            state.updateComicPage(idx)
                        }
                }
            }
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
        }
    }

    private var readerBottomBar: some View {
        HStack(spacing: 12) {
            Button {
                turnPage(delta: -(layout == .doublePage ? 2 : 1))
            } label: {
                Image(systemName: "chevron.left")
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.leftArrow, modifiers: [])

            Slider(
                value: Binding(
                    get: { Double(state.currentComicPageIndex) },
                    set: { state.updateComicPage(Int($0.rounded())) }
                ),
                in: 0...Double(max(0, totalPages - 1))
            )
            .tint(ZReelTheme.tungsten)

            Text("\(state.currentComicPageIndex + 1) / \(totalPages)")
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(ZReelTheme.tungsten)
                .frame(width: 72, alignment: .trailing)

            Button {
                turnPage(delta: layout == .doublePage ? 2 : 1)
            } label: {
                Image(systemName: "chevron.right")
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.rightArrow, modifiers: [])
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(ZReelTheme.surface.opacity(0.92), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(ZReelTheme.hairlineHi, lineWidth: 1))
        .padding(.horizontal, 18)
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private func pageImageView(at index: Int) -> some View {
        if let img = pageCache[index] {
            Image(nsImage: img)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .shadow(color: .black.opacity(0.6), radius: 14)
        } else {
            VStack(spacing: 8) {
                ProgressView()
                Text("正在从 ZIP 解码第 \(index + 1) 页...")
                    .font(.caption.monospaced())
                    .foregroundStyle(ZReelTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { loadPageIfNeeded(index) }
        }
    }

    private func turnPage(delta: Int) {
        state.updateComicPage(state.currentComicPageIndex + delta)
    }

    private func preloadAround(_ center: Int) {
        let range = max(0, center - 1)...min(totalPages - 1, center + 2)
        for idx in range {
            loadPageIfNeeded(idx)
        }
        // Keep cache bounded to ~12 pages around current position
        let allowed = Set(max(0, center - 5)...min(totalPages - 1, center + 6))
        for key in pageCache.keys where !allowed.contains(key) {
            pageCache.removeValue(forKey: key)
        }
    }

    private func loadPageIfNeeded(_ index: Int) {
        guard pageCache[index] == nil, index >= 0, index < totalPages else { return }
        let archiveRef = archive
        Task.detached(priority: .userInitiated) {
            guard let data = try? archiveRef.extractPageData(at: index),
                  let image = NSImage(data: data)
            else { return }
            await MainActor.run {
                pageCache[index] = image
            }
        }
    }
}
