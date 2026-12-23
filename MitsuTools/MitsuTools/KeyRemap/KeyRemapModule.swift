import SwiftUI
import Observation
import ApplicationServices
import Carbon.HIToolbox

/// キーの置き換え（Karabiner-Elements のような機能）。
/// - キーの組み合わせを、別のキーの組み合わせに置き換える（例: ⌃H → ⌫）。
/// - 修飾キーを単独で押して離したときに、別のキーを送る（例: 左 ⌘ → 英数、右 ⌘ → かな）。
///
/// 使う許可はアクセシビリティだけ。入力監視は求めない（KeyRemapEngine.swift の説明を参照）。
@MainActor
@Observable
final class KeyRemapModule: ToolModule {
    let id = "keyremap"
    let title = "キーの置き換え"
    let systemImage = "keyboard.badge.ellipsis"
    let needsAccessibility = true
    let isExperimental = true

    /// キーの組み合わせの置き換え。設定画面で入力中の（まだ片方しか決まっていない）行も含む。
    private(set) var keyRows: [KeyRemapRow] = []
    /// 修飾キーを単独で押したときに送るキー
    private(set) var aloneTargets: [ModifierKey: Shortcut] = [:]
    /// 設定画面に出している修飾キー（送るキーがまだ決まっていないものも含む）
    private(set) var aloneKeys: [ModifierKey] = []
    /// 置き換えないアプリ（Bundle ID）
    var exceptApps: [String] {
        didSet {
            UserDefaults.standard.set(exceptApps, forKey: Self.exceptAppsKey)
            updateExcludedApp()
        }
    }
    /// タップが動いているか（アクセシビリティが未許可の間は false）
    private(set) var isRunning = false

    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var retryTimer: Timer?
    @ObservationIgnored private var frontmostBundleID: String?
    private static let rulesKey = "keyremap.rules"
    private static let exceptAppsKey = "keyremap.exceptApps"

    init() {
        exceptApps = UserDefaults.standard.stringArray(forKey: Self.exceptAppsKey) ?? []
        load(UserDefaults.standard.stringArray(forKey: Self.rulesKey) ?? [])
    }

    var actions: [ShortcutAction] { [] }

    // MARK: 開始・停止

    func start() {
        KeyRemapEngine.shared.setRules(rules)
        frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        updateExcludedApp()
        if observer == nil {
            observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                MainActor.assumeIsolated {
                    self?.frontmostBundleID = bundleID
                    self?.updateExcludedApp()
                }
            }
        }
        installTapIfPossible()
    }

    func stop() {
        retryTimer?.invalidate()
        retryTimer = nil
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        KeyRemapEngine.shared.stop()
        isRunning = false
    }

    private func installTapIfPossible() {
        guard !isRunning else { return }
        // 許可の確認の結果が古いままのことがあるので、最後はタップを作れるかで決める
        if AXIsProcessTrusted(), KeyRemapEngine.shared.start() {
            isRunning = true
            retryTimer?.invalidate()
            retryTimer = nil
            return
        }
        // 許可されたら入れる（許可はシステムから知らされないので、ときどき確かめる）
        guard retryTimer == nil else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.installTapIfPossible() }
        }
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    private func updateExcludedApp() {
        let excluded = frontmostBundleID.map { exceptApps.contains($0) } ?? false
        KeyRemapEngine.shared.setExcludedApp(excluded)
    }

    /// 設定画面でキーを入力している間は、置き換えもショートカットも止める。
    static func setRecording(_ recording: Bool) {
        KeyRemapEngine.shared.setRecording(recording)
        HotKeyCenter.shared.isSuspended = recording
    }

    // MARK: 置き換えの決まり

    /// 片方しか決まっていない行を除いた、使える決まり。
    var rules: [KeyRemapRule] {
        let alone = ModifierKey.allCases.compactMap { key in
            aloneTargets[key].map { KeyRemapRule(from: .alone(key), to: $0) }
        }
        let keys = keyRows.compactMap { row -> KeyRemapRule? in
            guard let from = row.from, let to = row.to else { return nil }
            return KeyRemapRule(from: .keys(from), to: to)
        }
        return alone + keys
    }

    private func rulesDidChange() {
        let current = self.rules
        UserDefaults.standard.set(current.map(\.text), forKey: Self.rulesKey)
        KeyRemapEngine.shared.setRules(current)
    }

    private func load(_ texts: [String]) {
        var rows: [KeyRemapRow] = []
        var targets: [ModifierKey: Shortcut] = [:]
        for text in texts {
            guard let rule = KeyRemapRule(text: text) else {
                NSLog("MitsuTools: キーの置き換え \"\(text)\" が読めないため無視しました")
                continue
            }
            switch rule.from {
            case let .keys(from): rows.append(KeyRemapRow(from: from, to: rule.to))
            case let .alone(key): targets[key] = rule.to
            }
        }
        keyRows = rows
        aloneTargets = targets
        aloneKeys = ModifierKey.allCases.filter { targets[$0] != nil }
    }

    func addRow() { keyRows.append(KeyRemapRow()) }

    func setFrom(_ shortcut: Shortcut, for rowID: UUID) {
        guard let index = keyRows.firstIndex(where: { $0.id == rowID }) else { return }
        keyRows[index].from = shortcut
        rulesDidChange()
    }

    func setTo(_ shortcut: Shortcut, for rowID: UUID) {
        guard let index = keyRows.firstIndex(where: { $0.id == rowID }) else { return }
        keyRows[index].to = shortcut
        rulesDidChange()
    }

    func removeRow(_ rowID: UUID) {
        keyRows.removeAll { $0.id == rowID }
        rulesDidChange()
    }

    /// 同じキーを置き換える行が、この行より後にあるか（後の行が使われ、この行は効かない）。
    func isOverridden(_ row: KeyRemapRow) -> Bool {
        guard let from = row.from, let index = keyRows.firstIndex(where: { $0.id == row.id }) else { return false }
        return keyRows[(index + 1)...].contains { $0.from == from && $0.to != nil }
    }

    func addAlone(_ key: ModifierKey) {
        guard !aloneKeys.contains(key) else { return }
        aloneKeys.append(key)
        aloneKeys.sort { ModifierKey.allCases.firstIndex(of: $0)! < ModifierKey.allCases.firstIndex(of: $1)! }
    }

    func setAlone(_ target: Shortcut, for key: ModifierKey) {
        addAlone(key)
        aloneTargets[key] = target
        rulesDidChange()
    }

    func removeAlone(_ key: ModifierKey) {
        aloneKeys.removeAll { $0 == key }
        aloneTargets[key] = nil
        rulesDidChange()
    }

    // MARK: よく使う設定

    /// 左 ⌘ で英数、右 ⌘ でかな（US 配列のキーボードで日本語入力を切り替える定番）
    func addCommandEisuKana() {
        setAlone(Shortcut(keyCode: kVK_JIS_Eisu, modifiers: []), for: .leftCommand)
        setAlone(Shortcut(keyCode: kVK_JIS_Kana, modifiers: []), for: .rightCommand)
    }

    /// ⌃H で ⌫（Emacs 風）
    func addControlHDelete() {
        keyRows.append(KeyRemapRow(from: Shortcut(keyCode: kVK_ANSI_H, modifiers: [.control]),
                                   to: Shortcut(keyCode: kVK_Delete, modifiers: [])))
        rulesDidChange()
    }

    // MARK: 設定ファイル

    /// [keyremap]
    /// rules = ["left_cmd -> eisu", "ctrl+h -> delete"]
    /// except_apps = ["com.apple.Terminal"]
    func exportConfig() -> [(key: String, value: TOMLValue)] {
        [
            ("rules", .array(rules.map { .string($0.text) })),
            ("except_apps", .array(exceptApps.map { .string($0) })),
        ]
    }

    func importConfig(_ table: TOMLTable) {
        if let texts = table["rules"]?.stringArray, texts != rules.map(\.text) {
            load(texts)
            rulesDidChange()
        }
        if let apps = table["except_apps"]?.stringArray, apps != exceptApps { exceptApps = apps }
    }

    func settingsView() -> AnyView { AnyView(KeyRemapSettingsView(module: self)) }
}

/// キーの組み合わせの置き換え 1 行。
struct KeyRemapRow: Identifiable, Equatable {
    let id = UUID()
    var from: Shortcut?
    var to: Shortcut?
}

// MARK: - 設定画面

struct KeyRemapSettingsView: View {
    let module: KeyRemapModule

    var body: some View {
        Form {
            // 許可のバナーは、ほかの機能のペインと同じく、先頭に出す
            PermissionBanner(reason: "押したキーを受け取って、別のキーに置き換えるのに使います。入力監視の許可は使いません。")

            // 試験中の機能は、初期値がオフ。オフのままだと、下の置き換えは登録できても効かない。
            // 名前は、「一般 › 機能」の一覧と同じ表示名にする
            Section {
                Toggle(isOn: Binding(get: { AppModel.shared.isEnabled(module) },
                                     set: { AppModel.shared.setEnabled($0, for: module) })) {
                    Text(module.displayName)
                    Text(status.text).foregroundStyle(status.isWarning ? Color.orange : Color.secondary)
                }
            }

            Section {
                if module.keyRows.isEmpty {
                    Text("置き換えがありません。「追加」から登録してください。").foregroundStyle(.secondary)
                }
                ForEach(module.keyRows) { row in
                    HStack(spacing: 8) {
                        KeyStrokeField(value: row.from) { module.setFrom($0, for: row.id) }
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        KeyStrokeField(value: row.to) { module.setTo($0, for: row.id) }
                        if module.isOverridden(row) {
                            Text("下の行が優先").font(.caption).foregroundStyle(.orange)
                        }
                        Spacer()
                        removeButton { module.removeRow(row.id) }
                    }
                }
            } header: {
                HStack {
                    Text("キーの組み合わせ")
                    Spacer()
                    presetMenu
                    Button("追加") { module.addRow() }
                }
            } footer: {
                Text("左のキーを押すと、右のキーを押したことになります。⌃⌥⇧⌘ も含めて、そのとおりに押したときだけ置き換えます。⌃↑（Mission Control）のように、システムが先に使うキーは、押して入力できません。欄の右のメニュー（⌄）から選んでください。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                if module.aloneKeys.isEmpty {
                    Text("置き換えがありません。").foregroundStyle(.secondary)
                }
                ForEach(module.aloneKeys) { key in
                    LabeledContent(key.displayName) {
                        HStack(spacing: 8) {
                            KeyStrokeField(value: module.aloneTargets[key]) { module.setAlone($0, for: key) }
                            removeButton { module.removeAlone(key) }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("修飾キーを単独で押したとき")
                    Spacer()
                    Menu("追加") {
                        ForEach(ModifierKey.allCases.filter { !module.aloneKeys.contains($0) }) { key in
                            Button(key.displayName) { module.addAlone(key) }
                        }
                    }
                    .fixedSize()
                }
            } footer: {
                Text("押して、ほかのキーやクリックなしに 1 秒以内に離したときだけ送ります。ほかのキーと一緒に押したときは、ふだんどおり修飾キーとして働きます。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                AppListEditor(title: "置き換えないアプリ", subtitle: "前面にあるときは置き換えません（ターミナルや仮想マシンなど）。",
                              bundleIDs: Binding(get: { module.exceptApps }, set: { module.exceptApps = $0 }))
            } footer: {
                Text("Caps Lock と、修飾キーどうしの入れ替えは扱いません。macOS 標準の「システム設定 › キーボード › キーボードショートカット › 修飾キー」で行ってください。パスワードの入力欄では置き換えません。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    /// いまの状態。オフ・許可待ち・動作中のどれか（キーを受け取るタップが入っているかで決める）
    private var status: (text: String, isWarning: Bool) {
        if !AppModel.shared.isEnabled(module) {
            return ("オフです。オンにするまで、下の置き換えは効きません。", true)
        }
        if module.isRunning { return ("動いています。", false) }
        return ("許可を待っています。システム設定の「\(AccessibilityPermission.settingsPaneName)」で MitsuTools をオンにしてください。", true)
    }

    private var presetMenu: some View {
        Menu("よく使う設定") {
            Button("左 ⌘ で英数、右 ⌘ でかな") { module.addCommandEisuKana() }
            Button("⌃H で ⌫") { module.addControlHDelete() }
        }
        .fixedSize()
    }

    private func removeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("この置き換えを外す")
    }
}

/// クリックしてから押したキーを、そのまま記録する入力欄（修飾キーなしでもよい）。
/// 入力している間は、キーの置き換えとショートカットを止める。
private struct KeyStrokeField: View {
    let value: Shortcut?
    let onChange: (Shortcut) -> Void

    @State private var isRecording = false
    @State private var monitor: Any?
    /// キーがまだ決まっていないときに、メニューで先に選んだ修飾キー
    @State private var pendingModifiers: NSEvent.ModifierFlags = []

    private static let modifierChoices: [(title: String, flag: NSEvent.ModifierFlags)] = [
        ("⌃ Control", .control), ("⌥ Option", .option), ("⇧ Shift", .shift), ("⌘ Command", .command),
    ]

    var body: some View {
        HStack(spacing: 4) {
            recordButton
            pickMenu
        }
        .onDisappear(perform: stopRecording)
    }

    private var recordButton: some View {
        Button(action: toggle) {
            Text(label)
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(isRecording ? Color.accentColor : (value == nil ? Color.secondary : Color.primary))
                .frame(width: 120, height: 22)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background(Capsule().fill(.quaternary))
        .overlay(Capsule().strokeBorder(isRecording ? Color.accentColor : .clear, lineWidth: 1.5))
        .help("クリックしてからキーを押してください。もう一度クリックすると取り消します。")
    }

    /// 押して入力できないキー（⌃↑ のように、システムが先に使うもの）を、メニューから選ぶ。
    private var pickMenu: some View {
        Menu {
            ForEach(Self.modifierChoices, id: \.title) { choice in
                Toggle(choice.title, isOn: Binding(
                    get: { effectiveModifiers.contains(choice.flag) },
                    set: { setModifier(choice.flag, on: $0) }))
            }
            Divider()
            ForEach(KeyChoices.groups, id: \.title) { group in
                Menu(group.title) {
                    ForEach(group.keyCodes, id: \.self) { code in
                        Button(Shortcut.keyName(for: UInt32(code))) { choose(code) }
                    }
                }
            }
        } label: {
            Image(systemName: "chevron.down.circle").foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("キーをメニューから選びます。⌃↑ のように、システムが先に使うキーは、押して入力できないので、ここから選んでください。")
    }

    private var effectiveModifiers: NSEvent.ModifierFlags { value?.modifierFlags ?? pendingModifiers }

    private func setModifier(_ flag: NSEvent.ModifierFlags, on: Bool) {
        stopRecording()
        var flags = effectiveModifiers
        if on { flags.insert(flag) } else { flags.remove(flag) }
        if let value {
            onChange(Shortcut(keyCode: Int(value.keyCode), modifiers: flags))
        } else {
            pendingModifiers = flags
        }
    }

    private func choose(_ keyCode: Int) {
        stopRecording()
        onChange(Shortcut(keyCode: keyCode, modifiers: effectiveModifiers))
        pendingModifiers = []
    }

    private var label: String {
        if isRecording { return "キーを押す…" }
        return value?.displayString ?? "未設定"
    }

    private func toggle() {
        isRecording ? stopRecording() : startRecording()
    }

    private func startRecording() {
        isRecording = true
        KeyRemapModule.setRecording(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            onChange(Shortcut(keyCode: Int(event.keyCode), modifiers: event.modifierFlags))
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        guard isRecording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
        KeyRemapModule.setRecording(false)
    }
}
