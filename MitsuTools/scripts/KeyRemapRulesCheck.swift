// キーの置き換えの「規則」と、設定画面のメニューで選べるキーの確認。実際のキー入力は扱わない（実機で確かめる）。
// 実行：scripts/check-keyremap-rules.sh
import AppKit
import Carbon.HIToolbox

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    if ok { print("ok   \(name)") } else { failures += 1; print("FAIL \(name) \(detail())") }
}

// 1) 依頼：ctrl+w を ctrl+↑ に置き換える（設定ファイルの書式 → 規則 → 引き当て）
let rule = KeyRemapRule(text: "ctrl+w -> ctrl+up")
check("\"ctrl+w -> ctrl+up\" が読める", rule != nil)
if let rule {
    check("書き戻すと同じ文字列になる", rule.text == "ctrl+w -> ctrl+up", rule.text)
    let table = KeyRemapTable(rules: [rule])
    let pressed = Shortcut(keyCode: kVK_ANSI_W, modifiers: [.control])
    check("⌃W を押すと、⌃↑ に引き当たる", table.keys[pressed] == Shortcut(keyCode: kVK_UpArrow, modifiers: [.control]))
    check("⌃⇧W（修飾が違う）は引き当たらない", table.keys[Shortcut(keyCode: kVK_ANSI_W, modifiers: [.control, .shift])] == nil)
    check("W だけ（修飾なし）は引き当たらない", table.keys[Shortcut(keyCode: kVK_ANSI_W, modifiers: [])] == nil)
}
// 別名でも書ける（arrowup、control、alt）
check("\"control+w -> control+arrowup\" も同じ規則", KeyRemapRule(text: "control+w -> control+arrowup")?.text == "ctrl+w -> ctrl+up")

// 2) 画面の入力（NSEvent の修飾）は、矢印キーに fn・テンキーの印が付いても、同じ ⌃↑ になる
let withArrowFlags: NSEvent.ModifierFlags = [.control, .function, .numericPad]
check("画面で押した ⌃↑（fn・テンキーの印つき）= 設定ファイルの ctrl+up",
      Shortcut(keyCode: kVK_UpArrow, modifiers: withArrowFlags) == Shortcut(configString: "ctrl+up"))

// 3) メニューの選択肢：すべて、名前が出て、設定ファイルの書式で往復でき、重ならない
let all = KeyChoices.groups.flatMap(\.keyCodes)
check("選択肢が重ならない", Set(all).count == all.count, "\(all.count) 件中 \(Set(all).count) 件")
check("矢印・Home/End・F1〜F20・英数・かなが入っている",
      [kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow, kVK_Home, kVK_End, kVK_F1, kVK_F20, kVK_JIS_Eisu, kVK_JIS_Kana].allSatisfy(all.contains))
for group in KeyChoices.groups {
    for code in group.keyCodes {
        let name = Shortcut.keyName(for: UInt32(code))
        let shortcut = Shortcut(keyCode: code, modifiers: [.control, .option])
        let back = Shortcut(configString: shortcut.configString)
        check("\(group.title) \(name)：表示名があり、\(shortcut.configString) と往復できる",
              !name.hasPrefix("#") && back == shortcut, "name=\(name) config=\(shortcut.configString) back=\(String(describing: back))")
    }
}

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
