import AppKit
import SwiftUI

@main
struct ZReelApp: App {
    @State private var state = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView(state: state)
                .preferredColorScheme(.dark)
                .frame(minWidth: 1120, minHeight: 700)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    state.shutdown()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandMenu("空间指挥舱") {
                Button("万象磁力胶囊") {
                    state.showingOmniCommand.toggle()
                }
                .keyboardShortcut("k", modifiers: .command)

                Button("打开本地视频或 .torrent...") {
                    state.pickAndOpenLocalMedia()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("扫描本地电影目录...") {
                    state.pickAndScanLocalDirectory()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button("暗房控制台 / 设置...") {
                    state.showingSettings.toggle()
                }
                .keyboardShortcut(",", modifiers: .command)

                Divider()

                Button("放映室") { state.activeSpace = .library }
                    .keyboardShortcut("1", modifiers: .command)
                Button("磁力猎手") { state.activeSpace = .browser }
                    .keyboardShortcut("2", modifiers: .command)
                Button("影院剧场") { state.activeSpace = .theater }
                    .keyboardShortcut("3", modifiers: .command)
            }
        }
    }
}
