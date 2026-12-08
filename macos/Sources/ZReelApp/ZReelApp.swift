import AppKit
import SwiftUI
import ZReelCore

@main
struct ZReelApp: App {
    @State private var state = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView(state: state)
                .preferredColorScheme(.dark)
                .frame(minWidth: 840, minHeight: 560)
                .onOpenURL { url in
                    handleIncomingURL(url)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    state.shutdown()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandMenu("空间指挥舱") {
                Button("添加磁力 · 自动匹配 IMDb 入库...") {
                    state.showingAddMagnetSheet = true
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("万象磁力胶囊") {
                    state.showingOmniCommand.toggle()
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("传输与缓存管理") {
                    state.showingTransfersSheet.toggle()
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])

                Button("打开本地视频或 .torrent...") {
                    state.pickAndOpenLocalMedia()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("扫描本地电影目录...") {
                    state.pickAndScanLocalDirectory()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button("批量导入 ZIP 漫画 / 文件夹...") {
                    state.pickAndImportZipComics()
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])

                Button("暗房控制台 / 设置...") {
                    state.showingSettings.toggle()
                }
                .keyboardShortcut(",", modifiers: .command)

                Divider()

                Button("放映室") { state.activeSpace = .library }
                    .keyboardShortcut("1", modifiers: .command)
                Button("热播发现") { state.activeSpace = .discover }
                    .keyboardShortcut("2", modifiers: .command)
                Button("磁力聚合") { state.activeSpace = .browser }
                    .keyboardShortcut("3", modifiers: .command)
                Button("IPTV 直播") { state.activeSpace = .iptv }
                    .keyboardShortcut("4", modifiers: .command)
                Button("影院剧场") { state.activeSpace = .theater }
                    .keyboardShortcut("5", modifiers: .command)
            }
        }
    }

    @MainActor
    private func handleIncomingURL(_ url: URL) {
        let scheme = url.scheme?.lowercased()
        if scheme == "magnet" {
            state.activeSpace = .library
            Task {
                await state.ingestMagnetToLibrary(url.absoluteString, autoPlay: false)
            }
        } else if url.isFileURL {
            let ext = url.pathExtension.lowercased()
            if ext == "torrent" {
                state.openTorrentFile(url)
            } else if ZipComicArchive.supportedArchiveExtensions.contains(ext) {
                state.importComicURLs([url])
            } else if LocalDirectoryScanner.videoExtensions.contains(ext) {
                state.openLocalVideoFile(url)
            }
        }
    }
}
