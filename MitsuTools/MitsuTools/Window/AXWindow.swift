import AppKit
import ApplicationServices

/// Accessibility API で操作するほかのアプリのウィンドウ。
struct AXWindow {
    let element: AXUIElement

    /// いま操作対象になっている（最前面アプリのフォーカス中の）ウィンドウ。
    static func focused() -> AXWindow? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return AXWindow(element: value as! AXUIElement)
    }

    /// アプリの全ウィンドウ。応答しないアプリで固まらないよう、待つ時間を短くしておく。
    static func windows(of pid: pid_t) -> [AXWindow] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let elements = value as? [AXUIElement] else { return [] }
        return elements.map(AXWindow.init)
    }

    func isSame(as other: AXWindow) -> Bool { CFEqual(element, other.element) }

    /// ウィンドウがまだあるか。閉じたウィンドウや終了したアプリの要素は無効になる。
    /// 別の Space にあるウィンドウや最小化したウィンドウは、一覧に出なくても要素は有効のまま。
    var exists: Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value) != .invalidUIElement
    }

    var pid: pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return pid
    }

    /// タイルに並べてよいウィンドウか。通常のウィンドウで、最小化・フルスクリーンではなく、大きさを変えられるもの。
    var isTileable: Bool {
        guard string(kAXRoleAttribute) == kAXWindowRole, string(kAXSubroleAttribute) == kAXStandardWindowSubrole,
              bool(kAXMinimizedAttribute) != true, bool("AXFullScreen") != true else { return false }
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &settable) == .success && settable.boolValue
    }

    /// このウィンドウを前面に出してフォーカスする。
    func focus() {
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        // 前面でないアプリからの activate() だけでは切り替わらないことがあるので、AX の frontmost でも前面にする。
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    /// 左上原点の座標系でのフレーム。
    var frame: CGRect? {
        guard let position = point(kAXPositionAttribute), let size = size(kAXSizeAttribute) else { return nil }
        return CGRect(origin: position, size: size)
    }

    /// 画面をまたぐ移動でもサイズ制限に引っかからないよう、サイズ → 位置 → サイズの順に設定する。
    func setFrame(_ rect: CGRect) {
        // AXEnhancedUserInterface（VoiceOver や自動コピーが Chrome などで有効にする）が有効だと、
        // アプリがアニメーションしながら動かすため、位置や大きさがずれる。動かす間だけ切る。
        let app = AXUIElementCreateApplication(pid)
        var enhanced: CFTypeRef?
        let wasEnhanced = AXUIElementCopyAttributeValue(app, "AXEnhancedUserInterface" as CFString, &enhanced) == .success
            && (enhanced as? Bool) == true
        if wasEnhanced { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) }
        defer { if wasEnhanced { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) } }

        setSize(rect.size)
        setPosition(rect.origin)
        setSize(rect.size)
    }

    private func string(_ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func bool(_ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? Bool
    }

    private func point(_ attribute: String) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }

    private func size(_ attribute: String) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
    }

    /// アニメーションの途中で使う。`setFrame` より送る回数が少ないぶん、途中で大きさの制限に引っかかることがある。
    func setFrameQuickly(_ rect: CGRect) {
        setPosition(rect.origin)
        setSize(rect.size)
    }

    func setPosition(_ point: CGPoint) {
        var point = point
        if let value = AXValueCreate(.cgPoint, &point) {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
        }
    }

    private func setSize(_ size: CGSize) {
        var size = size
        if let value = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
        }
    }
}
