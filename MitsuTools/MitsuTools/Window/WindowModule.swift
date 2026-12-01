import SwiftUI
import Carbon.HIToolbox

/// ウィンドウマネージャー。配置のショートカットで動かすのは、アクティブウィンドウ 1 つだけ。
/// タイル表示をオンにすると、画面ごとに全ウィンドウを自動で並べ続ける。
@MainActor
final class WindowModule: ToolModule {
    let id = "window"
    let title = "ウィンドウ"
    let systemImage = "macwindow"
    let needsAccessibility = true

    let manager: WindowManager
    let tiler: Tiler
    private lazy var overlay = GridOverlayController(manager: manager)

    init() {
        let manager = WindowManager()
        self.manager = manager
        tiler = Tiler(manager: manager)
    }

    var actions: [ShortcutAction] {
        var list: [ShortcutAction] = [
            ShortcutAction(id: "window.overlay", title: "マスを選んで配置", defaultShortcut: .ctrlOpt(kVK_ANSI_G),
                           handler: { [weak self] in self?.overlay.toggle() }),
            ShortcutAction(id: "window.full", title: "画面全体に広げる", defaultShortcut: .ctrlOpt(kVK_Return),
                           handler: { [weak self] in self?.manager.snapToCell(.full, 0) }),
            ShortcutAction(id: "window.top", title: "上半分へ", defaultShortcut: .ctrlOpt(kVK_UpArrow),
                           handler: { [weak self] in self?.manager.snapToCell(.stacked, 0) }),
            ShortcutAction(id: "window.bottom", title: "下半分へ", defaultShortcut: .ctrlOpt(kVK_DownArrow),
                           handler: { [weak self] in self?.manager.snapToCell(.stacked, 1) }),
            ShortcutAction(id: "window.left", title: "左へ（1/2 → 1/3 → 2/3）", defaultShortcut: .ctrlOpt(kVK_LeftArrow),
                           handler: { [weak self] in self?.manager.snapToSide(left: true) }),
            ShortcutAction(id: "window.right", title: "右へ（1/2 → 1/3 → 2/3）", defaultShortcut: .ctrlOpt(kVK_RightArrow),
                           handler: { [weak self] in self?.manager.snapToSide(left: false) }),
        ]
        for i in 0..<GridLayout.quad.cellCount {
            list.append(ShortcutAction(id: "window.quad.\(i + 1)", title: "2×2 の\(GridLayout.quad.positionName(i))",
                                       defaultShortcut: .ctrlOpt(Shortcut.digitKeyCodes[i]),
                                       handler: { [weak self] in self?.manager.snapToCell(.quad, i) }))
        }
        for i in 0..<GridLayout.six.cellCount {
            list.append(ShortcutAction(id: "window.six.\(i + 1)", title: "2×3 の\(GridLayout.six.positionName(i))",
                                       defaultShortcut: .ctrlOptShift(Shortcut.digitKeyCodes[i]),
                                       handler: { [weak self] in self?.manager.snapToCell(.six, i) }))
        }
        list += [
            ShortcutAction(id: "window.display.prev", title: "前のディスプレイへ", defaultShortcut: .ctrlOptCmd(kVK_LeftArrow),
                           handler: { [weak self] in self?.manager.moveToDisplay(next: false) }),
            ShortcutAction(id: "window.display.next", title: "次のディスプレイへ", defaultShortcut: .ctrlOptCmd(kVK_RightArrow),
                           handler: { [weak self] in self?.manager.moveToDisplay(next: true) }),
            ShortcutAction(id: "window.tiling.toggle", title: "タイル表示のオン/オフ", defaultShortcut: .ctrlOpt(kVK_ANSI_T),
                           handler: { [weak self] in self?.tiler.toggle() }),
            ShortcutAction(id: "window.tiling.focus.next", title: "次のウィンドウを選ぶ", defaultShortcut: .ctrlOpt(kVK_ANSI_J),
                           handler: { [weak self] in self?.tiler.focus(next: true) }),
            ShortcutAction(id: "window.tiling.focus.prev", title: "前のウィンドウを選ぶ", defaultShortcut: .ctrlOpt(kVK_ANSI_K),
                           handler: { [weak self] in self?.tiler.focus(next: false) }),
            ShortcutAction(id: "window.tiling.move.next", title: "次の位置と入れ替える", defaultShortcut: .ctrlOptShift(kVK_ANSI_J),
                           handler: { [weak self] in self?.tiler.move(next: true) }),
            ShortcutAction(id: "window.tiling.move.prev", title: "前の位置と入れ替える", defaultShortcut: .ctrlOptShift(kVK_ANSI_K),
                           handler: { [weak self] in self?.tiler.move(next: false) }),
            ShortcutAction(id: "window.tiling.master", title: "メインと入れ替える", defaultShortcut: .ctrlOptShift(kVK_Return),
                           handler: { [weak self] in self?.tiler.swapWithMaster() }),
            ShortcutAction(id: "window.tiling.shrink", title: "メインを狭める", defaultShortcut: .ctrlOpt(kVK_ANSI_H),
                           handler: { [weak self] in self?.tiler.adjustMaster(by: -0.05) }),
            ShortcutAction(id: "window.tiling.grow", title: "メインを広げる", defaultShortcut: .ctrlOpt(kVK_ANSI_L),
                           handler: { [weak self] in self?.tiler.adjustMaster(by: 0.05) }),
        ]
        return list
    }

    func start() { tiler.resume() }
    func stop() {
        overlay.close()
        tiler.suspend()
    }

    // HIG に合わせ、ウィンドウ操作はメニューに出さずショートカットだけで行う。
    func settingsView() -> AnyView { AnyView(WindowSettingsView(manager: manager, tiler: tiler)) }

    func exportConfig() -> [(key: String, value: TOMLValue)] {
        [("gap", .double(manager.gap)), ("margin", .double(manager.margin)),
         ("tiling", .bool(tiler.isEnabled)), ("master_ratio", .double(tiler.masterRatio)),
         ("animation", .string(tiler.animationStyle.rawValue)), ("animation_duration", .double(tiler.animationDuration))]
    }

    func importConfig(_ table: TOMLTable) {
        if let v = table["gap"]?.double, v >= 0, v != manager.gap { manager.gap = v }
        if let v = table["margin"]?.double, v >= 0, v != manager.margin { manager.margin = v }
        if let v = table["tiling"]?.bool, v != tiler.isEnabled { tiler.isEnabled = v }
        if let v = table["master_ratio"]?.double, v != tiler.masterRatio { tiler.masterRatio = v }
        if let v = table["animation"]?.string.flatMap(TileAnimationStyle.init), v != tiler.animationStyle { tiler.animationStyle = v }
        if let v = table["animation_duration"]?.double, v != tiler.animationDuration { tiler.animationDuration = v }
    }
}

struct WindowSettingsView: View {
    @Bindable var manager: WindowManager
    @Bindable var tiler: Tiler

    /// ショートカットはグループごとに切り替えて出す（全部並べると縦に長くなるため）
    private enum Group: String, CaseIterable, Identifiable {
        case basic, quad, six, display, tiling
        var id: String { rawValue }
        var label: String {
            switch self {
            case .basic: "配置"
            case .quad: "2×2"
            case .six: "2×3"
            case .display: "ディスプレイ"
            case .tiling: "タイル"
            }
        }
    }

    /// 最後に見たグループを次も出す
    @AppStorage("settings.window.group") private var group: Group = .basic

    var body: some View {
        Form {
            PermissionBanner(reason: "ウィンドウを動かすのに使います。")
            Section {
                IconRow(icon: .gap, title: "ウィンドウ間のギャップ") { slider($manager.gap) }
                IconRow(icon: .margin, title: "画面端の余白") { slider($manager.margin) }
            }
            Section {
                IconRow(icon: .tile(highlight: [0, 1, 2]), title: "タイル表示") {
                    Toggle("タイル表示", isOn: $tiler.isEnabled).labelsHidden()
                }
                IconRow(icon: .tile(highlight: [0]), title: "メインの幅") { ratioSlider }
                IconRow(icon: .tile(highlight: [1]), title: "動きの見せ方") {
                    Picker("動きの見せ方", selection: $tiler.animationStyle) {
                        ForEach(TileAnimationStyle.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                IconRow(icon: .tile(highlight: [1]), title: "動く時間") { durationSlider }
            } footer: {
                Text("オンにすると、画面ごとに開いているウィンドウをメインと残りに分けて自動で並べます。")
            }
            Section {
                switch group {
                case .basic:
                    row(.overlay, "マスを選んで配置", "window.overlay")
                    row(.cell(.full, 0), "画面全体に広げる", "window.full")
                    row(.cell(.stacked, 0), "上半分へ", "window.top")
                    row(.cell(.stacked, 1), "下半分へ", "window.bottom")
                    row(.side(left: true), "左へ（1/2 → 1/3 → 2/3）", "window.left")
                    row(.side(left: false), "右へ（1/2 → 1/3 → 2/3）", "window.right")
                case .quad:
                    ForEach(0..<GridLayout.quad.cellCount, id: \.self) { i in
                        row(.cell(.quad, i), GridLayout.quad.positionName(i), "window.quad.\(i + 1)")
                    }
                case .six:
                    ForEach(0..<GridLayout.six.cellCount, id: \.self) { i in
                        row(.cell(.six, i), GridLayout.six.positionName(i), "window.six.\(i + 1)")
                    }
                case .display:
                    row(.display(next: false), "前のディスプレイへ", "window.display.prev")
                    row(.display(next: true), "次のディスプレイへ", "window.display.next")
                case .tiling:
                    row(.tile(highlight: [0, 1, 2]), "タイル表示のオン/オフ", "window.tiling.toggle")
                    row(.tile(highlight: [1]), "次のウィンドウを選ぶ", "window.tiling.focus.next")
                    row(.tile(highlight: [2]), "前のウィンドウを選ぶ", "window.tiling.focus.prev")
                    row(.tile(highlight: [1]), "次の位置と入れ替える", "window.tiling.move.next")
                    row(.tile(highlight: [2]), "前の位置と入れ替える", "window.tiling.move.prev")
                    row(.tile(highlight: [0]), "メインと入れ替える", "window.tiling.master")
                    row(.tile(highlight: [0], master: 0.35), "メインを狭める", "window.tiling.shrink")
                    row(.tile(highlight: [0], master: 0.65), "メインを広げる", "window.tiling.grow")
                }
            } header: {
                HStack {
                    Text("ショートカット")
                    Spacer()
                    Picker("ショートカットのグループ", selection: $group) {
                        ForEach(Group.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
    }

    private func row(_ icon: LayoutIcon.Kind, _ title: String, _ actionID: String) -> some View {
        IconRow(icon: icon, title: title) { ShortcutRecorder(actionID: actionID) }
    }

    private var ratioSlider: some View {
        HStack {
            Slider(value: $tiler.masterRatio, in: TileLayout.masterRatioRange, step: 0.05).frame(width: 160)
            Text("\(Int((tiler.masterRatio * 100).rounded())) %").monospacedDigit().frame(width: 44, alignment: .trailing)
        }
    }

    private var durationSlider: some View {
        HStack {
            Slider(value: $tiler.animationDuration, in: Tiler.animationDurationRange, step: 0.05).frame(width: 160)
            Text(String(format: "%.2f 秒", tiler.animationDuration)).monospacedDigit().frame(width: 56, alignment: .trailing)
        }
    }

    private func slider(_ value: Binding<Double>) -> some View {
        HStack {
            Slider(value: value, in: 0...40, step: 1).frame(width: 160)
            Text("\(Int(value.wrappedValue)) pt").monospacedDigit().frame(width: 44, alignment: .trailing)
        }
    }
}
