import AppKit
import Foundation

public enum KeybindingPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case vlc = "VLC"
    case iina = "IINA"
    case potplayer = "PotPlayer"

    public var id: String { rawValue }

    public var summary: String {
        switch self {
        case .vlc:
            return "Space 播放/暂停 · ←/→ ±10s · E 逐帧 · [/] 变速 · Shift+L A-B循环 · S 截图"
        case .iina:
            return "Space 播放/暂停 · ←/→ ±5s · . 逐帧 · [/] 变速 · L A-B循环 · Cmd+S 截图"
        case .potplayer:
            return "Space 播放/暂停 · ←/→ ±5s · F 逐帧 · C/X 变速 · [/] A-B循环 · Ctrl+E 截图"
        }
    }

    public var seekStepSeconds: Double {
        switch self {
        case .vlc: return 10.0
        case .iina, .potplayer: return 5.0
        }
    }

    public func matchAction(character: String) -> PlayerKeyAction? {
        let ch = character.lowercased()
        switch self {
        case .vlc:
            switch ch {
            case " ": return .togglePlayPause
            case "e": return .frameStepForward
            case "[": return .speedDown
            case "]": return .speedUp
            case "l": return .cycleABLoop
            case "s": return .screenshot
            case "v": return .cycleSubtitle
            default: return nil
            }
        case .iina:
            switch ch {
            case " ": return .togglePlayPause
            case ".": return .frameStepForward
            case ",": return .frameStepBackward
            case "[": return .speedDown
            case "]": return .speedUp
            case "l": return .cycleABLoop
            case "s": return .screenshot
            case "v": return .cycleSubtitle
            default: return nil
            }
        case .potplayer:
            switch ch {
            case " ": return .togglePlayPause
            case "f": return .frameStepForward
            case "d": return .frameStepBackward
            case "x": return .speedDown
            case "c": return .speedUp
            case "[": return .cycleABLoop
            case "e": return .screenshot
            case "l": return .cycleSubtitle
            default: return nil
            }
        }
    }
}

public enum PlayerKeyAction: Equatable, Sendable {
    case togglePlayPause
    case seekForward
    case seekBackward
    case frameStepForward
    case frameStepBackward
    case speedUp
    case speedDown
    case cycleABLoop
    case screenshot
    case cycleSubtitle
}

public enum ExternalPlayerApp: String, CaseIterable, Identifiable, Sendable {
    case iina = "IINA"
    case vlc = "VLC"
    case infuse = "Infuse"

    public var id: String { rawValue }

    public var bundlePath: String {
        switch self {
        case .iina: return "/Applications/IINA.app"
        case .vlc: return "/Applications/VLC.app"
        case .infuse: return "/Applications/Infuse.app"
        }
    }

    public var isInstalled: Bool {
        FileManager.default.fileExists(atPath: bundlePath)
    }

    @MainActor
    public static func open(url: URL, in player: ExternalPlayerApp) -> Bool {
        guard player.isInstalled else { return false }
        let appURL = URL(fileURLWithPath: player.bundlePath)
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config)
        return true
    }
}
