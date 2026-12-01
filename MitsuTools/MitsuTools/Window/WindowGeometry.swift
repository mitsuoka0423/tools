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

/// タイル表示で、固定していないウィンドウをどう並べるか。
nonisolated enum TileArrangement: Equatable, Sendable {
    /// 左にマスター、右に残りを縦に積む。値はマスターの幅の割合。
    case masterStack(CGFloat)
    /// 既存のショートカットで固定したウィンドウ（値はそのフレーム）のまわりの、空いた領域に並べる。
    case around([CGRect])
}

/// タイル表示の並べ方。座標は `LayoutGeometry` と同じ左上原点。
nonisolated struct TileLayout: Sendable {
    /// マスターの幅の割合として許す範囲。
    static let masterRatioRange: ClosedRange<Double> = 0.2...0.8
    /// これより細い空きは、ウィンドウを置く領域にしない。
    static let minimumRegionSide: CGFloat = 120

    /// 固定していない `count` 個のウィンドウを `area`（画面の可視領域）に並べたフレーム。
    /// `minimumSizes` は各ウィンドウがそれより小さくならない大きさ（足りない分や 0 は制限なし）。
    /// 制限のあるウィンドウにはその大きさを渡し、足りない分はほかのウィンドウから削る。
    static func frames(count: Int, in area: CGRect, arrangement: TileArrangement, geometry: LayoutGeometry,
                       minimumSizes: [CGSize] = []) -> [CGRect] {
        guard count > 0 else { return [] }
        let inner = geometry.inner(of: area)
        let minimum = { (i: Int) in i < minimumSizes.count ? minimumSizes[i] : .zero }
        switch arrangement {
        case let .masterStack(ratio):
            return masterStack(count: count, inner: inner, ratio: ratio, gap: geometry.gap, minimum: minimum)
        case let .around(pinned):
            return around(pinned, count: count, inner: inner, gap: geometry.gap, minimum: minimum)
        }
    }

    private static func masterStack(count: Int, inner: CGRect, ratio: CGFloat, gap: CGFloat,
                                    minimum: (Int) -> CGSize) -> [CGRect] {
        guard count > 1 else { return [rect(inner.minX, inner.minY, inner.maxX, inner.maxY)] }
        let stack = Array(1..<count)
        // マスターとスタックのあいだがちょうど gap になるよう、gap を引いた幅を割る。
        let columns = split(inner.width - gap, weights: [ratio, 1 - ratio],
                            minimums: [minimum(0).width, stack.map { minimum($0).width }.max() ?? 0])
        let masterRight = (inner.minX + columns[0]).rounded()
        let stackRegion = CGRect(x: masterRight + gap, y: inner.minY, width: inner.maxX - masterRight - gap, height: inner.height)
        return [rect(inner.minX, inner.minY, masterRight, inner.maxY)]
            + line(stackRegion, vertical: true, gap: gap, minimums: stack.map { minimum($0).height })
    }

    /// 指定位置のまわりの空いた領域（左右の帯、指定位置の上下の帯）に、広い領域から順に残りを割り振る。
    /// 空きがなければ（画面全体を指定したとき）、残りは指定位置と同じ場所に重ねる。
    /// 空いた領域に、広い領域から順に割り振る。空きがなければ（画面全体に固定したときなど）、固定したウィンドウの後ろに重ねる。
    private static func around(_ pinned: [CGRect], count: Int, inner: CGRect, gap: CGFloat,
                               minimum: (Int) -> CGSize) -> [CGRect] {
        let regions = freeRegions(around: pinned, in: inner, gap: gap, limit: count)
        guard !regions.isEmpty else { return Array(repeating: pinned.first ?? inner, count: count) }

        var frames: [CGRect] = []
        var next = 0
        for (region, k) in zip(regions, distribute(count, among: regions.map(\.area))) where k > 0 {
            let vertical = region.height >= region.width
            let mins = (next..<next + k).map { vertical ? minimum($0).height : minimum($0).width }
            frames += line(region, vertical: vertical, gap: gap, minimums: mins)
            next += k
        }
        return frames
    }

    /// 固定したウィンドウと gap だけ離れた、空いた長方形を広い順に最大 `limit` 個返す。
    /// 一番広い長方形を取っては、それも埋まったものとして次を探す。長方形の辺は、内側の領域と
    /// 埋まった長方形の辺のどれかに必ず乗るので、それらの組み合わせだけを調べればよい。
    static func freeRegions(around pinned: [CGRect], in inner: CGRect, gap: CGFloat, limit: Int) -> [CGRect] {
        var occupied = pinned.map { $0.insetBy(dx: -gap, dy: -gap) }
        var regions: [CGRect] = []
        while regions.count < limit {
            let xs = edges(inner.minX, inner.maxX, occupied.flatMap { [$0.minX, $0.maxX] })
            let ys = edges(inner.minY, inner.maxY, occupied.flatMap { [$0.minY, $0.maxY] })
            var best: CGRect?
            for (i, x0) in xs.enumerated() {
                for x1 in xs[(i + 1)...] where x1 - x0 >= minimumRegionSide {
                    for (j, y0) in ys.enumerated() {
                        for y1 in ys[(j + 1)...] where y1 - y0 >= minimumRegionSide {
                            let candidate = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                            guard candidate.area > (best?.area ?? 0),
                                  !occupied.contains(where: { overlaps($0, candidate) }) else { continue }
                            best = candidate
                        }
                    }
                }
            }
            guard let best else { break }
            regions.append(best)
            occupied.append(best.insetBy(dx: -gap, dy: -gap))
        }
        return regions
    }

    private static func edges(_ low: CGFloat, _ high: CGFloat, _ values: [CGFloat]) -> [CGFloat] {
        Array(Set([low, high] + values.filter { $0 > low && $0 < high })).sorted()
    }

    /// 辺が接しているだけなら重なりとみなさない。
    private static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        min(a.maxX, b.maxX) - max(a.minX, b.minX) > 0.5 && min(a.maxY, b.maxY) - max(a.minY, b.minY) > 0.5
    }

    /// `count` 個を領域に割り振る。領域より少なければ広い順に 1 つずつ、多ければ広さに比例させる（各 1 つ以上）。
    static func distribute(_ count: Int, among areas: [CGFloat]) -> [Int] {
        guard count > areas.count else { return areas.indices.map { $0 < count ? 1 : 0 } }
        let total = areas.reduce(0, +)
        let extra = count - areas.count
        let exact = areas.map { CGFloat(extra) * $0 / total }
        var counts = exact.map { 1 + Int($0) }
        let byRemainder = exact.indices.sorted { exact[$0] - exact[$0].rounded(.down) > exact[$1] - exact[$1].rounded(.down) }
        for i in byRemainder.prefix(count - counts.reduce(0, +)) { counts[i] += 1 }
        return counts
    }

    /// `region` を縦（または横）に `minimums.count` 個並べる。あいだはちょうど gap。
    private static func line(_ region: CGRect, vertical: Bool, gap: CGFloat, minimums: [CGFloat]) -> [CGRect] {
        let n = minimums.count
        let length = vertical ? region.height : region.width
        let sizes = split(length - gap * CGFloat(n - 1), weights: Array(repeating: 1, count: n), minimums: minimums)
        let start = vertical ? region.minY : region.minX
        let end = vertical ? region.maxY : region.maxX
        var frames: [CGRect] = []
        var low = start
        var edge = start
        for i in 0..<n {
            edge += sizes[i]
            // 終わりの辺は 1 回だけ丸め、次はそこから gap だけ進める。両端を別々に丸めると、境目の丸めがずれて gap が崩れる。
            let high = i == n - 1 ? end : edge.rounded()
            frames.append(vertical ? rect(region.minX, low, region.maxX, high) : rect(low, region.minY, high, region.maxY))
            low = high + gap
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

    var displayID: CGDirectDisplayID {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
    }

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
    nonisolated var area: CGFloat { isNull ? 0 : width * height }

    func isClose(to other: CGRect, tolerance: CGFloat = 4) -> Bool {
        abs(minX - other.minX) <= tolerance && abs(minY - other.minY) <= tolerance &&
            abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }
}
