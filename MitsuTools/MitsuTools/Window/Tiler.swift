import AppKit
import Observation

/// タイル表示。画面ごとに、開いているウィンドウをマスター・スタックの形に並べ続ける。
///
/// 並び順は全画面で 1 つの `order` に持つ。画面ごとの並びは、そのうちその画面にあるウィンドウを順に取り出したもの。
@MainActor
@Observable
final class Tiler {
    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            syncEvents()
        }
    }

    /// マスターが占める幅の割合。
    var masterRatio: Double {
        didSet {
            let normalized = Self.normalize(masterRatio)
            if normalized != masterRatio { masterRatio = normalized }
            UserDefaults.standard.set(masterRatio, forKey: Keys.masterRatio)
            scheduleRetile()
        }
    }

    var animationStyle: TileAnimationStyle {
        didSet { UserDefaults.standard.set(animationStyle.rawValue, forKey: Keys.animationStyle) }
    }

    /// 動きを見せる秒数。
    var animationDuration: Double {
        didSet {
            let normalized = Self.normalizeDuration(animationDuration)
            if normalized != animationDuration { animationDuration = normalized }
            UserDefaults.standard.set(animationDuration, forKey: Keys.animationDuration)
        }
    }

    static let animationDurationRange: ClosedRange<Double> = 0.1...1.0

    private static func normalizeDuration(_ seconds: Double) -> Double {
        ((min(max(seconds, animationDurationRange.lowerBound), animationDurationRange.upperBound)) * 100).rounded() / 100
    }

    private enum Keys {
        static let enabled = "window.tiling.enabled"
        static let masterRatio = "window.tiling.masterRatio"
        static let animationStyle = "window.tiling.animation"
        static let animationDuration = "window.tiling.animationDuration"
    }

    @ObservationIgnored private let manager: WindowManager
    @ObservationIgnored private var order: [AXWindow] = []
    /// いまの Space に見えている、並べる対象のウィンドウ。`reconcile` で更新する。
    @ObservationIgnored private var present: [AXWindow] = []
    /// 指定した大きさまで縮まなかったウィンドウの、実際に縮んだ大きさ。
    @ObservationIgnored private var minimumSizes: [(window: AXWindow, size: CGSize)] = []
    /// 既存のショートカットで動かして、その位置に固定したウィンドウ。人がそこに出したくて動かしたものなので、
    /// タイル表示がオンのあいだは動かさない。オフにすると全部はずす。
    @ObservationIgnored private var pins: [Pin] = []

    private struct Pin {
        var window: AXWindow
        let placement: Placement
        let display: CGDirectDisplayID
    }
    /// モジュールがオンのあいだだけ true。タイル表示の設定（isEnabled）とは別に持つ。
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var pendingRetile: Task<Void, Never>?
    @ObservationIgnored private let moveOverlay = TileMoveOverlay()
    @ObservationIgnored private let animator = WindowMoveAnimator()
    @ObservationIgnored private lazy var events = WindowEventSource { [weak self] in self?.scheduleRetile() }

    init(manager: WindowManager) {
        self.manager = manager
        UserDefaults.standard.register(defaults: [Keys.enabled: false, Keys.masterRatio: 0.5, Keys.animationDuration: 0.25])
        isEnabled = UserDefaults.standard.bool(forKey: Keys.enabled)
        masterRatio = Self.normalize(UserDefaults.standard.double(forKey: Keys.masterRatio))
        animationDuration = Self.normalizeDuration(UserDefaults.standard.double(forKey: Keys.animationDuration))
        animationStyle = UserDefaults.standard.string(forKey: Keys.animationStyle).flatMap(TileAnimationStyle.init) ?? .outline
        manager.onGeometryChange = { [weak self] in self?.scheduleRetile() }
        manager.tilingPlacement = { [weak self] in self?.place($0, at: $1, on: $2) ?? false }
        manager.onWindowMoved = { [weak self] in self?.retile() }
    }

    /// 範囲に収め、0.05 刻みの足し算やスライダーで出る 0.6000000000000001 のような誤差を丸める。
    private static func normalize(_ ratio: Double) -> Double {
        let clamped = min(max(ratio, TileLayout.masterRatioRange.lowerBound), TileLayout.masterRatioRange.upperBound)
        return (clamped * 100).rounded() / 100
    }

    // MARK: 状態の切り替え

    /// モジュールをオンにしたとき。タイル表示がオンなら見張りを始める。
    func resume() {
        isRunning = true
        syncEvents()
    }

    /// モジュールをオフにしたとき。設定（isEnabled）は残したまま見張りを止める。
    func suspend() {
        isRunning = false
        syncEvents()
    }

    /// 出来事の見張りを動かすかどうかを決める唯一の場所。
    private func syncEvents() {
        if isRunning && isEnabled {
            events.start()
            scheduleRetile()
        } else {
            events.stop()
            pins.removeAll()
            pendingRetile?.cancel()
            pendingRetile = nil
        }
    }

    // MARK: 並べ直し

    /// 出来事が続けて起きても 1 回にまとめて並べ直す。
    func scheduleRetile() {
        guard isRunning, isEnabled else { return }
        pendingRetile?.cancel()
        pendingRetile = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.retile()
        }
    }

    /// `movedFrom` は、並べ直す前にすでに動かしたウィンドウの元の位置。動きを見せる始まりに使う。
    func retile(movedFrom: (window: AXWindow, frame: CGRect)? = nil) {
        pendingRetile?.cancel()
        pendingRetile = nil
        guard isRunning, isEnabled, AccessibilityPermission.shared.isTrusted else { return }
        reconcile()
        let groups = groupedByScreen()
        // 固定したウィンドウが閉じたか、ほかの画面へ移ったらはずす。別の Space にあるだけなら残す。
        pins.removeAll { pin in
            !order.contains { $0.isSame(as: pin.window) }
                || groups.contains { $0.screen.displayID != pin.display && $0.windows.contains { $0.isSame(as: pin.window) } }
        }
        var moves: [WindowMoveAnimator.Move] = []
        for group in groups {
            for (window, target) in targets(for: group) {
                guard let current = window.frame, !current.isClose(to: target) else { continue }
                let from = movedFrom.flatMap { $0.window.isSame(as: window) ? $0.frame : nil } ?? current
                moves.append(.init(window: window, from: from, to: target))
            }
        }
        guard !moves.isEmpty else { return }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        switch reduceMotion ? .outline : animationStyle {
        case .outline:
            for move in moves { move.window.setFrame(move.to) }
            moveOverlay.show(moves.map { (from: $0.from, to: $0.window.frame ?? $0.to) }, duration: animationDuration)
            settle(moves)
        case .window, .slide:
            if animationStyle == .slide { moveOverlay.show(moves.map { (from: $0.from, to: $0.to) }, duration: animationDuration) }
            animator.run(moves, duration: animationDuration, resizing: animationStyle == .window) { [weak self] in
                self?.settle(moves)
            }
        }
    }

    /// 動かし終えたウィンドウが指定の大きさまで縮んだかを見る。最小の大きさは AX から読めないので、
    /// 縮まなかったら覚えて並べ直す。覚えた分は次からも使う。
    private func settle(_ moves: [WindowMoveAnimator.Move]) {
        var learned = false
        for move in moves {
            guard let actual = move.window.frame?.size else { continue }
            let known = minimumSize(of: move.window)
            // ターミナルのように文字の幅に合わせて少し縮めるアプリもあるので、大きいほうへのずれだけを見る。
            let minimum = CGSize(width: actual.width > move.to.width + 2 ? actual.width : known.width,
                                 height: actual.height > move.to.height + 2 ? actual.height : known.height)
            if minimum != known {
                minimumSizes.removeAll { $0.window.isSame(as: move.window) }
                minimumSizes.append((move.window, minimum))
                learned = true
            }
        }
        if learned { retile() }
    }

    /// 固定したウィンドウは固定した位置に、残りはマスター・スタックか、固定したウィンドウのまわりの空きに置く。
    private func targets(for group: (screen: NSScreen, windows: [AXWindow])) -> [(AXWindow, CGRect)] {
        let area = group.screen.axVisibleFrame
        let pinned = group.windows.compactMap { window in
            pins.first { $0.display == group.screen.displayID && $0.window.isSame(as: window) }
                .map { (window, manager.geometry.frame(for: $0.placement, in: area)) }
        }
        let free = group.windows.filter { window in !pinned.contains { $0.0.isSame(as: window) } }
        let arrangement: TileArrangement = pinned.isEmpty ? .masterStack(masterRatio) : .around(pinned.map(\.1))
        let frames = TileLayout.frames(count: free.count, in: area, arrangement: arrangement,
                                       geometry: manager.geometry, minimumSizes: free.map(minimumSize(of:)))
        return pinned + Array(zip(free, frames))
    }

    /// 既存のショートカットでの配置を、タイル表示への指示として受け取る。
    /// 動かしたウィンドウを指定の位置に固定し、ほかのウィンドウは空いた領域に並べ直す。
    /// タイルの対象でないウィンドウなら false を返し、ふつうの配置に任せる。
    func place(_ window: AXWindow, at placement: Placement, on screen: NSScreen) -> Bool {
        guard isRunning, isEnabled else { return false }
        reconcile()
        guard order.contains(where: { $0.isSame(as: window) }) else { return false }
        let target = manager.geometry.frame(for: placement, in: screen.axVisibleFrame)
        // すでにその位置にあるなら、何も変えない（ほかのウィンドウも動かさない）。
        guard let from = window.frame else { return true }
        let sameScreen = NSScreen.best(for: from) == screen
        if sameScreen && from.isClose(to: target) { return true }

        // 新しく固定する位置に重なる、前に固定したウィンドウははずして、空きに並べ直す。
        pins.removeAll { pin in
            pin.window.isSame(as: window) || (pin.display == screen.displayID
                && manager.geometry.frame(for: pin.placement, in: screen.axVisibleFrame).intersects(target.insetBy(dx: 1, dy: 1)))
        }
        pins.append(Pin(window: window, placement: placement, display: screen.displayID))
        guard !sameScreen else { retile(); return true }
        // ディスプレイを移すときは、先に移しておくと移した先の画面の並びに入る。
        window.setFrame(target)
        retile(movedFrom: (window, from))
        return true
    }

    private func minimumSize(of window: AXWindow) -> CGSize {
        minimumSizes.first { $0.window.isSame(as: window) }?.size ?? .zero
    }

    /// 閉じたウィンドウを `order` から外し、新しく現れたウィンドウを末尾に足す。
    /// 別の Space にある・最小化した・アプリごと隠したウィンドウは、並び順と固定を残したまま並べる対象から外す。
    /// 戻ってきたときに元の場所に戻れば、Space を切り替えても整列済みのウィンドウは動かない。
    private func reconcile() {
        present = visibleWindows()
        order.removeAll { window in !present.contains { $0.isSame(as: window) } && !window.exists }
        minimumSizes.removeAll { entry in !order.contains { $0.isSame(as: entry.window) } }
        for window in present where !order.contains(where: { $0.isSame(as: window) }) {
            order.append(window)
            events.watch(window)
        }
    }

    private func visibleWindows() -> [AXWindow] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        var windows: [AXWindow] = []
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular && !app.isTerminated && app.processIdentifier != myPID {
            events.attach(pid: app.processIdentifier)
            guard !app.isHidden else { continue }
            windows += AXWindow.windows(of: app.processIdentifier).filter(\.isTileable)
        }
        return windows
    }

    /// `order` のウィンドウを、いま最も重なっている画面ごとに分ける。各画面の並びは `order` の順のまま。
    private func groupedByScreen() -> [(screen: NSScreen, windows: [AXWindow])] {
        var groups: [(screen: NSScreen, windows: [AXWindow])] = []
        for window in order where present.contains(where: { $0.isSame(as: window) }) {
            guard let frame = window.frame, let screen = NSScreen.best(for: frame) else { continue }
            if let index = groups.firstIndex(where: { $0.screen == screen }) {
                groups[index].windows.append(window)
            } else {
                groups.append((screen, [window]))
            }
        }
        return groups
    }

    // MARK: 操作

    func toggle() {
        if !isEnabled, !AccessibilityPermission.shared.isTrusted {
            AccessibilityPermission.shared.request()
            return
        }
        isEnabled.toggle()
        showHUD("タイル表示 \(isEnabled ? "オン" : "オフ")")
    }

    /// 同じ画面のタイルのなかで、次（前）のウィンドウへフォーカスを移す。端からは反対の端へ回り込む。
    func focus(next: Bool) {
        guard let current = focusedTiles(), current.windows.count > 1 else { return }
        current.windows[Self.wrap(current.index + (next ? 1 : -1), current.windows.count)].focus()
    }

    /// フォーカス中のウィンドウを、同じ画面の次（前）のウィンドウと入れ替える。
    func move(next: Bool) {
        guard let current = focusedTiles(), current.windows.count > 1 else { return }
        swapInOrder(current.windows[current.index],
                    current.windows[Self.wrap(current.index + (next ? 1 : -1), current.windows.count)])
        retile()
    }

    /// フォーカス中のウィンドウをマスターにする。すでにマスターなら、2 番目のウィンドウと入れ替える。
    func swapWithMaster() {
        guard let current = focusedTiles(), current.windows.count > 1 else { return }
        swapInOrder(current.windows[current.index], current.windows[current.index == 0 ? 1 : 0])
        retile()
    }

    func adjustMaster(by delta: Double) {
        guard ready() else { return }
        // 幅の調整はマスター・スタックへの指示なので、フォーカス中の画面の固定ははずす。
        if let frame = AXWindow.focused()?.frame, let screen = NSScreen.best(for: frame) {
            pins.removeAll { $0.display == screen.displayID }
        }
        masterRatio += delta
        retile()
        showHUD("メインの幅 \(Int((masterRatio * 100).rounded())) %")
    }

    // MARK: 内部

    /// 操作してよい状態か。許可がなければ許可を求め、タイル表示がオフなら音で知らせる。
    private func ready() -> Bool {
        guard AccessibilityPermission.shared.isTrusted else {
            AccessibilityPermission.shared.request()
            return false
        }
        guard isEnabled else {
            NSSound.beep()
            return false
        }
        return true
    }

    /// フォーカス中のウィンドウと、その画面のタイルの並び。フォーカス中のウィンドウがタイルにないときは音で知らせる。
    private func focusedTiles() -> (windows: [AXWindow], index: Int)? {
        guard ready() else { return nil }
        reconcile()
        guard let focused = AXWindow.focused(),
              let group = groupedByScreen().first(where: { $0.windows.contains { $0.isSame(as: focused) } }),
              let index = group.windows.firstIndex(where: { $0.isSame(as: focused) }) else {
            NSSound.beep()
            return nil
        }
        return (group.windows, index)
    }

    private func swapInOrder(_ a: AXWindow, _ b: AXWindow) {
        guard let i = order.firstIndex(where: { $0.isSame(as: a) }),
              let j = order.firstIndex(where: { $0.isSame(as: b) }) else { return }
        order.swapAt(i, j)
        // 入れ替えは人の指示なので、固定した位置も入れ替える（相手が固定の位置へ行く）。
        for k in pins.indices {
            if pins[k].window.isSame(as: a) { pins[k].window = b } else if pins[k].window.isSame(as: b) { pins[k].window = a }
        }
    }

    private static func wrap(_ index: Int, _ count: Int) -> Int { ((index % count) + count) % count }

    private func showHUD(_ text: String) {
        guard let screen = AXWindow.focused()?.frame.flatMap(NSScreen.best(for:)) ?? NSScreen.main else { return }
        manager.hud.show(text: text, placement: nil, on: screen)
    }
}
