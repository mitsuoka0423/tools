// README・設定ファイルの見出し・画面の説明に書いたキーの名前とルールが、実装で読めるかの確認。
// 実行：scripts/check-key-remap-docs.sh（引数は、調べるファイル。先頭が README）
import Foundation

var failures = 0
var count = 0
func check(_ ok: Bool, _ name: String) {
    count += 1
    if !ok { failures += 1; print("FAIL \(name)") }
}

let paths = Array(CommandLine.arguments.dropFirst())
let texts = paths.map { try! String(contentsOfFile: $0, encoding: .utf8) }
let readme = texts[0]

// 1) ルールの例は、読めて、書き出しても同じ形になる（"元のキー -> 置き換え先" のような説明は日本語なので対象外）
var examples = 0
for (path, text) in zip(paths, texts) {
    let regex = try! NSRegularExpression(pattern: "[\"`]([!-~]+ -> [!-~]+?)[\"`]")
    for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
        let rule = String(text[Range(match.range(at: 1), in: text)!])
        if rule.contains("\\(") { continue } // Swift の文字列補間は例ではない
        examples += 1
        check(KeyRemapRule(text: rule)?.text == rule, "\((path as NSString).lastPathComponent) の例 \(rule)")
    }
}
check(examples >= 5, "ルールの例が見つからない（\(examples) 個）")

// 2) README の名前の一覧は、実装と過不足なく合う
func names(_ label: String) -> [String] {
    guard let line = readme.components(separatedBy: "\n").first(where: { $0.hasPrefix(label + "  ") }) else {
        check(false, "README に「\(label)」の行がない")
        return []
    }
    return line.dropFirst(label.count).split(separator: " ").flatMap { token -> [String] in
        let ends = token.components(separatedBy: "〜")
        guard ends.count == 2 else { return [String(token)] }
        if let a = Int(ends[0].drop { $0 == "f" }), let b = Int(ends[1].drop { $0 == "f" }) {
            return (a...b).map { (ends[0].hasPrefix("f") ? "f" : "") + String($0) }
        }
        let a = ends[0].unicodeScalars.first!.value, b = ends[1].unicodeScalars.first!.value
        return (a...b).map { String(UnicodeScalar($0)!) }
    }
}
check(Set(names("単独で押す修飾キー")) == Set(ModifierKey.allCases.map(\.rawValue)), "単独で押す修飾キーの一覧")
for name in names("組み合わせる修飾キー") {
    check(Shortcut(configString: name + "+a")?.configString == name + "+a", "修飾キー \(name)")
}
check(Shortcut(keyCode: 0, modifiers: Shortcut.relevantModifiers).configString
    == names("組み合わせる修飾キー").joined(separator: "+") + "+a", "組み合わせる修飾キーの一覧と順番")
let documented = Set(["文字と数字", "移動", "編集", "ファンクション", "日本語入力"].flatMap(names))
let implemented = Set((0..<128).map { Shortcut(keyCode: $0, modifiers: []).configString }.filter { !$0.hasPrefix("keycode:") })
check(documented == implemented, "キーの一覧。README だけ: \(documented.subtracting(implemented).sorted())、実装だけ: \(implemented.subtracting(documented).sorted())")
check(Shortcut(configString: "keycode:10") != nil, "keycode: の書き方")

print("\(count) 件を確認、失敗 \(failures) 件")
exit(failures == 0 ? 0 : 1)
