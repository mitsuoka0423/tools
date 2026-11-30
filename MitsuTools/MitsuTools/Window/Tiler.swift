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

    private enum Keys {
        static let enabled = "window.tiling.enabled"
        static let masterRatio = "window.tiling.masterRatio"
    }

    @ObservationIgnored private let manager: WindowManager
    @ObservationIgnored private var order: [AXWindow] = []
    /// 指定した大きさまで縮まなかったウィンドウの、実際に縮んだ大きさ。
    @ObservationIgnored private var minimumSizes: [(window: AXWindow, size: CGSize)] = []
    /// モジュールがオンのあいだだけ true。タイル表示の設定（isEnabled）とは別に持つ。
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var pendingRetile: Task<Void, Never>?
    @ObservationIgnored private lazy var events = WindowEventSource { [weak self] in self?.scheduleRetile() }

    init(manager: WindowManager) {
        self.manager = manager
        UserDefaults.standard.register(defaults: [Keys.enabled: false, Keys.masterRatio: 0.5])
        isEnabled = UserDefaults.standard.bool(forKey: Keys.enabled)
        masterRatio = Self.normalize(UserDefaults.standard.double(forKey: Keys.masterRatio))
        manager.onGeometryChange = { [weak self] in self?.scheduleRetile() }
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

    func retile() {
        pendingRetile?.cancel()
        pendingRetile = nil
        guard isRunning, isEnabled, AccessibilityPermission.shared.isTrusted else { return }
        reconcile()
        for group in groupedByScreen() {
            // 最小の大きさは AX から読めないので、縮まなかったら覚えて並べ直す。覚えた分は次からも使う。
            if place(group.windows, on: group.screen) { place(group.windows, on: group.screen) }
        }
    }

    /// 並べて、新しく最小の大きさがわかったウィンドウがあれば true を返す。
    @discardableResult
    private func place(_ windows: [AXWindow], on screen: NSScreen) -> Bool {
        let frames = TileLayout.frames(count: windows.count, in: screen.axVisibleFrame, masterRatio: masterRatio,
                                       geometry: manager.geometry, minimumSizes: windows.map(minimumSize(of:)))
        var learned = false
        for (window, target) in zip(windows, frames) {
            if let current = window.frame, current.isClose(to: target) { continue }
            window.setFrame(target)
            guard let actual = window.frame?.size else { continue }
            let known = minimumSize(of: window)
            // ターミナルのように文字の幅に合わせて少し縮めるアプリもあるので、大きいほうへのずれだけを見る。
            let minimum = CGSize(width: actual.width > target.width + 2 ? actual.width : known.width,
                                 height: actual.height > target.height + 2 ? actual.height : known.height)
            if minimum != known {
                minimumSizes.removeAll { $0.window.isSame(as: window) }
                minimumSizes.append((window, minimum))
                learned = true
            }
        }
        return learned
    }

    private func minimumSize(of window: AXWindow) -> CGSize {
        minimumSizes.first { $0.window.isSame(as: window) }?.size ?? .zero
    }

    /// 閉じた・最小化した・隠したウィンドウを `order` から外し、新しく現れたウィンドウを末尾に足す。
    private func reconcile() {
        let present = visibleWindows()
        order.removeAll { window in !present.contains { $0.isSame(as: window) } }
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
        for window in order {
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
    }

    private static func wrap(_ index: Int, _ count: Int) -> Int { ((index % count) + count) % count }

    private func showHUD(_ text: String) {
        guard let screen = AXWindow.focused()?.frame.flatMap(NSScreen.best(for:)) ?? NSScreen.main else { return }
        manager.hud.show(text: text, placement: nil, on: screen)
    }
}
