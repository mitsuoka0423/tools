import AppKit
import QuartzCore

/// タイル表示で動かしたウィンドウの、元の位置から新しい位置へ動く枠を重ねて見せる。
/// ウィンドウ自体は一瞬で動かし、どこへ行ったかはこの枠で伝える。
@MainActor
final class TileMoveOverlay {
    /// 枠が動き終わるまでの時間。
    static let moveDuration: CFTimeInterval = 0.25
    /// 動き終わってから消え始めるまでの時間。
    private static let holdDuration: TimeInterval = 0.15
    private static let fadeDuration: TimeInterval = 0.2

    private var panels: [CGDirectDisplayID: NSPanel] = [:]
    private var hideWork: DispatchWorkItem?
    /// show のたびに増やす。消えるアニメーションの途中で次の移動が始まったら、古いほうの後始末をやめるのに使う。
    private var generation = 0

    /// `moves` は左上原点の座標。元と先が同じものは描かない。
    func show(_ moves: [(from: CGRect, to: CGRect)]) {
        let moves = moves.filter { !$0.from.isClose(to: $0.to) }
        guard !moves.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

        hideWork?.cancel()
        generation += 1
        for panel in panels.values { clear(panel) }

        for move in moves {
            guard let screen = NSScreen.best(for: move.to) else { continue }
            let panel = self.panel(for: screen)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            add(move, to: panel)
        }

        let work = DispatchWorkItem { [weak self] in self?.fadeOut() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.moveDuration + Self.holdDuration, execute: work)
    }

    private func add(_ move: (from: CGRect, to: CGRect), to panel: NSPanel) {
        guard let root = panel.contentView?.layer else { return }
        let from = local(move.from, in: panel), to = local(move.to, in: panel)

        let box = CALayer()
        box.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.15).cgColor
        box.borderColor = NSColor.controlAccentColor.cgColor
        box.borderWidth = 3
        box.cornerRadius = 12
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        box.frame = to
        root.addSublayer(box)
        CATransaction.commit()

        let timing = CAMediaTimingFunction(name: .easeOut)
        for (key, start, end) in [("position", NSValue(point: CGPoint(x: from.midX, y: from.midY)), NSValue(point: CGPoint(x: to.midX, y: to.midY))),
                                  ("bounds.size", NSValue(size: from.size), NSValue(size: to.size))] {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = start
            animation.toValue = end
            animation.duration = Self.moveDuration
            animation.timingFunction = timing
            box.add(animation, forKey: key)
        }
    }

    /// 左上原点のグローバル座標を、パネルの中の座標（左下原点）に直す。
    private func local(_ axRect: CGRect, in panel: NSPanel) -> CGRect {
        let global = NSScreen.fromAX(axRect)
        return global.offsetBy(dx: -panel.frame.minX, dy: -panel.frame.minY)
    }

    private func panel(for screen: NSScreen) -> NSPanel {
        if let panel = panels[screen.displayID] {
            if panel.frame != screen.frame { panel.setFrame(screen.frame, display: false) }
            return panel
        }
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // 新しいウィンドウを出すときの拡大アニメーションが付くと、枠の位置がずれて見える。
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.contentView?.wantsLayer = true
        panel.setFrame(screen.frame, display: false)
        panels[screen.displayID] = panel
        return panel
    }

    private func fadeOut() {
        let visible = panels.values.filter(\.isVisible)
        let generation = self.generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeDuration
            for panel in visible { panel.animator().alphaValue = 0 }
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                for panel in visible {
                    panel.orderOut(nil)
                    self.clear(panel)
                }
            }
        }
    }

    private func clear(_ panel: NSPanel) {
        panel.contentView?.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
    }
}
