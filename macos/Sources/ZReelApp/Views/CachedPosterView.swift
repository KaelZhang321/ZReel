import AppKit
import SwiftUI
import ZReelCore

/// High-performance poster view backed by `PosterDiskCache` (NSCache RAM + SHA-256 disk cache).
struct CachedPosterView: View {
    let media: MediaItem
    let width: CGFloat
    let height: CGFloat
    var cornerRadius: CGFloat = 10
    var showEditorialFallback: Bool = true

    @State private var loadedImage: NSImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(
                colors: [Color(hex: media.accentHex), ZReelTheme.void],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if let loadedImage {
                Image(nsImage: loadedImage)
                    .resizable()
                    .scaledToFill()
            } else if showEditorialFallback {
                VStack(alignment: .leading, spacing: 5) {
                    Text(media.frameCode)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.65))
                    Spacer()
                    Text(media.title)
                        .font(.system(size: width > 120 ? 17 : 11, weight: .bold, design: .serif))
                        .foregroundStyle(.white)
                        .lineLimit(3)
                    Text(String(media.releaseYear))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .padding(width > 120 ? 12 : 6)
            } else {
                Text(media.frameCode)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .padding(4)
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(color: .black, radius: 3)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .task(id: media.posterURL) {
            guard let urlStr = media.posterURL, !urlStr.isEmpty else {
                loadedImage = nil
                return
            }
            loadedImage = await PosterDiskCache.shared.image(for: urlStr)
        }
    }
}
