import AppKit
import Observation

/// 全機能に共通のプライバシーの設定。
/// 「機密情報を扱うアプリ」は 1 か所に登録すれば、クリップボード履歴にも自動コピーにも効く。
/// 機能ごとに登録し忘れて、機密が漏れることがないようにするため。
@MainActor
@Observable
final class PrivacySettings {
    static let shared = PrivacySettings()

    /// 機密情報を扱うアプリの Bundle ID。クリップボード履歴に記録せず、自動コピーもしない。
    var sensitiveBundleIDs: [String] {
        didSet { UserDefaults.standard.set(sensitiveBundleIDs, forKey: Self.key) }
    }

    /// 機密情報（API キーなど）を含むテキストを貼り付ける前に、そのまま貼るか・伏せ字で貼るか・貼らないかを聞く。
    var confirmSecretPaste: Bool {
        didSet { UserDefaults.standard.set(confirmSecretPaste, forKey: Self.confirmKey) }
    }

    private static let key = "privacy.sensitiveApps"
    private static let confirmKey = "privacy.confirmSecretPaste"
    /// 以前はクリップボード履歴だけの設定だった。その値があれば引き継ぐ。
    private static let legacyKey = "clipboard.excludedBundleIDs"
    static let defaultSensitiveBundleIDs = [
        "com.1password.1password",
        "com.bitwarden.desktop",
        "com.apple.keychainaccess",
        "com.apple.Passwords",
    ]

    private init() {
        let d = UserDefaults.standard
        sensitiveBundleIDs = d.stringArray(forKey: Self.key)
            ?? d.stringArray(forKey: Self.legacyKey)
            ?? Self.defaultSensitiveBundleIDs
        d.register(defaults: [Self.confirmKey: true])
        confirmSecretPaste = d.bool(forKey: Self.confirmKey)
    }

    func isSensitive(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return sensitiveBundleIDs.contains(bundleID)
    }
}
