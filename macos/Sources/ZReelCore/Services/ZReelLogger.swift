import Foundation
import os

/// Centralized structured logging via Apple Unified Logging (`os.Logger`) so errors are never silently dropped.
public enum ZReelLogger {
    private static let subsystem = "com.kaelzhang.zreel"

    public static let database = Logger(subsystem: subsystem, category: "database")
    public static let sidecar = Logger(subsystem: subsystem, category: "sidecar")
    public static let player = Logger(subsystem: subsystem, category: "player")
    public static let sync = Logger(subsystem: subsystem, category: "sync")
    public static let cast = Logger(subsystem: subsystem, category: "cast")
    public static let security = Logger(subsystem: subsystem, category: "security")
}
