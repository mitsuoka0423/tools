// BlockRestorer.compose（Chromium・Slack の選択文字列に改行を入れ直す処理）の確認。
// 座標は Slack 4.53（2026-12）の実測値。実行：scripts/check-block-restorer.sh
import Foundation
import CoreGraphics

typealias Atom = BlockRestorer.Atom

func text(_ t: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, cr: CGFloat, bullet: Bool = false) -> Atom {
    Atom(kind: bullet ? .bullet : .text, text: t, frame: CGRect(x: x, y: y, width: w, height: h),
         lastLineEnd: x + w, firstTokenWidth: w * CGFloat(BlockRestorer.firstTokenLength(t)) / CGFloat(max(1, t.count)), containerRight: cr)
}
func br(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, cr: CGFloat) -> Atom {
    Atom(kind: .paragraphBreak, text: "", frame: CGRect(x: x, y: y, width: w, height: h), lastLineEnd: x + w, firstTokenWidth: 0, containerRight: cr)
}
func lineHeight(_ atoms: [Atom]) -> CGFloat { atoms.filter { $0.kind != .paragraphBreak && $0.frame.height >= 6 }.map(\.frame.height).min()! }

var failures = 0
func check(_ name: String, _ got: String?, _ want: String?) {
    if got == want { print("ok   \(name)") } else { failures += 1; print("FAIL \(name)\n  got:  \(got.map { "\"" + $0.replacingOccurrences(of: "\n", with: "\\n") + "\"" } ?? "nil")\n  want: \(want.map { "\"" + $0.replacingOccurrences(of: "\n", with: "\\n") + "\"" } ?? "nil")") }
}

// 1) Shift+Enter の改行と空行（実測の座標）
do {
    let cr: CGFloat = 991
    let atoms = [text("テスト1 改行の確認です。", 538, 603, 177, 19, cr: cr), text("二行目です。", 538, 626, 89, 18, cr: cr),
                 br(538, 646, 437, 9, cr: cr), text("空行のあとの行です。", 538, 656, 149, 19, cr: cr)]
    check("shift+enter lines and blank line",
          BlockRestorer.compose(selection: "テスト1 改行の確認です。二行目です。\u{FFFC}空行のあとの行です。", atoms: atoms, lineHeight: lineHeight(atoms)),
          "テスト1 改行の確認です。\n二行目です。\n\n空行のあとの行です。")
}
// 2) 箇条書き（黒丸は私用領域文字 U+E506）
do {
    let cr: CGFloat = 991
    let atoms = [text("テスト2 箇条書きの確認です。", 538, 687, 192, 18, cr: cr),
                 text("\u{E506}", 541, 711, 16, 16, cr: cr, bullet: true), text("りんご", 566, 709, 45, 19, cr: cr),
                 text("\u{E506}", 541, 734, 16, 15, cr: cr, bullet: true), text("みかん", 566, 732, 45, 18, cr: cr),
                 text("\u{E506}", 541, 756, 16, 16, cr: cr, bullet: true), text("ぶどう", 566, 754, 45, 19, cr: cr)]
    check("bullet list",
          BlockRestorer.compose(selection: "テスト2 箇条書きの確認です。\u{E506}りんご\u{E506}みかん\u{E506}ぶどう", atoms: atoms, lineHeight: lineHeight(atoms)),
          "テスト2 箇条書きの確認です。\n• りんご\n• みかん\n• ぶどう")
}
// 3) 番号付きリスト＋前後の段落
do {
    let cr: CGFloat = 991
    let atoms = [text("テスト3 番号付きリストの確認です。", 538, 785, 237, 18, cr: cr),
                 text("1. ", 541, 805, 17, 23, cr: cr), text("最初の手順", 566, 807, 75, 19, cr: cr),
                 text("2. ", 541, 828, 17, 23, cr: cr), text("次の手順", 566, 830, 60, 18, cr: cr),
                 text("3. ", 541, 850, 17, 23, cr: cr), text("最後の手順", 566, 852, 75, 19, cr: cr),
                 text("リストのあとの段落です。", 538, 875, 179, 18, cr: cr)]
    check("ordered list between paragraphs",
          BlockRestorer.compose(selection: "テスト3 番号付きリストの確認です。1. 最初の手順2. 次の手順3. 最後の手順リストのあとの段落です。", atoms: atoms, lineHeight: lineHeight(atoms)),
          "テスト3 番号付きリストの確認です。\n1. 最初の手順\n2. 次の手順\n3. 最後の手順\nリストのあとの段落です。")
}
// 4) 文の途中のリンクが画面幅で次の行に折り返されただけ：改行を入れない
do {
    let cr: CGFloat = 975
    // 1 行目「…inline code と」の右端は 830、次の行に URL（幅 170）が来る → 入りきらないので折り返し
    let atoms = [text("テスト5 文の途中に", 538, 600, 120, 18, cr: cr), text("と", 700, 600, 14, 18, cr: cr),
                 text("https://example.com/page", 538, 621, 170, 18, cr: cr), text(" を含みます。", 710, 621, 90, 18, cr: cr)]
    var a2 = atoms; a2[1].frame = CGRect(x: 816, y: 600, width: 14, height: 18); a2[1].lastLineEnd = 830
    check("soft wrap before a link (no newline)",
          BlockRestorer.compose(selection: "テスト5 文の途中にとhttps://example.com/page を含みます。", atoms: a2, lineHeight: lineHeight(a2)),
          "テスト5 文の途中にとhttps://example.com/page を含みます。")
}
// 5) 先頭が要素の途中から・末尾が要素の途中まで
do {
    let cr: CGFloat = 991
    let atoms = [text("前の文です。", 538, 580, 100, 18, cr: cr), text("二つ目の段落", 538, 603, 110, 18, cr: cr), text("三つ目の段落です。", 538, 626, 150, 18, cr: cr)]
    check("partial first and last",
          BlockRestorer.compose(selection: "の文です。二つ目の段落三つ目", atoms: atoms, lineHeight: lineHeight(atoms)),
          "の文です。\n二つ目の段落\n三つ目")
}
// 6) 照合できなければ nil（元の文字列を使う）
do {
    let cr: CGFloat = 991
    let atoms = [text("あいう", 538, 603, 54, 18, cr: cr), text("えおか", 538, 626, 54, 18, cr: cr)]
    check("mismatch returns nil", BlockRestorer.compose(selection: "あいうXえおか", atoms: atoms, lineHeight: 18), nil)
    check("single atom returns nil", BlockRestorer.compose(selection: "あいう", atoms: [atoms[0]], lineHeight: 18), nil)
}
// 7) 選択の終わりが次の要素の頭（文字は 0 個）
do {
    let cr: CGFloat = 991
    let atoms = [text("見出し", 538, 580, 54, 24, cr: cr), text("本文の段落です。", 538, 610, 130, 18, cr: cr), text("次の段落", 538, 633, 72, 18, cr: cr)]
    check("selection ends at start of next block", BlockRestorer.compose(selection: "見出し本文の段落です。", atoms: atoms, lineHeight: 18), "見出し\n本文の段落です。")
}
// 8) 画面幅いっぱいの行の次の行（折り返し）は改行しない／短い行の次の行は改行する
do {
    let cr: CGFloat = 975
    let wrapped = [text("あいうえおかきくけこさしすせそ", 538, 600, 440, 36, cr: cr), text("たちつてと", 538, 636, 90, 18, cr: cr)]
    var w = wrapped; w[0].lastLineEnd = 970; w[0].firstTokenWidth = 18
    check("full line then continuation is not split", BlockRestorer.compose(selection: "あいうえおかきくけこさしすせそたちつてと", atoms: w, lineHeight: 18), "あいうえおかきくけこさしすせそたちつてと")
    var h = wrapped; h[0].lastLineEnd = 700
    check("short last line then next block is split", BlockRestorer.compose(selection: "あいうえおかきくけこさしすせそたちつてと", atoms: h, lineHeight: 18), "あいうえおかきくけこさしすせそ\nたちつてと")
}
// 9) 画面の外で切り取られた要素（高さ 1）は復元しない
do {
    let cr: CGFloat = 991
    let atoms = [text("テスト2 箇条書きの確認です。", 538, 518, 192, 1, cr: cr), text("\u{E506}", 541, 518, 16, 1, cr: cr, bullet: true), text("りんご", 566, 518, 45, 1, cr: cr)]
    check("clipped (off-screen) frames return nil", BlockRestorer.compose(selection: "テスト2 箇条書きの確認です。\u{E506}りんご", atoms: atoms, lineHeight: 1), nil)
}
print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
