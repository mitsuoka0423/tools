import AppKit
import ApplicationServices
import Observation

/// Accessibility（アクセシビリティ）権限の状態を監視する。
@MainActor
@Observable
final class AccessibilityPermission {
    static let shared = AccessibilityPermission()

    /// システム設定での項目名（macOS 27.0〜27.2）。macOS 26 までは「アクセシビリティ」だった。
    /// macOS 27.3 のベータ版でまた変わっているので、画面に出す項目名はここだけに書く。
    static let settingsPaneName = "デバイスの制御とデータへのアクセス"

    private(set) var isTrusted = AXIsProcessTrusted()
    @ObservationIgnored private var timer: Timer?

    private init() {
        // 許可されたかどうかはシステムから通知されないので、未許可の間だけ確認し続ける。
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
            MainActor.assumeIsolated { AccessibilityPermission.shared.refresh() }
        }
    }

    func refresh() {
        let trusted = AXIsProcessTrusted()
        if trusted != isTrusted { isTrusted = trusted }
    }

    /// システムの許可ダイアログを出す。
    func request() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
