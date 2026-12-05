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
    private let queue = DispatchQueue(label: "com.zreel.ffmpeg.remux", qos: .userInitiated)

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
        let (oldListener, oldProcess, oldConn) = lock.withLock { () -> (NWListener?, Process?, NWConnection?) in
            let l = listener
            let p = activeProcess
            let c = activeConnection
            listener = nil
            activeProcess = nil
            activeConnection = nil
            return (l, p, c)
        }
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
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        lock.withLock {
            if let prev = self.activeProcess, prev.isRunning {
                prev.terminate()
            }
            self.activeConnection?.cancel()
            self.activeProcess = process
            self.activeConnection = connection
        }

        do {
            try process.run()
        } catch {
            connection.cancel()
            return
        }

        let readHandle = stdoutPipe.fileHandleForReading
        queue.async {
            while true {
                let chunk = readHandle.availableData
                if chunk.isEmpty {
                    break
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
            connection.send(content: nil, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }
}
