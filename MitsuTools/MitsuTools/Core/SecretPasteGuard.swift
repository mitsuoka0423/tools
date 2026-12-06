import AppKit
import SwiftUI
import Carbon.HIToolbox

/// 機密情報（API キーなど）を含むテキストを貼り付ける前に、どう貼るかを聞く。
///
/// ⌘V を、アプリに届く前に止めて聞く。クリップボード履歴から貼るときも、同じ聞き方をする。
/// クリップボード履歴・自動コピーのどちらかがオンの間だけ動く（どちらも Accessibility の許可を使うため）。
@MainActor
final class SecretPasteGuard {
    static let shared = SecretPasteGuard()

    enum Choice { case asIs, masked, cancel }

    /// MitsuTools が送る ⌘V の印。これが付いた ⌘V は止めない。
    nonisolated static let syntheticPasteMarker: Int64 = 0x4D49_5453_5041_5354 // "MITSPAST"
    /// MitsuTools が一時的に書き込んだ内容の印。クリップボード履歴には記録しない。
    static let internalType = NSPasteboard.PasteboardType("com.mitsuoka0423.MitsuTools.internal")

    private let pasteboard = NSPasteboard.general
    private let chooser = SecretPasteChooser()
    private var owners: Set<String> = []
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var retryTimer: Timer?
    /// 直前に調べたクリップボードの内容（⌘V のたびに調べ直さないため）
    private var scanned: (changeCount: Int, text: String, matches: [SecretMatch])?

    private init() {}

    // MARK: 開始・停止

    /// 機能（クリップボード履歴・自動コピー）がオンになったときに呼ぶ。
    func acquire(_ owner: String) {
        owners.insert(owner)
        installTapIfPossible()
    }

    /// 機能がオフになったときに呼ぶ。どの機能もオフなら止める。
    func release(_ owner: String) {
        owners.remove(owner)
        guard owners.isEmpty else { return }
        retryTimer?.invalidate()
        retryTimer = nil
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        tap = nil
        tapSource = nil
        chooser.close()
    }

    private func installTapIfPossible() {
        guard tap == nil, !owners.isEmpty else { return }
        guard AXIsProcessTrusted() else {
            // 許可されたら入れる（許可はシステムから知らされないので、ときどき確かめる）
            if retryTimer == nil {
                let timer = Timer(timeInterval: 2, repeats: true) { _ in
                    MainActor.assumeIsolated { SecretPasteGuard.shared.installTapIfPossible() }
                }
                RunLoop.main.add(timer, forMode: .common)
                retryTimer = timer
            }
            return
        }
        retryTimer?.invalidate()
        retryTimer = nil
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        // 自動コピーの「置き換え貼り付けの保護」のタップ（先頭に入る）より後で見るよう、末尾に入れる。
        // 保護で元の内容に戻ったあとの中身で判断するため。
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: secretPasteTap, userInfo: nil) else { return }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        tapSource = source
    }

    fileprivate func reenableTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    // MARK: ⌘V

    /// ⌘V がアプリに届く直前に呼ばれる。true を返すと ⌘V を止める。
    fileprivate func pasteWillHappen() -> Bool {
        guard PrivacySettings.shared.confirmSecretPaste else { return false }
        // 聞いている最中の ⌘V は、貼らずに捨てる
        if chooser.isVisible { return true }
        guard let current = currentSecrets() else { return false }
        // タップの中では待てないので、聞くのは後で行う
        DispatchQueue.main.async { [self] in
            ask(text: current.text, matches: current.matches) { [self] choice in
                switch choice {
                case .asIs: Self.sendPaste(after: 0.08)
                case .masked: pasteMasked(SecretDetector.masked(current.text, matches: current.matches))
                case .cancel: break
                }
            }
        }
        return true
    }

    /// 今のクリップボードのテキストに含まれる機密情報。無ければ nil。
    private func currentSecrets() -> (text: String, matches: [SecretMatch])? {
        let count = pasteboard.changeCount
        if let scanned, scanned.changeCount == count {
            return scanned.matches.isEmpty ? nil : (scanned.text, scanned.matches)
        }
        let text = pasteboard.string(forType: .string) ?? ""
        let matches = SecretDetector.scan(text)
        scanned = (count, text, matches)
        return matches.isEmpty ? nil : (text, matches)
    }

    // MARK: 聞く・貼る

    /// どう貼るかを聞く。パネルを閉じたら「貼らない」。
    func ask(text: String, matches: [SecretMatch], completion: @escaping (Choice) -> Void) {
        chooser.show(labels: Array(NSOrderedSet(array: matches.map(\.label))) as? [String] ?? [],
                     preview: SecretDetector.masked(text, matches: matches), completion: completion)
    }

    /// 伏せ字にしたテキストで貼り付け、終わったら元の内容に戻す。
    /// restore を渡すと、元の内容の代わりにそれで戻す（クリップボード履歴から貼ったとき）。
    func pasteMasked(_ masked: String, restore: (() -> Void)? = nil) {
        let original = snapshot()
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(masked, forType: .string)
        item.setData(Data(), forType: Self.internalType)
        pasteboard.writeObjects([item])
        let maskedCount = pasteboard.changeCount
        Self.sendPaste(after: 0.08)
        // 貼り付け先が読み終えるのを待ってから戻す。その間にほかのコピーがあったら戻さない
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
            guard pasteboard.changeCount == maskedCount else { return }
            if let restore { restore(); return }
            pasteboard.clearContents()
            let items = original.map { reps -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in reps { item.setData(data, forType: type) }
                item.setData(Data(), forType: Self.internalType)
                return item
            }
            pasteboard.writeObjects(items)
        }
    }

    private func snapshot() -> [[(NSPasteboard.PasteboardType, Data)]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in
                // 「あとでファイルを渡す」約束の型は、書き戻すと貼り付けに失敗するので控えない
                let raw = type.rawValue
                guard !raw.contains("promised"), !raw.contains("NSPromise"), !raw.contains("FilePromise"),
                      let data = item.data(forType: type) else { return nil }
                return (type, data)
            }
        }
    }

    /// 前面のアプリへ ⌘V を送る。この ⌘V は止めない。
    static func sendPaste(after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let source = CGEventSource(stateID: .combinedSessionState)
            let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
            for event in [down, up] {
                event?.flags = .maskCommand
                event?.setIntegerValueField(.eventSourceUserData, value: syntheticPasteMarker)
                event?.post(tap: .cghidEventTap)
            }
        }
    }
}

/// ⌘V を、アプリに届く前に見るためのイベントタップ。キーの中身は記録しない。
private nonisolated func secretPasteTap(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                        refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { SecretPasteGuard.shared.reenableTap() }
        return Unmanaged.passUnretained(event)
    }
    guard type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_V),
          event.getIntegerValueField(.eventSourceUserData) != SecretPasteGuard.syntheticPasteMarker else {
        return Unmanaged.passUnretained(event)
    }
    let flags = event.flags
    guard flags.contains(.maskCommand), !flags.contains(.maskShift), !flags.contains(.maskAlternate),
          !flags.contains(.maskControl) else { return Unmanaged.passUnretained(event) }
    let stop = MainActor.assumeIsolated { SecretPasteGuard.shared.pasteWillHappen() }
    return stop ? nil : Unmanaged.passUnretained(event)
}

// MARK: - どう貼るかを聞くパネル

@MainActor
private final class SecretPasteChooser {
    private var panel: FloatingPanel?
    private var completion: ((SecretPasteGuard.Choice) -> Void)?

    static let size = CGSize(width: 460, height: 300)

    var isVisible: Bool { panel?.isVisible ?? false }

    func show(labels: [String], preview: String, completion: @escaping (SecretPasteGuard.Choice) -> Void) {
        // 前の問いが残っていたら「貼らない」で終える
        finish(.cancel)
        self.completion = completion
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setRootView(SecretPasteChooserView(labels: labels, preview: preview,
                                                 onChoose: { [weak self] in self?.finish($0) }))
        if let screen = NSScreen.withMouse {
            let frame = screen.visibleFrame
            let origin = CGPoint(x: frame.midX - Self.size.width / 2,
                                 y: frame.maxY - frame.height * 0.22 - Self.size.height)
            panel.setFrame(CGRect(origin: origin, size: Self.size), display: false)
        }
        panel.makeKeyAndOrderFront(nil)
    }

    func close() { finish(.cancel) }

    private func finish(_ choice: SecretPasteGuard.Choice) {
        guard let completion else { return }
        self.completion = nil
        panel?.orderOut(nil)
        completion(choice)
    }

    private func makePanel() -> FloatingPanel {
        let panel = FloatingPanel(contentRect: CGRect(origin: .zero, size: Self.size))
        panel.onResignKey = { [weak self] in self?.finish(.cancel) }
        panel.onCancel = { [weak self] in self?.finish(.cancel) }
        panel.keyHandler = { [weak self] event in
            // ⌘V を押したまま数字を押しても選べるよう、⌘ だけは付いていてもよい
            guard let self, event.modifierFlags.intersection(Shortcut.relevantModifiers).isSubset(of: [.command]) else { return false }
            switch Int(event.keyCode) {
            case kVK_ANSI_1, kVK_ANSI_Keypad1: finish(.asIs)
            case kVK_ANSI_2, kVK_ANSI_Keypad2, kVK_Return, kVK_ANSI_KeypadEnter: finish(.masked)
            case kVK_ANSI_3, kVK_ANSI_Keypad3: finish(.cancel)
            default: return false
            }
            return true
        }
        return panel
    }
}

private struct SecretPasteChooserView: View {
    let labels: [String]
    let preview: String
    let onChoose: (SecretPasteGuard.Choice) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "lock.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("機密情報が含まれています").font(.headline)
                    Text(labels.joined(separator: "、"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            ScrollView {
                Text(String(preview.prefix(2000)))
                    .font(.system(.callout, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .frame(maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(.quinary))
            HStack(spacing: 8) {
                Button { onChoose(.asIs) } label: { choiceLabel("そのまま貼る", key: "1") }
                Button { onChoose(.masked) } label: { choiceLabel("マスクして貼る", key: "2 / ↩") }
                    .buttonStyle(.borderedProminent)
                Button { onChoose(.cancel) } label: { choiceLabel("貼らない", key: "3 / esc") }
            }
            .controlSize(.large)
            .frame(maxWidth: .infinity)
        }
        .padding(18)
        .frame(width: SecretPasteChooser.size.width, height: SecretPasteChooser.size.height)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
    }

    private func choiceLabel(_ title: String, key: String) -> some View {
        VStack(spacing: 1) {
            Text(title)
            Text(key).font(.caption2).opacity(0.7)
        }
        .frame(minWidth: 110)
    }
}
