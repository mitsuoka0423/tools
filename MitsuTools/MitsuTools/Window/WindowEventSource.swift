import AppKit
import ApplicationServices

/// タイル表示を並べ直すきっかけになる出来事を集める。
/// アプリやウィンドウの増減・Space や画面の変化を見張り、何が起きたかは区別せず `onChange` を呼ぶ。
@MainActor
final class WindowEventSource {
    private let onChange: @MainActor () -> Void
    private(set) var isStarted = false
    private var tokens: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    /// アプリごとの AXObserver。ウィンドウの作成はアプリに、破棄・最小化は各ウィンドウに登録する。
    private var observers: [pid_t: AXObserver] = [:]
    private var attempts: [pid_t: Int] = [:]

    init(onChange: @escaping @MainActor () -> Void) { self.onChange = onChange }

    // MARK: 開始と停止

    func start() {
        guard !isStarted else { return }
        isStarted = true
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            listen(workspace, name) { [weak self] _ in self?.onChange() }
        }
        listen(workspace, NSWorkspace.didTerminateApplicationNotification) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self?.detach(pid: app.processIdentifier)
            }
            self?.onChange()
        }
        listen(.default, NSApplication.didChangeScreenParametersNotification) { [weak self] _ in self?.onChange() }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        for entry in tokens { entry.center.removeObserver(entry.token) }
        tokens.removeAll()
        for pid in Array(observers.keys) { detach(pid: pid) }
        attempts.removeAll()
    }

    private func listen(_ center: NotificationCenter, _ name: Notification.Name,
                        _ handler: @escaping @MainActor (Notification) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { note in
            MainActor.assumeIsolated { handler(note) }
        }
        tokens.append((center, token))
    }

    // MARK: Accessibility の通知

    /// アプリのウィンドウ作成を見張る。見張り済みなら何もしない。
    func attach(pid: pid_t) {
        guard isStarted, observers[pid] == nil else { return }
        var created: AXObserver?
        let status = AXObserverCreate(pid, { _, _, _, refcon in
            guard let refcon else { return }
            let source = Unmanaged<WindowEventSource>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { source.onChange() }
        }, &created)
        guard status == .success, let observer = created else { return }

        let result = AXObserverAddNotification(observer, AXUIElementCreateApplication(pid),
                                               kAXWindowCreatedNotification as CFString, refcon)
        guard result == .success else { retry(pid: pid, after: result); return }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        observers[pid] = observer
        attempts[pid] = nil
    }

    /// ウィンドウの破棄・最小化・最小化の解除を見張る。登録済みならエラーが返るだけで害はない。
    func watch(_ window: AXWindow) {
        guard let observer = observers[window.pid] else { return }
        for name in [kAXUIElementDestroyedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification] {
            AXObserverAddNotification(observer, window.element, name as CFString, refcon)
        }
    }

    private var refcon: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    private func detach(pid: pid_t) {
        attempts[pid] = nil
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }

    /// 起動直後のアプリは Accessibility がまだ使えず cannotComplete になる。少し待って並べ直しを促し、
    /// そのとき attach をやり直す。使えないままのアプリで続けないよう、回数に上限を付ける。
    private func retry(pid: pid_t, after error: AXError) {
        guard error == .cannotComplete, attempts[pid, default: 0] < 3 else { return }
        attempts[pid, default: 0] += 1
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.onChange()
        }
    }
}
