import Foundation
import LocalAuthentication

public enum AppLockService {
    /// Checks whether Touch ID / Biometrics or macOS system password authentication is available.
    public static func isAuthenticationAvailable() -> Bool {
        let context = LAContext()
        var err: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err)
    }

    public static func biometryLabel() -> String {
        let context = LAContext()
        var err: NSError?
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err)
        switch context.biometryType {
        case .touchID: return "Touch ID"
        case .faceID: return "Face ID"
        case .opticID: return "Optic ID"
        default: return "系统密码"
        }
    }

    /// Prompts macOS Touch ID / system password to unlock the ZReel cinema library.
    public static func authenticate(reason: String = "解锁 ZReel 私人影院电影库") async -> Bool {
        let context = LAContext()
        context.localizedCancelTitle = "取消"
        var err: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
            ZReelLogger.security.warning("LocalAuthentication unavailable: \(err?.localizedDescription ?? "unknown", privacy: .public)")
            return false
        }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            ZReelLogger.security.info("Authentication cancelled or failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
