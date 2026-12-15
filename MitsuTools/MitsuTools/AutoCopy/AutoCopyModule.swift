import SwiftUI
import Observation

/// 自動コピーの設定。UserDefaults に保存する。
@MainActor
@Observable
final class AutoCopySettings {
    enum WaitMode: String { case auto, manual }

    /// クリックの続きを待つ時間を、自動で決めるか、自分で決めるか
    var waitMode: WaitMode { didSet { defaults.set(waitMode.rawValue, forKey: Keys.waitMode) } }
    /// 自分で決めるときの待つ時間（ミリ秒）
    var manualWaitMs: Int { didSet { defaults.set(manualWaitMs, forKey: Keys.manualWaitMs) } }
    /// ⇧＋移動キーで選んだ範囲もコピーするか
    var keyboardSelection: Bool { didSet { defaults.set(keyboardSelection, forKey: Keys.keyboardSelection) } }
    /// ⌘A の全選択もコピーするか
    var selectAllCopies: Bool { didSet { defaults.set(selectAllCopies, forKey: Keys.selectAll) } }
    var showPopup: Bool { didSet { defaults.set(showPopup, forKey: Keys.showPopup) } }
    var popupSeconds: Double { didSet { defaults.set(popupSeconds, forKey: Keys.popupSeconds) } }
    /// 自動コピーした範囲を選んだまま ⌘V したら、その前にコピーしていた内容を貼り付ける
    var protectPaste: Bool { didSet { defaults.set(protectPaste, forKey: Keys.protectPaste) } }
    /// 自動コピーだけをしないアプリ（一般の「機密情報を扱うアプリ」に加えて）
    var excludedBundleIDs: [String] { didSet { defaults.set(excludedBundleIDs, forKey: Keys.excluded) } }
    /// 選んだ文字を読み取る代わりに、アプリ自身のコピー（⌘C）を使うアプリ。
    /// Slack のように、段落・リスト・引用の区切りを Accessibility に出さないアプリで、貼り付けても元と同じにするため
    var copyCommandBundleIDs: [String] { didSet { defaults.set(copyCommandBundleIDs, forKey: Keys.copyCommand) } }

    @ObservationIgnored private let defaults = UserDefaults.standard

    private enum Keys {
        static let waitMode = "autocopy.waitMode"
        static let manualWaitMs = "autocopy.manualWaitMs"
        static let keyboardSelection = "autocopy.keyboardSelection"
        static let selectAll = "autocopy.selectAllCopies"
        static let showPopup = "autocopy.showPopup"
        static let popupSeconds = "autocopy.popupSeconds"
        static let protectPaste = "autocopy.protectPaste"
        static let excluded = "autocopy.excludedBundleIDs"
        static let copyCommand = "autocopy.copyCommandBundleIDs"
    }

    static let popupChoices: [Double] = [0.8, 1.2, 2.0, 3.0]
    /// ⌘C を送る既定のアプリ（Slack）
    static let defaultCopyCommandBundleIDs = ["com.tinyspeck.slackmacgap"]

    init() {
        defaults.register(defaults: [
            Keys.waitMode: WaitMode.auto.rawValue,
            Keys.manualWaitMs: 300,
            Keys.keyboardSelection: false,
            Keys.selectAll: true,
            Keys.showPopup: true,
            Keys.popupSeconds: 1.2,
            Keys.protectPaste: true,
            Keys.copyCommand: Self.defaultCopyCommandBundleIDs,
        ])
        waitMode = WaitMode(rawValue: defaults.string(forKey: Keys.waitMode) ?? "") ?? .auto
        manualWaitMs = defaults.integer(forKey: Keys.manualWaitMs)
        keyboardSelection = defaults.bool(forKey: Keys.keyboardSelection)
        selectAllCopies = defaults.bool(forKey: Keys.selectAll)
        showPopup = defaults.bool(forKey: Keys.showPopup)
        popupSeconds = defaults.double(forKey: Keys.popupSeconds)
        protectPaste = defaults.bool(forKey: Keys.protectPaste)
        excludedBundleIDs = defaults.stringArray(forKey: Keys.excluded) ?? []
        copyCommandBundleIDs = defaults.stringArray(forKey: Keys.copyCommand) ?? Self.defaultCopyCommandBundleIDs
    }
}

/// 選択範囲の自動コピー。選び終えた範囲を、そのままクリップボードに入れる。
@MainActor
final class AutoCopyModule: ToolModule {
    let id = "autocopy"
    let title = "自動コピー"
    let systemImage = "text.cursor"
    let actions: [ShortcutAction] = []
    var needsAccessibility: Bool { true }
    var showsMenuItemsWhenDisabled: Bool { true }

    let settings = AutoCopySettings()
    let learner = ClickGapLearner()
    private lazy var engine = AutoCopyEngine(settings: settings, learner: learner)

    func start() {
        engine.start()
        SecretPasteGuard.shared.acquire(id)
    }
    func stop() {
        engine.stop()
        SecretPasteGuard.shared.release(id)
    }

    func menuItems() -> AnyView { AnyView(AutoCopyMenuItems(module: self)) }
    func settingsView() -> AnyView { AnyView(AutoCopySettingsView(module: self)) }

    func exportConfig() -> [(key: String, value: TOMLValue)] {
        [
            ("wait_mode", .string(settings.waitMode.rawValue)),
            ("wait_ms", .int(settings.manualWaitMs)),
            ("keyboard_selection", .bool(settings.keyboardSelection)),
            ("select_all", .bool(settings.selectAllCopies)),
            ("show_popup", .bool(settings.showPopup)),
            ("popup_seconds", .double(settings.popupSeconds)),
            ("protect_paste", .bool(settings.protectPaste)),
            ("excluded_apps", .array(settings.excludedBundleIDs.map { .string($0) })),
            ("copy_command_apps", .array(settings.copyCommandBundleIDs.map { .string($0) })),
        ]
    }

    func importConfig(_ table: TOMLTable) {
        let s = settings
        if let v = table["wait_mode"]?.string.flatMap(AutoCopySettings.WaitMode.init(rawValue:)), v != s.waitMode { s.waitMode = v }
        if let v = table["wait_ms"]?.int, v > 0, v != s.manualWaitMs { s.manualWaitMs = v }
        if let v = table["keyboard_selection"]?.bool, v != s.keyboardSelection { s.keyboardSelection = v }
        if let v = table["select_all"]?.bool, v != s.selectAllCopies { s.selectAllCopies = v }
        if let v = table["show_popup"]?.bool, v != s.showPopup { s.showPopup = v }
        if let v = table["popup_seconds"]?.double, v > 0, v != s.popupSeconds { s.popupSeconds = v }
        if let v = table["protect_paste"]?.bool, v != s.protectPaste { s.protectPaste = v }
        if let v = table["excluded_apps"]?.stringArray, v != s.excludedBundleIDs { s.excludedBundleIDs = v }
        if let v = table["copy_command_apps"]?.stringArray, v != s.copyCommandBundleIDs { s.copyCommandBundleIDs = v }
    }
}

private struct AutoCopyMenuItems: View {
    let module: AutoCopyModule

    var body: some View {
        Toggle(isOn: Binding(get: { AppModel.shared.isEnabled(module) },
                             set: { AppModel.shared.setEnabled($0, for: module) })) {
            Label("選択を自動でコピー", systemImage: "text.cursor")
        }
    }
}

struct AutoCopySettingsView: View {
    let module: AutoCopyModule
    @State private var configureNote: String?
    private let editContext = EditContextApps.shared

    var body: some View {
        @Bindable var settings = module.settings
        let learner = module.learner
        let systemMax = ClickGapLearner.systemMaxMs
        Form {
            PermissionBanner(reason: "選んだ文字を読み取るのと、⌘V を見分けるのに使います。")

            if !editContext.items.isEmpty {
                Section {
                    ForEach(editContext.items) { item in
                        HStack(spacing: 8) {
                            Image(nsImage: item.icon).resizable().frame(width: 18, height: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                if item.status == .needsSettings {
                                    Text("このままでは自動コピーが効きません（設定されていません）")
                                        .font(.caption).foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                            if item.status == .ready {
                                Label("設定済み", systemImage: "checkmark.circle.fill")
                                    .font(.caption).labelStyle(.titleAndIcon).foregroundStyle(.green)
                            } else {
                                Button("設定") { configure(item) }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    if let configureNote {
                        Text(configureNote).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    Text("アプリの設定が要るエディタ")
                } footer: {
                    Text("VS Code 系のエディタは、既定の入力方式（EditContext）では選んだ文字を macOS のアクセシビリティに出さず、また支援技術を使っているという設定にしないと選択を外部に見せません。「設定」を押すと、アプリの設定ファイル（settings.json）に editor.editContext: false と editor.accessibilitySupport: \"on\" を書き込みます。書き込み後は、そのアプリのウィンドウを開き直すと効きます。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Section {
                Picker("クリックの続きを待つ時間", selection: $settings.waitMode) {
                    Text("自動").tag(AutoCopySettings.WaitMode.auto)
                    Text("手動").tag(AutoCopySettings.WaitMode.manual)
                }
                .pickerStyle(.segmented)
                if settings.waitMode == .auto {
                    LabeledContent("いまの待つ時間") {
                        Text("\(learner.currentMs) ms").monospacedDigit()
                    }
                    if learner.learnedMs == nil {
                        // 測定中：何をすればよいかを示す
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("測定中").font(.body.weight(.medium))
                                Spacer()
                                Text("あと \(max(0, ClickGapLearner.minimumSamples - learner.samples.count)) 回")
                                    .monospacedDigit().foregroundStyle(.secondary)
                            }
                            ProgressView(value: Double(min(learner.samples.count, ClickGapLearner.minimumSamples)),
                                         total: Double(ClickGapLearner.minimumSamples))
                            Text("ほかのアプリで、ふだんどおりにダブルクリックやトリプルクリックをしてください。クリックの間隔を測り、待つ時間を決めます。決まるまでは \(systemMax) ms 待ちます。")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        LabeledContent("測った間隔") {
                            Text(gapSummary(learner)).monospacedDigit()
                        }
                    }
                    LabeledContent {
                        Button("測り直す") { learner.reset() }
                            .disabled(learner.samples.isEmpty)
                    } label: {
                        Text("測り直す")
                        Text("今までの測定を捨てて、最初から測ります。")
                    }
                } else {
                    LabeledContent("待つ時間") {
                        HStack {
                            Slider(value: Binding(get: { Double(min(settings.manualWaitMs, systemMax)) },
                                                  set: { settings.manualWaitMs = Int(($0 / 10).rounded()) * 10 }),
                                   in: 100...Double(max(systemMax, 110)))
                                .frame(width: 180)
                            Text("\(min(settings.manualWaitMs, systemMax)) ms").monospacedDigit().frame(width: 60, alignment: .trailing)
                        }
                    }
                }
            } footer: {
                Text("ダブルクリックのあと、3 回目のクリックが来るかを待つ時間です。自動では、ふだんのクリックの速さから決め、使い続けるうちに少しずつ合わせます。測った値は保存しないので、アプリを起動し直すと測り直します。上限はシステム設定の「ダブルクリックの間隔」（\(systemMax) ms）です。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle(isOn: $settings.selectAllCopies) {
                    Text("⌘A の全選択もコピーする")
                    Text("書類やウィンドウ全体を ⌘A で選んだとき、その範囲をコピーします。")
                }
                Toggle(isOn: $settings.keyboardSelection) {
                    Text("⇧＋移動キーでの選択もコピーする")
                    Text("⇧＋矢印キーや ⇧＋Home/End など、キーボードでなぞった範囲もコピーします。")
                }
                Toggle(isOn: $settings.protectPaste) {
                    Text("選んだ範囲への貼り付けを守る")
                    Text("選んだまま ⌘V すると、自動コピーの前にコピーしていた内容で置き換えます。")
                }
            }

            Section {
                Toggle("「コピーしました」を表示", isOn: $settings.showPopup)
                if settings.showPopup {
                    Picker("表示する時間", selection: $settings.popupSeconds) {
                        ForEach(AutoCopySettings.popupChoices, id: \.self) { Text("\($0.formatted()) 秒").tag($0) }
                    }
                }
            }

            Section {
                AppListEditor(title: "⌘C を送ってコピーするアプリ", subtitle: "選んだ文字を読み取る代わりに、アプリ自身のコピーを使います",
                              bundleIDs: $settings.copyCommandBundleIDs)
            } footer: {
                Text("Slack などは、段落・リスト・引用の区切りを読み取れないので、改行や箇条書きが崩れたり、貼り付けても元の形に戻らなかったりします。ここに入れたアプリでは、選び終えたときに ⌘C を送り、アプリ自身にコピーさせます（引用・コード・太字・リンクも貼り付けで戻ります）。キーを離すまで待ち、コピーできなければ読み取った文字を使います。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                AppListEditor(title: "自動コピーしないアプリ", subtitle: "一般の「機密情報を扱うアプリ」に加えて、自動コピーだけをしません",
                              bundleIDs: $settings.excludedBundleIDs)
            } footer: {
                Text("パスワードの欄で選んだ文字はコピーしません。自動コピーした内容は、ほかの Apple 製デバイスには送りません。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { editContext.refresh() }
    }

    private func configure(_ item: EditContextApps.Item) {
        switch editContext.configure(item) {
        case .configured:
            configureNote = "\(item.name) の設定に editor.editContext と editor.accessibilitySupport を書き込みました。ウィンドウを開き直すと自動コピーが効くようになります。"
        case .alreadyConfigured:
            configureNote = "\(item.name) の settings.json はすでに設定済みでした。ウィンドウを開き直してください。"
        case .unparseable:
            configureNote = "\(item.name) の settings.json は形が特殊なため、勝手に書き換えられませんでした。設定の内容は \(EditContextGuide.settingSnippet) です。"
        case .failed:
            configureNote = "\(item.name) の settings.json に書き込めませんでした（読み取りや書き込みの権限を確認してください）。"
        }
    }

    private func gapSummary(_ learner: ClickGapLearner) -> String {
        func median(_ a: [Double]) -> String {
            guard !a.isEmpty else { return "—" }
            return "\(Int(a.sorted()[a.count / 2].rounded())) ms"
        }
        return "1→2 回目 \(median(learner.firstGaps)) ・ 2→3 回目 \(median(learner.secondGaps))（中央値、\(learner.samples.count) 回）"
    }
}
