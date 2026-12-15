import AppKit
import ApplicationServices

/// Chromium（Slack・Chrome など）が返す選択文字列は、段落・行・リスト項目・引用の切れ目を落とす
/// （2026-12 Slack 4.53 実測：「1 行目」「2 行目」が貼り付き、空行は U+FFFC 1 文字になる）。
/// ツリーの役割や入れ子では切れ目が分からない（引用の行同士や Shift+Enter の行同士は、区切りのない兄弟要素）ので、
/// 選択の両端の要素から共通の祖先を求め、その中の文字の要素が「新しい行から始まるか」を画面上の位置で判定して、
/// 改行を入れ直す。文字そのものは選択文字列のものを使い、要素の文字と照合できなければ nil（呼び出し側は元のまま）。
enum BlockRestorer {
    enum Kind {
        case text
        /// リストの黒丸（Slack はアイコンフォントの私用領域文字 U+E506 で出す）
        case bullet
        /// 空行（Slack の c-mrkdwn__br）。選択文字列では U+FFFC 1 文字になる
        case paragraphBreak
    }

    struct Atom {
        var kind: Kind
        var text: String
        var frame: CGRect
        /// 最後の行の右端（1 行なら frame.maxX）
        var lastLineEnd: CGFloat
        /// 先頭のひとまとまり（英単語・1 文字）の幅
        var firstTokenWidth: CGFloat
        /// この要素を含む段落の右端
        var containerRight: CGFloat
    }

    /// これより低い文字の要素は、画面の外で切り取られた（位置が信用できない）ものとみなす
    static let minLineHeight: CGFloat = 9

    // MARK: 純粋関数（位置と文字だけで決まる。テストしやすい）

    /// 選択文字列に、要素の位置から決めた改行を入れて返す。照合できない・要素が 1 つだけなら nil
    static func compose(selection: String, atoms: [Atom], lineHeight lh: CGFloat) -> String? {
        // 画面の外にスクロールされた要素の位置は、表示領域で切り取られて潰れた値で返ってくる（高さが 1 など）。
        // その位置では改行を決められないので、元の文字列のままにする
        guard atoms.allSatisfy({ $0.kind == .paragraphBreak || ($0.frame.height >= minLineHeight && $0.frame.width >= 1) }) else { return nil }
        let chars = Array(selection)
        var comp: [Character] = [], map: [Int] = []
        for (i, ch) in chars.enumerated() where !isIgnorable(ch) { comp.append(ch); map.append(i) }
        guard !comp.isEmpty else { return nil }

        struct Placed { let atom: Atom; let start: Int; let end: Int; let breakBefore: Bool }
        var placed: [Placed] = []
        var pos = 0
        var pendingBreak = false
        for atom in atoms {
            if atom.kind == .paragraphBreak {
                if !placed.isEmpty { pendingBreak = true }
                continue
            }
            let a = Array(atom.text.filter { !isIgnorable($0) })
            if a.isEmpty { continue }
            if pos >= comp.count { break } // 選択の終わりが、次の要素の頭にある（文字は 0 個）
            let rest = comp[pos...]
            var take = 0
            if placed.isEmpty {
                take = overlap(a, rest) // 選択はこの要素の途中から始まってもよい
                if take == 0 { continue } // この要素は選択より前
            } else if rest.count >= a.count, rest.prefix(a.count).elementsEqual(a) {
                take = a.count
            } else if rest.count < a.count, a.prefix(rest.count).elementsEqual(rest) {
                take = rest.count // 選択の末尾が、この要素の途中
            } else {
                return nil
            }
            placed.append(Placed(atom: atom, start: map[pos], end: map[pos + take - 1] + 1,
                                 breakBefore: pendingBreak && !placed.isEmpty))
            pendingBreak = false
            pos += take
        }
        guard pos == comp.count, placed.count >= 2 else { return nil }

        var out = ""
        for (i, p) in placed.enumerated() {
            let piece = p.atom.kind == .bullet ? "• " : String(chars[p.start..<p.end])
            if i == 0 { out += piece; continue }
            let prev = placed[i - 1]
            let gap = chars[prev.end..<p.start].filter { $0 != "\u{FFFC}" }
            let sep: String
            if gap.contains(where: { $0.isNewline }) { sep = "" } // 選択文字列に、もう改行がある
            else if p.breakBefore { sep = "\n\n" }
            else if startsNewLine(prev.atom, p.atom, lineHeight: lh) { sep = "\n" }
            else { sep = "" }
            if sep.isEmpty {
                out += String(gap) + piece
            } else {
                while let last = out.last, last == " " || last == "\u{00A0}" || last == "\t" { out.removeLast() }
                out += sep + piece
            }
        }
        return out
    }

    /// b は、a の続きではなく、新しい行から始まる（折り返しではない）か
    static func startsNewLine(_ a: Atom, _ b: Atom, lineHeight lh: CGFloat) -> Bool {
        // 同じ行の続き（リンク・強調・黒丸と本文など）
        guard b.frame.minY >= a.frame.maxY - 0.4 * lh else { return false }
        // 画面の幅で折り返されただけなら、a の最後の行に b の先頭が入らなかったはず。
        // 余白は、禁則処理（行頭に来られない文字）で 1〜2 文字早く折り返される分
        return a.lastLineEnd + b.firstTokenWidth + 2.2 * lh <= a.containerRight
    }

    /// 空白・改行・U+FFFC・見えない書式文字は、照合では無いものとして扱う
    static func isIgnorable(_ ch: Character) -> Bool {
        ch.unicodeScalars.allSatisfy {
            CharacterSet.whitespacesAndNewlines.contains($0) || $0.value == 0xFFFC || $0.properties.generalCategory == .format
        }
    }

    /// a の末尾と b の先頭が重なる最大の長さ
    private static func overlap(_ a: [Character], _ b: ArraySlice<Character>) -> Int {
        var k = Swift.min(a.count, b.count)
        while k > 0 {
            if a.suffix(k).elementsEqual(b.prefix(k)) { return k }
            k -= 1
        }
        return 0
    }

    /// 先頭のひとまとまりの長さ（英数字・URL の記号は続けて 1 つ、それ以外は 1 文字）
    static func firstTokenLength(_ s: String) -> Int {
        let word: (Character) -> Bool = { $0.isASCII && ($0.isLetter || $0.isNumber || "#@/_-.:+?=&%~".contains($0)) }
        guard let first = s.first else { return 0 }
        guard word(first) else { return 1 }
        return Swift.min(s.prefix(while: word).count, 40)
    }
}

// MARK: Accessibility から要素を集める

@MainActor
extension BlockRestorer {
    private static let maxNodes = 3_000
    private static let timeBudget: CFTimeInterval = 0.5

    private struct Walk {
        let start: AXUIElement
        let end: AXUIElement
        let deadline: CFAbsoluteTime
        var started = false
        var ended = false
        var failed = false
        var nodes = 0
        var atoms: [Atom] = []
        var elements: [AXUIElement?] = []
    }

    /// 選択範囲（テキストマーカー）の両端の要素から、改行を入れ直した文字列を作る。できなければ nil
    static func restore(holder: AXUIElement, marker: CFTypeRef, text: String) -> String? {
        guard CFGetTypeID(marker) == AXTextMarkerRangeGetTypeID(), text.count <= 50_000 else { return nil }
        let range = unsafeBitCast(marker, to: AXTextMarkerRange.self)
        guard let se = elementFor(holder, AXTextMarkerRangeCopyStartMarker(range)),
              let ee = elementFor(holder, AXTextMarkerRangeCopyEndMarker(range)),
              !CFEqual(se, ee) else { return nil }
        let up = chain(se), down = chain(ee)
        guard let root = up.first(where: { x in down.contains(where: { CFEqual($0, x) }) }) else { return nil }

        var walk = Walk(start: se, end: ee, deadline: CFAbsoluteTimeGetCurrent() + timeBudget)
        visit(root, container: -.infinity, walk: &walk)
        guard walk.started, walk.ended, !walk.failed, walk.atoms.count >= 2 else { return nil }

        // 1 行の高さ：文字の要素のいちばん低いもの
        let heights = walk.atoms.filter { $0.kind != .paragraphBreak }.map(\.frame.height)
        guard let lh = heights.min() else { return nil }
        for i in walk.atoms.indices where walk.atoms[i].kind != .paragraphBreak {
            refine(&walk.atoms[i], element: walk.elements[i], lineHeight: lh)
        }
        return compose(selection: text, atoms: walk.atoms, lineHeight: lh)
    }

    private static func elementFor(_ holder: AXUIElement, _ marker: CFTypeRef) -> AXUIElement? {
        guard let v = SelectionReader.parameterized(holder, "AXUIElementForTextMarker", marker),
              CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    private static func chain(_ el: AXUIElement) -> [AXUIElement] {
        var out = [el]
        while out.count < 60, let p = SelectionReader.element(out[out.count - 1], kAXParentAttribute) { out.append(p) }
        return out
    }

    /// 文書順にたどり、選択の始まりの要素から終わりの要素までの「文字を持つ要素」を集める
    private static func visit(_ el: AXUIElement, container: CGFloat, walk w: inout Walk) {
        if w.ended || w.failed { return }
        w.nodes += 1
        if w.nodes > maxNodes || CFAbsoluteTimeGetCurrent() > w.deadline { w.failed = true; return }
        if CFEqual(el, w.start) { w.started = true }

        let role = SelectionReader.string(el, kAXRoleAttribute)
        let frame = SelectionReader.frame(el)
        var cr = container
        if let f = frame, f.width >= 120 { cr = Swift.max(cr, f.maxX) }
        let classes = SelectionReader.strings(el, "AXDOMClassList") ?? []
        // ホバーで出る操作ボタン（絵文字・返信・共有など）は本文ではない
        if classes.contains(where: { $0.contains("message_actions") }) { return }

        let kids = SelectionReader.value(el, kAXChildrenAttribute) as? [AXUIElement] ?? []
        if w.started {
            switch role {
            case "AXStaticText", "AXListMarker":
                if let v = SelectionReader.string(el, kAXValueAttribute), !v.isEmpty { addText(v, el, frame, cr, &w) }
            case "AXGroup" where SelectionReader.string(el, kAXSubroleAttribute) == "AXEmptyGroup":
                if let f = frame { w.atoms.append(Atom(kind: .paragraphBreak, text: "", frame: f, lastLineEnd: f.maxX, firstTokenWidth: 0, containerRight: cr)); w.elements.append(nil) }
            case "AXButton" where kids.isEmpty && classes.contains(where: { $0.contains("link") }):
                // 子を持たないリンク（Slack の c-link--button）は、文字が title にある
                if let t = SelectionReader.string(el, kAXTitleAttribute) ?? SelectionReader.string(el, kAXDescriptionAttribute), !t.isEmpty {
                    addText(t, el, frame, cr, &w)
                }
            default: break
            }
        }
        if CFEqual(el, w.end) { w.ended = true; return }
        if role == "AXStaticText" { return }
        for kid in kids {
            visit(kid, container: cr, walk: &w)
            if w.ended || w.failed { return }
        }
    }

    private static func addText(_ text: String, _ el: AXUIElement, _ frame: CGRect?, _ cr: CGFloat, _ w: inout Walk) {
        guard let f = frame else { w.failed = true; return }
        let scalars = text.unicodeScalars
        let isBullet = scalars.count == 1 && scalars.first!.properties.generalCategory == .privateUse
        w.atoms.append(Atom(kind: isBullet ? .bullet : .text, text: text, frame: f, lastLineEnd: f.maxX,
                            firstTokenWidth: f.width, containerRight: cr))
        w.elements.append(el)
    }

    /// 1 行の要素は幅から、複数行の要素は文字の位置を聞いて、最後の行の右端と先頭の幅を決める
    private static func refine(_ atom: inout Atom, element: AXUIElement?, lineHeight lh: CGFloat) {
        let count = Swift.max(1, atom.text.count)
        let token = firstTokenLength(atom.text)
        if atom.frame.height <= 1.6 * lh {
            atom.firstTokenWidth = atom.frame.width * CGFloat(token) / CGFloat(count)
            return
        }
        atom.firstTokenWidth = lh
        guard let el = element else { return }
        let utf16 = atom.text.utf16.count
        if let r = bounds(el, location: Swift.max(0, utf16 - 1), length: 1) { atom.lastLineEnd = r.maxX }
        let head = String(atom.text.prefix(token)).utf16.count
        if let r = bounds(el, location: 0, length: head) { atom.firstTokenWidth = r.width }
    }

    private static func bounds(_ el: AXUIElement, location: Int, length: Int) -> CGRect? {
        var cf = CFRange(location: location, length: length)
        guard let range = AXValueCreate(.cfRange, &cf),
              let v = SelectionReader.parameterized(el, kAXBoundsForRangeParameterizedAttribute as String, range),
              CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        return AXValueGetValue(v as! AXValue, .cgRect, &r) && r.width > 0 ? r : nil
    }
}
