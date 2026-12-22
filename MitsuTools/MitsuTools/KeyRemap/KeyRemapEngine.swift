import AppKit
import Carbon.HIToolbox
import os

// キーの置き換えの本体。
//
// 権限について（macOS 27 Golden Gate での他アプリの報告にもとづく前提。このアプリの実機では未確認）:
// - 使うのは、キーを止めて差し替えられるイベントタップ（.defaultTap）だけ。
//   これはアクセシビリティ（macOS 27 では「Device Control and Data Access」に名前が変わった項目）の許可で動く。
// - 入力監視（Input Monitoring）は求めない。.listenOnly のタップ、IOHIDManager、
//   CGRequestListenEventAccess、hidutil の UserKeyMapping は、どれも入力監視の許可を求めるので使わない。
// - そのため、Caps Lock のように HID の段階で切り替わるキーや、修飾キーそのものの入れ替えはできない。
//   それらはシステム設定の「キーボード › キーボードショートカット › 修飾キー」で行う。

/// 修飾キー（左右を区別する）。
nonisolated enum ModifierKey: String, CaseIterable, Sendable, Identifiable {
    case leftCommand = "left_cmd"
    case rightCommand = "right_cmd"
    case leftOption = "left_opt"
    case rightOption = "right_opt"
    case leftControl = "left_ctrl"
    case rightControl = "right_ctrl"
    case leftShift = "left_shift"
    case rightShift = "right_shift"

    var id: String { rawValue }

    var keyCode: Int {
        switch self {
        case .leftCommand: kVK_Command
        case .rightCommand: kVK_RightCommand
        case .leftOption: kVK_Option
        case .rightOption: kVK_RightOption
        case .leftControl: kVK_Control
        case .rightControl: kVK_RightControl
        case .leftShift: kVK_Shift
        case .rightShift: kVK_RightShift
        }
    }

    /// 左右を区別する印（IOLLEvent.h の NX_DEVICE…KEYMASK）。
    var deviceMask: UInt64 {
        switch self {
        case .leftControl: 0x0001
        case .leftShift: 0x0002
        case .rightShift: 0x0004
        case .leftCommand: 0x0008
        case .rightCommand: 0x0010
        case .leftOption: 0x0020
        case .rightOption: 0x0040
        case .rightControl: 0x2000
        }
    }

    /// 左右の修飾キーの印をすべて合わせたもの。
    static let allDeviceMasks: UInt64 = allCases.reduce(0) { $0 | $1.deviceMask }

    var displayName: String {
        switch self {
        case .leftCommand: "左 ⌘"
        case .rightCommand: "右 ⌘"
        case .leftOption: "左 ⌥"
        case .rightOption: "右 ⌥"
        case .leftControl: "左 ⌃"
        case .rightControl: "右 ⌃"
        case .leftShift: "左 ⇧"
        case .rightShift: "右 ⇧"
        }
    }

    init?(keyCode: Int) {
        guard let key = Self.allCases.first(where: { $0.keyCode == keyCode }) else { return nil }
        self = key
    }
}

/// 置き換えのきっかけ。
nonisolated enum KeyRemapTrigger: Hashable, Sendable {
    /// キー（修飾キーの組み合わせも含めて、そのとおりに押したとき）
    case keys(Shortcut)
    /// 修飾キーを単独で押して離したとき
    case alone(ModifierKey)
}

/// 置き換えの決まり 1 つ。設定ファイルには "ctrl+h -> delete" や "right_cmd -> kana" の形で書く。
nonisolated struct KeyRemapRule: Hashable, Sendable {
    var from: KeyRemapTrigger
    var to: Shortcut

    init(from: KeyRemapTrigger, to: Shortcut) {
        self.from = from
        self.to = to
    }

    var text: String {
        let fromText = switch from {
        case let .keys(shortcut): shortcut.configString
        case let .alone(modifier): modifier.rawValue
        }
        return "\(fromText) -> \(to.configString)"
    }

    /// "ctrl+h -> delete" の形から作る。読めなければ nil。
    init?(text: String) {
        // "ctrl+- -> escape" のように、元のキーに "-" が入ることがあるので、最後の "->" で分ける
        guard let arrow = text.range(of: "->", options: .backwards) else { return nil }
        let fromText = text[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces).lowercased()
        let toText = text[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
        guard let to = Shortcut(configString: toText) else { return nil }
        if let modifier = ModifierKey(rawValue: fromText) {
            from = .alone(modifier)
        } else if let shortcut = Shortcut(configString: fromText) {
            from = .keys(shortcut)
        } else {
            return nil
        }
        self.to = to
    }
}

/// タップの中で引く表。
nonisolated struct KeyRemapTable: Sendable {
    var keys: [Shortcut: Shortcut] = [:]
    /// 修飾キーのキーコード → 送るキー
    var alone: [Int: Shortcut] = [:]

    init(rules: [KeyRemapRule] = []) {
        // 同じきっかけが重なったら、後に書いたほうを使う
        for rule in rules {
            switch rule.from {
            case let .keys(shortcut): keys[shortcut] = rule.to
            case let .alone(modifier): alone[modifier.keyCode] = rule.to
            }
        }
    }
}

/// キーの置き換えを行うイベントタップ。タップは専用のスレッドで動かす
/// （メインスレッドが忙しいときに、文字の入力が遅れないようにするため）。
nonisolated final class KeyRemapEngine: @unchecked Sendable {
    static let shared = KeyRemapEngine()

    /// MitsuTools が置き換えて送ったキーの印。これが付いたキーは置き換えない。
    static let syntheticMarker: Int64 = 0x4D49_5453_524D_4150 // "MITSRMAP"

    nonisolated struct State: Sendable {
        var table = KeyRemapTable()
        /// 前面のアプリが「置き換えないアプリ」か
        var isExcludedApp = false
        /// 設定画面でキーを入力している間は置き換えない（押したキーをそのまま記録するため）
        var isRecording = false

        var isActive: Bool { !isExcludedApp && !isRecording }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let lifecycle = NSLock()
    private var session: KeyRemapTapSession?

    private init() {}

    var currentState: State { state.withLock { $0 } }

    func setRules(_ rules: [KeyRemapRule]) {
        let table = KeyRemapTable(rules: rules)
        state.withLock { $0.table = table }
    }

    func setExcludedApp(_ excluded: Bool) { state.withLock { $0.isExcludedApp = excluded } }

    func setRecording(_ recording: Bool) { state.withLock { $0.isRecording = recording } }

    /// タップを入れる。入れられなかったら（許可がまだなど）false。
    func start() -> Bool {
        lifecycle.lock()
        defer { lifecycle.unlock() }
        if session != nil { return true }
        guard let session = KeyRemapTapSession.open() else { return false }
        self.session = session
        return true
    }

    func stop() {
        lifecycle.lock()
        defer { lifecycle.unlock() }
        session?.close()
        session = nil
    }
}

/// 1 回分のタップ。押しているキーなどの状態は、タップのスレッドだけで触る。
nonisolated final class KeyRemapTapSession: @unchecked Sendable {
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    /// 置き換えて押したことにしているキー（元のキーコード → 送ったキー）。離したときに同じキーを離す
    private var held: [Int64: Shortcut] = [:]
    /// 単独で押されている修飾キーの候補
    private var aloneCandidate: (keyCode: Int64, since: UInt64)?
    private let source = CGEventSource(stateID: .privateState)

    /// 修飾キーを押してから、これより長く押していたら「単独で押した」とは見なさない。
    private static let aloneTimeout: UInt64 = 1_000_000_000

    private init() {}

    static func open() -> KeyRemapTapSession? {
        let session = KeyRemapTapSession()
        return session.install() ? session : nil
    }

    private func install() -> Bool {
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        // 入力監視の許可を求めないよう、.listenOnly ではなく .defaultTap にする（アクセシビリティの許可だけで動く）
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: keyRemapTap,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        guard let runLoopSource = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        self.tap = tap
        let ready = DispatchSemaphore(value: 0)
        // スレッドが self を持つので、タップが動いている間は self が消えない
        let thread = Thread { [self] in
            let runLoop = CFRunLoopGetCurrent()
            self.runLoop = runLoop
            CFRunLoopAddSource(runLoop, runLoopSource, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "MitsuTools.KeyRemap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    func close() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
        if let runLoop { CFRunLoopStop(runLoop) }
    }

    // MARK: タップの中（専用スレッド）

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            aloneCandidate = nil
            return pass
        }
        if event.getIntegerValueField(.eventSourceUserData) == KeyRemapEngine.syntheticMarker { return pass }
        let state = KeyRemapEngine.shared.currentState
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        switch type {
        case .keyDown:
            aloneCandidate = nil
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if isRepeat {
                // 押し続けている間は、押し始めたときの置き換えを続ける
                guard let target = held[keyCode] else { return pass }
                post(target, keyDown: true, autorepeat: true)
                return nil
            }
            let pressed = Shortcut(keyCode: Int(keyCode), modifiers: Self.modifiers(of: event.flags))
            guard state.isActive, let target = state.table.keys[pressed] else {
                held[keyCode] = nil
                return pass
            }
            held[keyCode] = target
            post(target, keyDown: true, autorepeat: false)
            return nil

        case .keyUp:
            // 置き換えて押したキーは、アプリを切り替えたあとでも必ず離す
            guard let target = held.removeValue(forKey: keyCode) else { return pass }
            post(target, keyDown: false, autorepeat: false)
            return nil

        case .flagsChanged:
            modifierChanged(keyCode: keyCode, flags: event.flags, state: state)
            return pass

        default:
            // ⌘ を押したままクリックしたときなどは、単独で押したとは見なさない
            aloneCandidate = nil
            return pass
        }
    }

    private func modifierChanged(keyCode: Int64, flags: CGEventFlags, state: KeyRemapEngine.State) {
        guard let modifier = ModifierKey(keyCode: Int(keyCode)) else {
            aloneCandidate = nil
            return
        }
        let pressedDevices = flags.rawValue & ModifierKey.allDeviceMasks
        let now = DispatchTime.now().uptimeNanoseconds
        if pressedDevices & modifier.deviceMask != 0 {
            // 押した。ほかの修飾キーを押していないときだけ候補にする
            if state.isActive, state.table.alone[modifier.keyCode] != nil, pressedDevices == modifier.deviceMask {
                aloneCandidate = (keyCode, now)
            } else {
                aloneCandidate = nil
            }
            return
        }
        // 離した
        defer { aloneCandidate = nil }
        guard let candidate = aloneCandidate, candidate.keyCode == keyCode,
              now &- candidate.since < Self.aloneTimeout,
              state.isActive, let target = state.table.alone[modifier.keyCode] else { return }
        // HID の段階に入れるので、いま離した修飾キーがアプリに届いたあとで届く
        post(target, keyDown: true, autorepeat: false)
        post(target, keyDown: false, autorepeat: false)
    }

    private func post(_ target: Shortcut, keyDown: Bool, autorepeat: Bool) {
        // キーコードだけを書き換えると、アプリが読む文字が元のキーのまま残るので、作り直して送る
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(target.keyCode), keyDown: keyDown) else { return }
        event.flags = Self.flags(for: target)
        if autorepeat { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        event.setIntegerValueField(.eventSourceUserData, value: KeyRemapEngine.syntheticMarker)
        event.post(tap: .cghidEventTap)
    }

    private static func modifiers(of flags: CGEventFlags) -> NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: UInt(flags.rawValue)).intersection(Shortcut.relevantModifiers)
    }

    /// 送るキーに付ける修飾キーの印。押しっぱなしの本物の修飾キーは付けない。
    private static func flags(for target: Shortcut) -> CGEventFlags {
        let modifiers = target.modifierFlags
        var raw: UInt64 = 0x0100 // NX_NONCOALSESCEDMASK（本物のキー入力にも付いている）
        if modifiers.contains(.control) { raw |= CGEventFlags.maskControl.rawValue | ModifierKey.leftControl.deviceMask }
        if modifiers.contains(.option) { raw |= CGEventFlags.maskAlternate.rawValue | ModifierKey.leftOption.deviceMask }
        if modifiers.contains(.shift) { raw |= CGEventFlags.maskShift.rawValue | ModifierKey.leftShift.deviceMask }
        if modifiers.contains(.command) { raw |= CGEventFlags.maskCommand.rawValue | ModifierKey.leftCommand.deviceMask }
        var flags = CGEventFlags(rawValue: raw)
        // 矢印などのキーは、本物のキー入力では fn（とテンキー）の印が付いている。アプリによってはそれを見る
        switch Int(target.keyCode) {
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            flags.insert([.maskSecondaryFn, .maskNumericPad])
        case kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete, kVK_Help:
            flags.insert(.maskSecondaryFn)
        default:
            break
        }
        return flags
    }
}

/// キーの置き換えのイベントタップ。押したキーは、置き換えの判断に使うだけで記録しない。
private nonisolated func keyRemapTap(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                     refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let session = Unmanaged<KeyRemapTapSession>.fromOpaque(refcon).takeUnretainedValue()
    return session.handle(type: type, event: event)
}
