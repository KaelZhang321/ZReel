import AppKit
import CoreServices
import Foundation

/// Real-time macOS `FSEvents` directory monitor + external disk mount/unmount observer.
/// Automatically triggers debounced callbacks whenever videos are added/removed or external SSDs reconnect.
public final class FSEventsDirectoryWatcher: @unchecked Sendable {
    private var streamRef: FSEventStreamRef?
    private let queue = DispatchQueue(label: "com.kaelzhang.zreel.fsevents")
    private var debounceWork: DispatchWorkItem?
    private var mountObserver: NSObjectProtocol?
    private var unmountObserver: NSObjectProtocol?
    private var watchedPaths: [String] = []
    private let onDirectoriesChanged: @Sendable ([String]) -> Void

    public init(onDirectoriesChanged: @escaping @Sendable ([String]) -> Void) {
        self.onDirectoriesChanged = onDirectoriesChanged
        installDiskObservers()
    }

    deinit {
        stop()
        if let mountObserver { NSWorkspace.shared.notificationCenter.removeObserver(mountObserver) }
        if let unmountObserver { NSWorkspace.shared.notificationCenter.removeObserver(unmountObserver) }
    }

    public func watch(paths: [String]) {
        stop()
        let existing = paths.filter { FileManager.default.fileExists(atPath: $0) }
        self.watchedPaths = paths
        guard !existing.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagIgnoreSelf
        )

        let callback: FSEventStreamCallback = { _, clientInfo, _, _, _, _ in
            guard let clientInfo else { return }
            let watcher = Unmanaged<FSEventsDirectoryWatcher>.fromOpaque(clientInfo).takeUnretainedValue()
            watcher.scheduleDebouncedNotify()
        }

        if let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            existing as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            1.5,
            flags
        ) {
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
            self.streamRef = stream
        }
    }

    public func stop() {
        debounceWork?.cancel()
        debounceWork = nil
        if let stream = streamRef {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            streamRef = nil
        }
    }

    private func installDiskObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        mountObserver = nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.watch(paths: self.watchedPaths)
            self.scheduleDebouncedNotify()
        }
        unmountObserver = nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleDebouncedNotify()
        }
    }

    private func scheduleDebouncedNotify() {
        queue.async { [weak self] in
            guard let self else { return }
            self.debounceWork?.cancel()
            let paths = self.watchedPaths
            let cb = self.onDirectoriesChanged
            let work = DispatchWorkItem { cb(paths) }
            self.debounceWork = work
            self.queue.asyncAfter(deadline: .now() + 1.5, execute: work)
        }
    }
}
