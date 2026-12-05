import Foundation
import Network

/// Transparent localhost HTTP fMP4 remux bridge powered by local `ffmpeg` (if installed or bundled).
/// Allows native macOS `AVPlayer` + Apple VideoToolbox hardware decoding to play `.mkv`/`.avi`/`.ts`/`.webm`
/// containers and DTS/TrueHD/AC3/EAC3 audio tracks with zero video re-encoding (`-c:v copy`).
public final class FFmpegRemuxStreamBridge: @unchecked Sendable {
    public static let remuxExtensions: Set<String> = [
        "mkv", "avi", "flv", "wmv", "ts", "m2ts", "webm", "rmvb", "vob"
    ]

    private let lock = NSLock()
    private var listener: NWListener?
    private var activeProcess: Process?
    private var activeConnection: NWConnection?
    private var activeStderrHandle: FileHandle?
    private var intentionalStop: Bool = false
    private let queue = DispatchQueue(label: "com.zreel.ffmpeg.remux", qos: .userInitiated)

    public var onRemuxProgress: (@Sendable (Int64) -> Void)?
    public var onError: (@Sendable (String) -> Void)?

    public init() {}

    deinit {
        stop()
    }

    /// Returns true if the URL or its original filename uses a container unsupported natively by AVFoundation.
    public static func needsRemux(url: URL, suggestedFilename: String? = nil) -> Bool {
        let urlExt = url.pathExtension.lowercased()
        if remuxExtensions.contains(urlExt) {
            return true
        }
        if let name = suggestedFilename {
            let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
            if remuxExtensions.contains(ext) {
                return true
            }
        }
        return false
    }

    /// Discovers a usable `ffmpeg` binary in app bundle Helpers, Homebrew, user local bin, or PATH.
    public static func locateFFmpeg() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []

        if let bundleHelpers = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/ffmpeg") as URL? {
            candidates.append(bundleHelpers)
        }
        let home = fm.homeDirectoryForCurrentUser.path
        candidates.append(contentsOf: [
            URL(fileURLWithPath: "\(home)/.local/bin/ffmpeg"),
            URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"),
            URL(fileURLWithPath: "/opt/homebrew/opt/ffmpeg@7/bin/ffmpeg"),
            URL(fileURLWithPath: "/usr/local/bin/ffmpeg"),
            URL(fileURLWithPath: "/usr/bin/ffmpeg"),
        ])

        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                candidates.append(URL(fileURLWithPath: String(dir)).appendingPathComponent("ffmpeg"))
            }
        }

        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    /// Starts an ephemeral 127.0.0.1 HTTP server that remuxes `sourceURL` into fragmented MP4 on demand.
    public func startRemuxStream(
        sourceURL: URL,
        startTimeSeconds: Double = 0,
        headers: [String: String] = [:],
        preferHEVCTag: Bool = false
    ) throws -> URL {
        stop()

        guard let ffmpegURL = Self.locateFFmpeg() else {
            throw ZReelError.invalidParameter("未检测到本地 ffmpeg，无法转封装 MKV/DTS（可通过 brew install ffmpeg 启用）")
        }

        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)

        let listener = try NWListener(using: params)
        let readySemaphore = DispatchSemaphore(value: 0)
        var boundPort: UInt16 = 0
        var startError: Error?

        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                boundPort = listener.port?.rawValue ?? 0
                readySemaphore.signal()
            case .failed(let err):
                startError = err
                readySemaphore.signal()
            default:
                break
            }
        }

        listener.newConnectionHandler = { [weak self] connection in
            self?.handleIncomingConnection(
                connection,
                ffmpegURL: ffmpegURL,
                sourceURL: sourceURL,
                startTimeSeconds: startTimeSeconds,
                headers: headers,
                preferHEVCTag: preferHEVCTag
            )
        }

        listener.start(queue: queue)
        let waitResult = readySemaphore.wait(timeout: .now() + 3.0)
        if waitResult == .timedOut || boundPort == 0 {
            listener.cancel()
            throw startError ?? ZReelError.networkError("FFmpeg 本地转封装服务启动超时")
        }

        lock.withLock {
            self.listener = listener
        }

        return URL(string: "http://127.0.0.1:\(boundPort)/zreel-remux.mp4")!
    }

    public func stop() {
        let (oldListener, oldProcess, oldConn, oldErr) = lock.withLock { () -> (NWListener?, Process?, NWConnection?, FileHandle?) in
            let l = listener
            let p = activeProcess
            let c = activeConnection
            let e = activeStderrHandle
            listener = nil
            activeProcess = nil
            activeConnection = nil
            activeStderrHandle = nil
            intentionalStop = true
            return (l, p, c, e)
        }
        oldErr?.readabilityHandler = nil
        if let proc = oldProcess, proc.isRunning {
            proc.terminate()
        }
        oldConn?.cancel()
        oldListener?.cancel()
    }

    private func handleIncomingConnection(
        _ connection: NWConnection,
        ffmpegURL: URL,
        sourceURL: URL,
        startTimeSeconds: Double,
        headers: [String: String],
        preferHEVCTag: Bool
    ) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, error in
            guard let self, error == nil, let data, let requestText = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }

            let isHead = requestText.hasPrefix("HEAD ")
            let responseHead = [
                "HTTP/1.1 200 OK",
                "Content-Type: video/mp4",
                "Cache-Control: no-store",
                "Connection: close",
                "",
                ""
            ].joined(separator: "\r\n")

            connection.send(content: Data(responseHead.utf8), completion: .contentProcessed { [weak self] sendErr in
                guard let self, sendErr == nil else {
                    connection.cancel()
                    return
                }
                if isHead {
                    connection.cancel()
                    return
                }
                self.streamFFmpegOutput(
                    to: connection,
                    ffmpegURL: ffmpegURL,
                    sourceURL: sourceURL,
                    startTimeSeconds: startTimeSeconds,
                    headers: headers,
                    preferHEVCTag: preferHEVCTag
                )
            })
        }
    }

    private static func probeIsHEVC(ffmpegURL: URL, sourceURL: URL, headers: [String: String]) -> Bool {
        let ffprobeURL = ffmpegURL.deletingLastPathComponent().appendingPathComponent("ffprobe")
        guard FileManager.default.isExecutableFile(atPath: ffprobeURL.path) else { return false }

        let proc = Process()
        proc.executableURL = ffprobeURL
        var args = ["-v", "error", "-analyzeduration", "2000000", "-probesize", "2000000"]
        if !sourceURL.isFileURL && !headers.isEmpty {
            let headerBlob = headers.map { "\($0.key): \($0.value)" }.joined(separator: "\r\n") + "\r\n"
            args += ["-headers", headerBlob]
        }
        args += [
            "-select_streams", "v:0",
            "-show_entries", "stream=codec_name",
            "-of", "default=nw=1:nk=1",
            sourceURL.isFileURL ? sourceURL.path : sourceURL.absoluteString
        ]
        proc.arguments = args
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in done.signal() }
        do {
            try proc.run()
        } catch {
            return false
        }
        if done.wait(timeout: .now() + 3.0) == .timedOut {
            if proc.isRunning { proc.terminate() }
            return false
        }
        let output = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        return output == "hevc" || output == "h265"
    }

    private func streamFFmpegOutput(
        to connection: NWConnection,
        ffmpegURL: URL,
        sourceURL: URL,
        startTimeSeconds: Double,
        headers: [String: String],
        preferHEVCTag: Bool
    ) {
        let useHEVCTag = preferHEVCTag || Self.probeIsHEVC(ffmpegURL: ffmpegURL, sourceURL: sourceURL, headers: headers)

        let process = Process()
        process.executableURL = ffmpegURL

        var args: [String] = ["-hide_banner", "-loglevel", "error"]
        if !sourceURL.isFileURL && !headers.isEmpty {
            let headerBlob = headers.map { "\($0.key): \($0.value)" }.joined(separator: "\r\n") + "\r\n"
            args += ["-headers", headerBlob]
        }
        if startTimeSeconds > 0.5 {
            args += ["-ss", String(format: "%.2f", startTimeSeconds)]
        }

        let inputArg = sourceURL.isFileURL ? sourceURL.path : sourceURL.absoluteString
        args += [
            "-i", inputArg,
            "-map", "0:v:0",
            "-map", "0:a:0?",
            "-c:v", "copy",
        ]
        if useHEVCTag {
            args += ["-tag:v", "hvc1"]
        }
        args += [
            "-c:a", "aac",
            "-b:a", "256k",
            "-ac", "2",
            "-f", "mp4",
            "-movflags", "frag_keyframe+empty_moov+default_base_moof",
            "pipe:1"
        ]
        process.arguments = args

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let errLock = NSLock()
        final class StderrAccumulator: @unchecked Sendable {
            private let lock = NSLock()
            private var buffer = Data()
            func append(_ data: Data) {
                guard !data.isEmpty else { return }
                lock.withLock {
                    if buffer.count < 8192 {
                        buffer.append(data.prefix(8192 - buffer.count))
                    }
                }
            }
            func summary() -> String {
                lock.withLock {
                    String(data: buffer, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                }
            }
        }
        let stderrAcc = StderrAccumulator()
        let errRead = stderrPipe.fileHandleForReading
        errRead.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            stderrAcc.append(data)
        }
        _ = errLock

        lock.withLock {
            self.intentionalStop = false
            self.activeStderrHandle?.readabilityHandler = nil
            if let prev = self.activeProcess, prev.isRunning {
                prev.terminate()
            }
            self.activeConnection?.cancel()
            self.activeProcess = process
            self.activeConnection = connection
            self.activeStderrHandle = errRead
        }

        let progressCb = self.onRemuxProgress
        let errorCb = self.onError

        do {
            try process.run()
        } catch {
            errRead.readabilityHandler = nil
            errorCb?("无法启动本地 ffmpeg 转封装进程：\(error.localizedDescription)")
            connection.cancel()
            return
        }

        let readHandle = stdoutPipe.fileHandleForReading
        queue.async { [weak self] in
            var totalSent: Int64 = 0
            var lastReported: Int64 = 0
            while true {
                let chunk = readHandle.availableData
                if chunk.isEmpty {
                    break
                }
                totalSent += Int64(chunk.count)
                if lastReported == 0 || totalSent - lastReported >= 131_072 {
                    lastReported = totalSent
                    progressCb?(totalSent)
                }
                let sendSem = DispatchSemaphore(value: 0)
                var failed = false
                connection.send(content: chunk, completion: .contentProcessed { err in
                    if err != nil { failed = true }
                    sendSem.signal()
                })
                _ = sendSem.wait(timeout: .now() + 5.0)
                if failed {
                    if process.isRunning { process.terminate() }
                    break
                }
            }

            if process.isRunning {
                process.waitUntilExit()
            }
            errRead.readabilityHandler = nil
            let wasStopped = self?.lock.withLock { self?.intentionalStop ?? true } ?? true
            if !wasStopped && (process.terminationStatus != 0 || totalSent == 0) {
                let detail = stderrAcc.summary()
                let msg = detail.isEmpty
                    ? "FFmpeg 转封装异常退出（状态码 \(process.terminationStatus)），可尝试使用外部播放器（IINA / VLC）打开"
                    : "FFmpeg 转封装失败：\(detail.prefix(240))"
                errorCb?(msg)
            }

            connection.send(content: nil, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }

    /// Selects the preferred text subtitle relative stream index (`0:s:<idx>`) from a local container,
    /// prioritizing Chinese tracks (`chi`/`zho`/`zh`/`chs`/`cht`) and skipping bitmap-only tracks (PGS/VobSub).
    public static func selectPreferredEmbeddedSubtitleIndex(ffprobeCSV: String) -> Int? {
        let bitmapCodecs: Set<String> = ["hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle", "xsub"]
        var firstTextIndex: Int?
        var subtitleCounter = 0

        for rawLine in ffprobeCSV.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let cols = line.split(separator: ",", omittingEmptySubsequences: false).map {
                String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            let currentIdx = subtitleCounter
            subtitleCounter += 1

            let codec = cols.count >= 2 ? cols[1] : ""
            if bitmapCodecs.contains(codec) {
                continue
            }
            if firstTextIndex == nil {
                firstTextIndex = currentIdx
            }
            let meta = cols.dropFirst(2).joined(separator: " ")
            if meta.contains("chi") || meta.contains("zho") || meta.contains("zh")
                || meta.contains("chs") || meta.contains("cht")
                || meta.contains("中文") || meta.contains("简体") || meta.contains("繁体") {
                return currentIdx
            }
        }
        return firstTextIndex
    }

    /// Extracts an embedded text subtitle track (e.g. `.mkv` internal SRT/ASS) from a local video file
    /// into a temporary `.srt` file ready for ZReel's bilingual subtitle overlay.
    public static func extractEmbeddedSubtitle(
        from sourceURL: URL,
        outputDirectory: URL = FileManager.default.temporaryDirectory
    ) async -> URL? {
        guard sourceURL.isFileURL, let ffmpegURL = locateFFmpeg() else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let result = extractEmbeddedSubtitleSync(
                    ffmpegURL: ffmpegURL,
                    sourceURL: sourceURL,
                    outputDirectory: outputDirectory
                )
                continuation.resume(returning: result)
            }
        }
    }

    private static func extractEmbeddedSubtitleSync(
        ffmpegURL: URL,
        sourceURL: URL,
        outputDirectory: URL
    ) -> URL? {
        var subRelativeIndex = 0
        let ffprobeURL = ffmpegURL.deletingLastPathComponent().appendingPathComponent("ffprobe")
        if FileManager.default.isExecutableFile(atPath: ffprobeURL.path) {
            let probe = Process()
            probe.executableURL = ffprobeURL
            probe.arguments = [
                "-v", "error",
                "-select_streams", "s",
                "-show_entries", "stream=index,codec_name:stream_tags=language,title",
                "-of", "csv=p=0",
                sourceURL.path
            ]
            let outPipe = Pipe()
            probe.standardOutput = outPipe
            probe.standardError = FileHandle.nullDevice
            let sem = DispatchSemaphore(value: 0)
            probe.terminationHandler = { _ in sem.signal() }
            if (try? probe.run()) != nil {
                if sem.wait(timeout: .now() + 4.0) == .timedOut {
                    if probe.isRunning { probe.terminate() }
                } else {
                    let csv = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    if csv.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return nil
                    }
                    guard let chosen = selectPreferredEmbeddedSubtitleIndex(ffprobeCSV: csv) else {
                        return nil
                    }
                    subRelativeIndex = chosen
                }
            }
        }

        let subDir = outputDirectory.appendingPathComponent("ZReelEmbeddedSubs", isDirectory: true)
        try? FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let base = sourceURL.deletingPathExtension().lastPathComponent
        let outURL = subDir.appendingPathComponent("\(base)-s\(subRelativeIndex).srt")

        let extract = Process()
        extract.executableURL = ffmpegURL
        extract.arguments = [
            "-hide_banner", "-loglevel", "error",
            "-y",
            "-i", sourceURL.path,
            "-map", "0:s:\(subRelativeIndex)",
            "-c:s", "srt",
            outURL.path
        ]
        extract.standardOutput = FileHandle.nullDevice
        extract.standardError = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        extract.terminationHandler = { _ in done.signal() }
        do {
            try extract.run()
        } catch {
            return nil
        }
        if done.wait(timeout: .now() + 12.0) == .timedOut {
            if extract.isRunning { extract.terminate() }
            return nil
        }
        guard extract.terminationStatus == 0,
              let size = (try? outURL.resourceValues(forKeys: [.fileSizeKey]).fileSize),
              size > 16 else {
            try? FileManager.default.removeItem(at: outURL)
            return nil
        }
        return outURL
    }

    /// Downloads an HLS (`.m3u8`) or HTTP direct stream (e.g., 115 Cloud Drive) to a local `.mp4` file
    /// using lossless remux (`-c copy -bsf:a aac_adtstoasc -movflags +faststart`, falling back to AAC audio transcode if needed).
    public static func downloadStreamToMP4(
        sourceURL: URL,
        headers: [String: String] = [:],
        outputURL: URL
    ) async throws -> Int64 {
        guard let ffmpegURL = locateFFmpeg() else {
            throw ZReelError.invalidParameter("未检测到本地或内置 ffmpeg，无法离线下载媒体流")
        }
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let result = runDownloadSync(
                    ffmpegURL: ffmpegURL,
                    sourceURL: sourceURL,
                    headers: headers,
                    outputURL: outputURL
                )
                continuation.resume(with: result)
            }
        }
    }

    private static func runDownloadSync(
        ffmpegURL: URL,
        sourceURL: URL,
        headers: [String: String],
        outputURL: URL
    ) -> Result<Int64, Error> {
        let isHLS = sourceURL.absoluteString.lowercased().contains(".m3u8")
            || sourceURL.absoluteString.lowercased().contains("/hls/proxy")

        func attempt(copyAudio: Bool) -> (status: Int32, stderr: String) {
            let proc = Process()
            proc.executableURL = ffmpegURL
            var args = ["-hide_banner", "-loglevel", "error", "-y"]
            if !sourceURL.isFileURL && !headers.isEmpty {
                let blob = headers.map { "\($0.key): \($0.value)" }.joined(separator: "\r\n") + "\r\n"
                args += ["-headers", blob]
            }
            if isHLS {
                args += ["-allowed_extensions", "ALL", "-protocol_whitelist", "file,http,https,tcp,tls,crypto"]
            }
            args += ["-i", sourceURL.isFileURL ? sourceURL.path : sourceURL.absoluteString]
            if copyAudio {
                args += ["-c", "copy"]
                if isHLS {
                    args += ["-bsf:a", "aac_adtstoasc"]
                }
            } else {
                args += ["-c:v", "copy", "-c:a", "aac", "-b:a", "192k"]
            }
            args += ["-movflags", "+faststart", outputURL.path]
            proc.arguments = args

            let errPipe = Pipe()
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = errPipe

            let sem = DispatchSemaphore(value: 0)
            proc.terminationHandler = { _ in sem.signal() }
            do {
                try proc.run()
            } catch {
                return (-1, error.localizedDescription)
            }
            sem.wait()
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (proc.terminationStatus, errText)
        }

        var outcome = attempt(copyAudio: true)
        if outcome.status != 0 {
            try? FileManager.default.removeItem(at: outputURL)
            outcome = attempt(copyAudio: false)
        }
        guard outcome.status == 0,
              let size = (try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize),
              size > 1024 else {
            try? FileManager.default.removeItem(at: outputURL)
            let msg = outcome.stderr.isEmpty ? "FFmpeg 下载退出码 \(outcome.status)" : String(outcome.stderr.prefix(240))
            return .failure(ZReelError.networkError("离线保存失败：\(msg)"))
        }
        return .success(Int64(size))
    }
}
