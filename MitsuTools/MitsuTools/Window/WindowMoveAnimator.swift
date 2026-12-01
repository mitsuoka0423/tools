import AppKit

/// タイル表示で、ウィンドウが新しい位置へ動くのをどう見せるか。
nonisolated enum TileAnimationStyle: String, CaseIterable, Identifiable, Sendable {
    /// ウィンドウは一瞬で動かし、行き先へ動く枠を重ねる。
    case outline
    /// ウィンドウの位置と大きさを少しずつ変える。
    case window
    /// 位置だけを少しずつ変え、大きさは最後に変える。行き先へ動く枠も重ねる。
    case slide

    var id: String { rawValue }

    var label: String {
        switch self {
        case .outline: "枠で示す"
        case .window: "ウィンドウごと動かす"
        case .slide: "位置だけ動かして枠で示す"
        }
    }
}

/// ウィンドウを Accessibility で少しずつ動かす。AX は位置と大きさを指定するしかないので、
/// 画面の更新に合わせて途中の位置を順に送る。
@MainActor
final class WindowMoveAnimator {
    struct Move {
        let window: AXWindow
        let from: CGRect
        let to: CGRect
    }

    private var timer: Timer?
    private var running: [Move] = []
    private var completion: (() -> Void)?
    /// 次の移動が始まったら、前の移動の確かめ直しをやめるのに使う。
    private var generation = 0

    /// 動いている途中で次の移動が来たら、前の移動はそこでやめる（次の移動はいまの位置から始まる）。
    func run(_ moves: [Move], duration: TimeInterval, resizing: Bool, completion: @escaping () -> Void) {
        stop()
        guard !moves.isEmpty else { completion(); return }
        running = moves
        self.completion = completion
        let start = CACurrentMediaTime()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { _ in
            MainActor.assumeIsolated { [weak self] in
                guard let self else { return }
                let t = min((CACurrentMediaTime() - start) / duration, 1)
                if t >= 1 { self.finish(); return }
                let eased = 1 - pow(1 - t, 3)
                for move in self.running {
                    let frame = Self.interpolate(move.from, move.to, CGFloat(eased))
                    if resizing {
                        move.window.setFrameQuickly(frame)
                    } else {
                        move.window.setPosition(frame.origin)
                    }
                }
            }
        }
    }

    private func finish() {
        let moves = running, completion = self.completion
        stop()
        for move in moves { move.window.setFrame(move.to) }
        // Claude などの Electron アプリは、続けて送った位置と大きさを後から処理するので、最後の指定からずれることがある。
        // 少し待ってずれていたら置き直し、もう少し待ってから終わりを知らせる（すぐ読むと処理前の大きさを最小と見誤る）。
        verify(moves, attempt: 0, generation: generation, completion: completion)
    }

    /// 少し待っては位置と大きさを確かめ、ずれていたら置き直す。何度置き直してもずれるものは、
    /// アプリが受け付けない大きさ（最小の大きさなど）として、そのまま終わりを知らせる。
    private func verify(_ moves: [Move], attempt: Int, generation: Int, completion: (() -> Void)?) {
        after(0.15, generation) { [weak self] in
            let off = moves.filter { !($0.window.frame?.isClose(to: $0.to) ?? true) }
            guard !off.isEmpty, attempt < 3 else { completion?(); return }
            for move in off { move.window.setFrame(move.to) }
            self?.verify(moves, attempt: attempt + 1, generation: generation, completion: completion)
        }
    }

    private func after(_ seconds: TimeInterval, _ generation: Int, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                work()
            }
        }
    }

    private func stop() {
        generation += 1
        timer?.invalidate()
        timer = nil
        running = []
        completion = nil
    }

    private static func interpolate(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * t, y: a.minY + (b.minY - a.minY) * t,
               width: a.width + (b.width - a.width) * t, height: a.height + (b.height - a.height) * t).integral
    }
}
