import AppKit

/// マスの区切り方。
nonisolated enum GridLayout: String, CaseIterable, Codable, Sendable {
    /// 画面全体（余白の内側いっぱい）
    case full = "1x1"
    case halves = "1x2"
    /// 上下に 2 分割（上半分・下半分）
    case stacked = "2x1"
    case quad = "2x2"
    case six = "2x3"

    var rows: Int { self == .full || self == .halves ? 1 : 2 }
    var columns: Int { switch self { case .full: 1; case .halves: 2; case .stacked: 1; case .quad: 2; case .six: 3 } }
    var cellCount: Int { rows * columns }
    var label: String { "\(rows)×\(columns)" }

    /// マスの位置を表す言葉。例: 「左上」「中央下」
    func positionName(_ index: Int) -> String {
        switch self {
        case .full: return "全体"
        case .halves: return index == 0 ? "左" : "右"
        case .stacked: return index == 0 ? "上" : "下"
        case .quad: return ["左上", "右上", "左下", "右下"][index]
        case .six: return ["左上", "中央上", "右上", "左下", "中央下", "右下"][index]
        }
    }

    /// マス選択のオーバーレイで tab を押したときの次のレイアウト。
    /// 1×1 はマスが 1 つしかなく選ぶ必要がないので、オーバーレイには出さない。
    static let overlayLayouts: [GridLayout] = [.halves, .stacked, .quad, .six]

    var next: GridLayout {
        let all = GridLayout.overlayLayouts
        guard let index = all.firstIndex(of: self) else { return .quad }
        return all[(index + 1) % all.count]
    }
}

/// ウィンドウをどこに置いたか。
nonisolated enum Placement: Equatable, Sendable {
    /// 2×2・2×3 のマス（index は左上から 0 始まり）。
    case cell(GridLayout, Int)
    /// 左右どちらかに寄せる。step は 1/2 → 1/3 → 2/3 の何番目か。
    case side(left: Bool, step: Int)

    static let sideFractions: [CGFloat] = [1.0 / 2, 1.0 / 3, 2.0 / 3]
    static let sideLabels = ["1/2", "1/3", "2/3"]

    var hudText: String {
        switch self {
        case .cell(.full, _): "画面全体"
        case let .cell(.stacked, index): index == 0 ? "上半分" : "下半分"
        case let .cell(layout, index): "\(layout.label) の\(layout.positionName(index))"
        case let .side(left, step): "\(left ? "左" : "右") \(Placement.sideLabels[step])"
        }
    }
}

/// ギャップと余白を考慮して、マスの位置と大きさを計算する。
/// 座標はすべて Accessibility API と同じ「左上原点」の座標系。
nonisolated struct LayoutGeometry: Sendable {
    var gap: CGFloat
    var margin: CGFloat

    /// 画面端の余白を除いた、ウィンドウを置ける領域。
    func inner(of area: CGRect) -> CGRect { area.insetBy(dx: margin, dy: margin) }

    func frame(for placement: Placement, in area: CGRect) -> CGRect {
        let inner = inner(of: area)
        switch placement {
        case let .cell(layout, index):
            let cols = CGFloat(layout.columns), rows = CGFloat(layout.rows)
            let w = (inner.width - gap * (cols - 1)) / cols
            let h = (inner.height - gap * (rows - 1)) / rows
            let c = CGFloat(index % layout.columns), r = CGFloat(index / layout.columns)
            return CGRect(x: inner.minX + c * (w + gap), y: inner.minY + r * (h + gap), width: w, height: h).integral
        case let .side(left, step):
            // 反対側に同じ割合で置いたウィンドウとの間がちょうど gap になるようにする。
            let width = (inner.width - gap) * Placement.sideFractions[step]
            let x = left ? inner.minX : inner.maxX - width
            return CGRect(x: x, y: inner.minY, width: width, height: inner.height).integral
        }
    }
}

/// タイル表示の並べ方（マスター・スタック）。
/// 1 つなら余白の内側いっぱいに広げる。2 つ以上なら左にマスター、右に残りを縦に等分して積む。
/// 座標は `LayoutGeometry` と同じ左上原点。
nonisolated struct TileLayout: Sendable {
    /// マスターの幅の割合として許す範囲。
    static let masterRatioRange: ClosedRange<Double> = 0.2...0.8

    /// `count` 個のウィンドウを `area`（画面の可視領域）に並べたフレーム。先頭がマスター、残りは上から順。
    /// `minimumSizes` は各ウィンドウがそれより小さくならない大きさ（足りない分や 0 は制限なし）。
    /// 制限のあるウィンドウにはその大きさを渡し、足りない分はほかのウィンドウから削る。
    static func frames(count: Int, in area: CGRect, masterRatio: CGFloat, geometry: LayoutGeometry,
                       minimumSizes: [CGSize] = []) -> [CGRect] {
        guard count > 0 else { return [] }
        let inner = geometry.inner(of: area)
        guard count > 1 else { return [rect(inner.minX, inner.minY, inner.maxX, inner.maxY)] }

        let gap = geometry.gap
        let minimum = { (i: Int) in i < minimumSizes.count ? minimumSizes[i] : .zero }
        let stack = 1..<count

        // マスターとスタックのあいだがちょうど gap になるよう、gap を引いた幅を割る。
        let columns = split(inner.width - gap, weights: [masterRatio, 1 - masterRatio],
                            minimums: [minimum(0).width, stack.map { minimum($0).width }.max() ?? 0])
        let masterRight = (inner.minX + columns[0]).rounded()
        let stackX = masterRight + gap

        let rows = count - 1
        let heights = split(inner.height - gap * CGFloat(rows - 1), weights: Array(repeating: 1, count: rows),
                            minimums: stack.map { minimum($0).height })

        var frames = [rect(inner.minX, inner.minY, masterRight, inner.maxY)]
        var top = inner.minY
        var edge = inner.minY
        for row in 0..<rows {
            edge += heights[row]
            // 下端は 1 回だけ丸め、次の行はそこから gap だけ下げる。上下を別々に丸めると、境目の丸めがずれて gap が崩れる。
            let bottom = row == rows - 1 ? inner.maxY : edge.rounded()
            frames.append(rect(stackX, top, inner.maxX, bottom))
            top = bottom + gap
            edge += gap
        }
        return frames
    }

    /// `total` を `weights` の比で分ける。最小に届かないものは最小にして、残りをほかで比のとおりに分け直す。
    /// 最小の合計が `total` を超えるときは最小のまま返す（はみ出しは避けられない）。
    static func split(_ total: CGFloat, weights: [CGFloat], minimums: [CGFloat]) -> [CGFloat] {
        var sizes = [CGFloat?](repeating: nil, count: weights.count)
        while true {
            let free = weights.indices.filter { sizes[$0] == nil }
            let remaining = total - sizes.compactMap { $0 }.reduce(0, +)
            let weightSum = free.map { weights[$0] }.reduce(0, +)
            let short = free.filter { remaining * weights[$0] / weightSum < minimums[$0] }
            guard !short.isEmpty, weightSum > 0 else {
                for i in free { sizes[i] = weightSum > 0 ? remaining * weights[i] / weightSum : 0 }
                return sizes.map { $0 ?? 0 }
            }
            for i in short { sizes[i] = minimums[i] }
        }
    }

    /// 4 辺の座標をそれぞれ丸めて作る。`integral` は外側へ広げるので、隣との gap が縮んで重なることがある。
    private static func rect(_ left: CGFloat, _ top: CGFloat, _ right: CGFloat, _ bottom: CGFloat) -> CGRect {
        let (l, t, r, b) = (left.rounded(), top.rounded(), right.rounded(), bottom.rounded())
        return CGRect(x: l, y: t, width: r - l, height: b - t)
    }
}

extension NSScreen {
    /// 主ディスプレイの高さ（座標変換に使う）。
    private static var primaryHeight: CGFloat { screens.first?.frame.maxY ?? 0 }

    /// 左下原点の AppKit 座標を、左上原点の Accessibility 座標に変換する。
    static func toAX(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func fromAX(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    var axFrame: CGRect { NSScreen.toAX(frame) }
    var axVisibleFrame: CGRect { NSScreen.toAX(visibleFrame) }

    /// ウィンドウと一番重なっている画面。
    static func best(for axRect: CGRect) -> NSScreen? {
        screens.max { a, b in
            a.axFrame.intersection(axRect).area < b.axFrame.intersection(axRect).area
        } ?? main
    }

    /// 左から右（同じなら上から下）の順に並べた画面。
    static var ordered: [NSScreen] {
        screens.sorted { ($0.frame.minX, -$0.frame.maxY) < ($1.frame.minX, -$1.frame.maxY) }
    }
}

extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }

    func isClose(to other: CGRect, tolerance: CGFloat = 4) -> Bool {
        abs(minX - other.minX) <= tolerance && abs(minY - other.minY) <= tolerance &&
            abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }
}
