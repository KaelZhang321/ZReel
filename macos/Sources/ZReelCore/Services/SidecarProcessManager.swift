import CryptoKit
import Foundation

public struct SidecarReadyEvent: Codable, Sendable {
    public let event: String
    public let engine: String?
    public let version: String?
    public let librqbit: String?
    public let listen: String?
    public let port: Int
    public let cacheDir: String?

    enum CodingKeys: String, CodingKey {
        case event
        case engine
        case version
        case librqbit
        case listen
        case port
        case cacheDir = "cache_dir"
    }
}

/// Manages the lifecycle of the bundled Rust `zreel-engine` (librqbit) sidecar process.
/// Generates a random per-launch Bearer token, binds strictly to 127.0.0.1, and cleans up on exit.
public final class SidecarProcessManager: @unchecked Sendable {
    private var process: Process?
    private var stderrHandle: FileHandle?
    private let lock = NSLock()
    public private(set) var activeClient: SidecarClient?
    public private(set) var readyEvent: SidecarReadyEvent?
    public private(set) var binaryPath: String?

    public init() {}

    deinit {
        stop()
    }

    public var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return process?.isRunning ?? false
    }

    /// Discovers `zreel-engine` binary from App bundle Helpers, env override, or local Cargo build outputs.
    public static func locateEngineBinary(customPath: String? = nil) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []

        if let customPath, !customPath.isEmpty {
            candidates.append(URL(fileURLWithPath: customPath))
        }
        if let envPath = ProcessInfo.processInfo.environment["ZREEL_ENGINE_PATH"], !envPath.isEmpty {
            candidates.append(URL(fileURLWithPath: envPath))
        }

        // Bundled helper inside ZReel.app/Contents/Helpers/zreel-engine
        candidates.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/zreel-engine"))

        // Relative paths when running via `swift run ZReel` inside macos/
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("engine/target/release/zreel-engine"))
        candidates.append(cwd.appendingPathComponent("engine/target/debug/zreel-engine"))
        candidates.append(cwd.deletingLastPathComponent().appendingPathComponent("engine/target/release/zreel-engine"))
        candidates.append(cwd.deletingLastPathComponent().appendingPathComponent("engine/target/debug/zreel-engine"))

        // Source-relative fallback for Xcode / SwiftPM builds
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Services
            .deletingLastPathComponent() // ZReelCore
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // macos
            .deletingLastPathComponent() // repo root
        candidates.append(sourceURL.appendingPathComponent("engine/target/release/zreel-engine"))
        candidates.append(sourceURL.appendingPathComponent("engine/target/debug/zreel-engine"))

        for url in candidates {
            if fm.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    public static func defaultCacheDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return caches.appendingPathComponent("ZReel/torrents", isDirectory: true)
    }

    public static func generateBearerToken() -> String {
        let key = SymmetricKey(size: .bits256)
        return key.withUnsafeBytes { bytes in
            bytes.map { String(format: "%02x", $0) }.joined()
        }
    }

    /// Starts the Rust sidecar on an ephemeral localhost port with a fresh random Bearer token.
    /// If the binary cannot be found, probes default port 19527 in case a standalone sidecar is already running.
    @discardableResult
    public func start(
        cacheDirectory: URL = SidecarProcessManager.defaultCacheDirectory(),
        customBinaryPath: String? = nil,
        preferredPort: Int = 0,
        socksProxyURL: String = "",
        bindDeviceName: String = "",
        anonymousMode: Bool = false,
        downloadLimitBps: Int = 0,
        uploadLimitBps: Int = 0
    ) async throws -> SidecarClient {
        if isRunning, let client = activeClient {
            return client
        }

        guard let engineURL = Self.locateEngineBinary(customPath: customBinaryPath) else {
            // Fallback: check if user manually launched zreel-engine on 19527
            let fallback = SidecarClient(port: 19527, bearerToken: "")
            if let health = try? await fallback.checkHealth(), health.status == "ok" {
                self.activeClient = fallback
                return fallback
            }
            throw ZReelError.sidecarUnavailable("未找到 zreel-engine 二进制，请先在 engine/ 目录执行 cargo build")
        }

        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let token = Self.generateBearerToken()

        var args = [
            "--port", "\(preferredPort)",
            "--token", token,
            "--cache-dir", cacheDirectory.path
        ]
        if !socksProxyURL.trimmingCharacters(in: .whitespaces).isEmpty {
            args.append(contentsOf: ["--socks-proxy", socksProxyURL.trimmingCharacters(in: .whitespaces)])
        }
        if !bindDeviceName.trimmingCharacters(in: .whitespaces).isEmpty {
            args.append(contentsOf: ["--bind-device", bindDeviceName.trimmingCharacters(in: .whitespaces)])
        }
        if anonymousMode {
            args.append("--anonymous")
        }
        if downloadLimitBps > 0 {
            args.append(contentsOf: ["--download-limit", "\(downloadLimitBps)"])
        }
        if uploadLimitBps > 0 {
            args.append(contentsOf: ["--upload-limit", "\(uploadLimitBps)"])
        }

        let proc = Process()
        proc.executableURL = engineURL
        proc.arguments = args

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        // Continuously drain stderr so the 64KB macOS pipe buffer can never fill up and deadlock zreel-engine.
        let errRead = stderrPipe.fileHandleForReading
        errRead.readabilityHandler = { handle in
            _ = handle.availableData
        }

        try proc.run()

        lock.withLock {
            self.process = proc
            self.stderrHandle = errRead
            self.binaryPath = engineURL.path
        }

        // Read the ready JSON line emitted by zreel-engine on stdout
        let ready = try await readReadyEvent(from: stdoutPipe.fileHandleForReading, timeoutSeconds: 12.0)
        let client = SidecarClient(port: ready.port, bearerToken: token)

        lock.withLock {
            self.readyEvent = ready
            self.activeClient = client
        }

        return client
    }

    public func stop() {
        lock.lock()
        let proc = self.process
        let errHandle = self.stderrHandle
        self.process = nil
        self.stderrHandle = nil
        self.activeClient = nil
        self.readyEvent = nil
        lock.unlock()

        errHandle?.readabilityHandler = nil
        guard let proc, proc.isRunning else { return }
        proc.terminate()
    }

    private func readReadyEvent(from handle: FileHandle, timeoutSeconds: Double) async throws -> SidecarReadyEvent {
        try await withCheckedThrowingContinuation { continuation in
            let queue = DispatchQueue(label: "com.kaelzhang.zreel.sidecar.ready")
            var settled = false
            let settleLock = NSLock()

            func finish(_ result: Result<SidecarReadyEvent, Error>) {
                settleLock.lock()
                defer { settleLock.unlock() }
                guard !settled else { return }
                settled = true
                continuation.resume(with: result)
            }

            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                finish(.failure(ZReelError.sidecarUnavailable("Rust Sidecar 启动超时")))
            }

            queue.async {
                var buffer = Data()
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        finish(.failure(ZReelError.sidecarUnavailable("Rust Sidecar 意外退出")))
                        return
                    }
                    buffer.append(chunk)
                    while let nlIdx = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                        let lineData = Data(buffer[..<nlIdx])
                        buffer.removeSubrange(...nlIdx)
                        if let event = try? JSONDecoder().decode(SidecarReadyEvent.self, from: lineData),
                           event.event == "ready" {
                            finish(.success(event))
                            return
                        }
                    }
                }
            }
        }
    }
}
