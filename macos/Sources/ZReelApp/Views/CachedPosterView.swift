import AppKit
import SwiftUI
import ZReelCore

/// High-performance poster view backed by `PosterDiskCache` (NSCache RAM + SHA-256 disk cache).
struct CachedPosterView: View {
    let media: MediaItem?
    let remoteURLString: String?
    let accentHex: String
    let width: CGFloat?
    let height: CGFloat?
    var cornerRadius: CGFloat = 10
    var showEditorialFallback: Bool = true

    @State private var loadedImage: NSImage?

    init(
        media: MediaItem,
        width: CGFloat,
        height: CGFloat,
        cornerRadius: CGFloat = 10,
        showEditorialFallback: Bool = true
    ) {
        self.media = media
        self.remoteURLString = media.posterURL
        self.accentHex = media.accentHex
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
        self.showEditorialFallback = showEditorialFallback
    }

    init(urlString: String?, accentHex: String = "#E8A849", cornerRadius: CGFloat = 8) {
        self.media = nil
        self.remoteURLString = urlString
        self.accentHex = accentHex
        self.width = nil
        self.height = nil
        self.cornerRadius = cornerRadius
        self.showEditorialFallback = false
    }

    var body: some View {
        let base = ZStack(alignment: .bottomLeading) {
            LinearGradient(
                colors: [Color(hex: accentHex), ZReelTheme.void],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if let loadedImage {
                Image(nsImage: loadedImage)
                    .resizable()
                    .scaledToFill()
            } else if let media, showEditorialFallback {
                VStack(alignment: .leading, spacing: 5) {
                    Text(media.frameCode)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.65))
                    Spacer()
                    Text(media.title)
                        .font(.system(size: (width ?? 140) > 120 ? 17 : 11, weight: .bold, design: .serif))
                        .foregroundStyle(.white)
                        .lineLimit(3)
                    Text(String(media.releaseYear))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .padding((width ?? 140) > 120 ? 12 : 6)
            } else if let media {
                Text(media.frameCode)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .padding(4)
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(color: .black, radius: 3)
            } else {
                Image(systemName: "film")
                    .font(.system(size: 16))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }

        Group {
            if let width, let height {
                base.frame(width: width, height: height)
            } else {
                base
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .task(id: remoteURLString) {
            guard let urlStr = remoteURLString, !urlStr.isEmpty else {
                loadedImage = nil
                return
            }
            loadedImage = await PosterDiskCache.shared.image(for: urlStr)
        }
    }
}

/// Cinematic low-opacity, vignette-masked movie backdrop banner for the Darkroom Hero Stage.
/// Uses `media.backdropURL` when scraped, or softly blurs `media.posterURL` as an atmospheric wash.
struct CachedBackdropBannerView: View {
    let media: MediaItem
    @State private var loadedImage: NSImage?

    private var imageURL: String? {
        if let b = media.backdropURL, !b.isEmpty { return b }
        if let p = media.posterURL, !p.isEmpty { return p }
        return nil
    }

    private var hasTrueBackdrop: Bool {
        media.backdropURL?.isEmpty == false
    }

    var body: some View {
        ZStack {
            if let loadedImage {
                Image(nsImage: loadedImage)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: hasTrueBackdrop ? 5 : 26)
                    .saturation(1.1)
                    .opacity(hasTrueBackdrop ? 0.24 : 0.16)
                    .clipped()
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .black.opacity(0.95), location: 0.0),
                                .init(color: .black.opacity(0.65), location: 0.55),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        LinearGradient(
                            colors: [ZReelTheme.void.opacity(0.45), .clear, ZReelTheme.void.opacity(0.75)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.45), value: loadedImage)
        .task(id: imageURL) {
            guard let urlStr = imageURL else {
                loadedImage = nil
                return
            }
            loadedImage = await PosterDiskCache.shared.image(for: urlStr)
        }
    }
}
