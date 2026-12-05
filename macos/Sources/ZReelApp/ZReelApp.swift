import SwiftUI

@main
struct ZReelApp: App {
    @State private var state = AppState()

    var body: some Scene {
        WindowGroup {
            ContentView(state: state)
                .preferredColorScheme(.dark)
                .frame(minWidth: 1120, minHeight: 700)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandMenu("空间指挥舱") {
                Button("万象磁力胶囊") {
                    state.showingOmniCommand.toggle()
                }
                .keyboardShortcut("k", modifiers: .command)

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
