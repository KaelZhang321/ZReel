import SwiftUI
import ZReelCore

struct NotesEditorSheetView: View {
    @Bindable var state: AppState
    let media: MediaItem
    @State private var draftNotes: String

    init(state: AppState, media: MediaItem) {
        self.state = state
        self.media = media
        _draftNotes = State(initialValue: media.activity.notes)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("观影笔记 · 《\(media.title)》", systemImage: "square.and.pencil")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(ZReelTheme.tungsten)
                Spacer()
                Button("取消") { state.editingNotesMedia = nil }
                    .buttonStyle(.bordered)
                Button("保存") { state.saveNotes(draftNotes, for: media) }
                    .buttonStyle(.borderedProminent)
                    .tint(ZReelTheme.tungsten)
                    .foregroundStyle(ZReelTheme.void)
            }
            .padding(14)
            .background(ZReelTheme.surface)
            .overlay(alignment: .bottom) { Rectangle().fill(ZReelTheme.hairline).frame(height: 1) }

            TextEditor(text: $draftNotes)
                .font(.system(size: 13.5))
                .scrollContentBackground(.hidden)
                .padding(14)
                .background(ZReelTheme.void)
        }
        .frame(width: 480, height: 320)
        .background(ZReelTheme.void)
    }
}

struct ComplianceGateOverlay: View {
    let onAccept: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.76).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "shield.checkered")
                        .font(.system(size: 24))
                        .foregroundStyle(ZReelTheme.tungsten)
                    Text("ZReel 合规与隐私声明")
                        .font(.system(size: 18, weight: .bold, design: .serif))
                        .foregroundStyle(ZReelTheme.textPrimary)
                }

                Text("""
                1. 版权中立定位：ZReel 是一款本地优先的通用浏览器、BitTorrent 协议流媒体客户端与个人媒体库管理工具，软件本身不内置、不托管、不推荐任何受版权保护的资源索引站或磁力列表。
                2. 本地隐私保护：您的影片库、API Key（Keychain 加密）与浏览会话均仅保存在您的本机设备中；Rust 流媒体引擎严格监听 127.0.0.1 并启用随机 256-bit Token 鉴权。
                3. 合法使用承诺：请遵守您所在国家或地区的法律法规，仅将本工具用于个人合法媒体文件、开源/公版影片或获授权内容的播放与管理。
                """)
                .font(.system(size: 12.5))
                .lineSpacing(5)
                .foregroundStyle(ZReelTheme.textSecondary)

                HStack {
                    Spacer()
                    Button("我已阅读并同意进入 ZReel") {
                        onAccept()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(ZReelTheme.tungsten)
                    .foregroundStyle(ZReelTheme.void)
                }
            }
            .padding(24)
            .frame(width: 520)
            .background(ZReelTheme.surface, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(ZReelTheme.tungsten.opacity(0.45), lineWidth: 1))
            .shadow(color: .black.opacity(0.6), radius: 30)
        }
    }
}
