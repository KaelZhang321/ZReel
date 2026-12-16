import AppKit
import Foundation
import UniformTypeIdentifiers
import ZReelCore

extension AppState {
    private var comicCoverCacheDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return appSupport.appendingPathComponent("ZReel/comic_covers", isDirectory: true)
    }

    /// Presents a native multi-selection picker accepting both `.zip`/`.cbz` files and folders containing ZIP comics.
    func pickAndImportZipComics() {
        let panel = NSOpenPanel()
        panel.title = "批量导入 ZIP 漫画或包含 ZIP 漫画的文件夹"
        panel.message = "支持同时多选 .zip / .cbz 漫画文件与嵌套文件夹，自动递归扫描、按目录归组并去重"
        panel.prompt = "开始导入"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true

        var types: [UTType] = [.zip, .folder]
        if let cbzType = UTType(filenameExtension: "cbz") {
            types.append(cbzType)
        }
        panel.allowedContentTypes = types

        if panel.runModal() == .OK, !panel.urls.isEmpty {
            importComicURLs(panel.urls)
        }
    }

    /// Batch imports mixed `.zip`/`.cbz` files and directories recursively on a background worker.
    func importComicURLs(_ urls: [URL]) {
        guard !urls.isEmpty, !isImportingComics else { return }
        guard let dbPath = database?.path else {
            showToast("本地媒体库尚未初始化")
            return
        }
        let coversDir = comicCoverCacheDirectory
        isImportingComics = true
        showToast("正在递归扫描并批量导入 ZIP 漫画...")

        Task.detached(priority: .userInitiated) {
            do {
                let workerDB = try LibraryDatabase(path: dbPath)
                let report = try ComicBatchImporter.importComics(
                    from: urls,
                    database: workerDB,
                    coverCacheDirectory: coversDir
                )
                await MainActor.run {
                    self.isImportingComics = false
                    self.lastComicImportReport = report
                    self.reloadLibrary()
                    if let first = report.importedItems.first {
                        self.selectedCollectionId = nil
                        self.activeDirectorFilter = nil
                        self.libraryFilter = .comics
                        self.selectedMediaId = first.id
                        self.activeSpace = .library
                    }
                    self.showToast(report.summaryText)
                }
            } catch {
                await MainActor.run {
                    self.isImportingComics = false
                    self.showToast("批量导入 ZIP 漫画失败：\(error.localizedDescription)")
                }
            }
        }
    }

    /// Opens a ZIP/CBZ comic in the built-in darkroom comic reader without unpacking to disk.
    func openComic(_ media: MediaItem) {
        guard media.mediaType == .comic, let src = media.sources.first else { return }
        let url = URL(fileURLWithPath: src.uri)
        do {
            let archive = try ZipComicArchive.open(at: url)
            guard !archive.pages.isEmpty else {
                showToast("该 ZIP 归档中未发现有效图片页")
                return
            }
            if isPlaying {
                playerEngine.pause()
                isPlaying = false
            }
            activeReadingComic = media
            activeComicArchive = archive
            let savedPage = Int(media.activity.progressSeconds)
            currentComicPageIndex = max(0, min(archive.pages.count - 1, savedPage))
            activeSpace = .theater
            showToast("已打开漫画《\(media.title)》（共 \(archive.pages.count) 页）")
        } catch {
            showToast("无法打开 ZIP 漫画：\(error.localizedDescription)")
        }
    }

    func updateComicPage(_ newIndex: Int) {
        guard let comic = activeReadingComic, let archive = activeComicArchive else { return }
        let clamped = max(0, min(archive.pages.count - 1, newIndex))
        currentComicPageIndex = clamped

        if let idx = mediaItems.firstIndex(where: { $0.id == comic.id }) {
            mediaItems[idx].activity.progressSeconds = Double(clamped)
            mediaItems[idx].activity.durationSeconds = Double(archive.pages.count)
            mediaItems[idx].activity.watchStatus = clamped >= archive.pages.count - 1 ? .watched : .watching
            activeReadingComic = mediaItems[idx]
            try? database?.updateActivity(mediaItems[idx].activity)
        }
    }

    func closeComicReader() {
        activeReadingComic = nil
        activeComicArchive = nil
        activeSpace = .library
    }
}
