import AppKit

/// 窗口号不可用时，仍可用辅助功能元素识别同一扇窗口。
enum SwitcherWindowKey: Hashable {
    case application(pid_t)
    case numbered(pid_t, CGWindowID)
    case element(AXUIElement)

    init(pid: pid_t, element: AXUIElement, id: CGWindowID?) {
        self = id.map { .numbered(pid, $0) } ?? .element(element)
    }
}

/// 只订阅前台应用的焦点变化。向应用读取焦点和安装 AX 通知都在后台，使用记录仅存在内存里。
final class WindowFocusHistory {
    var onFocus: ((SwitcherWindowKey) -> Void)?
    private let queue = DispatchQueue(label: "macindows.switcher-focus", qos: .userInitiated)
    private var activation: NSObjectProtocol?
    private var observer: AXObserver?
    private var generation = 0
    private var app: NSRunningApplication?
    private var pid: pid_t?
    private var recent: [SwitcherWindowKey] = []

    func start() {
        guard activation == nil else { return }
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                     object: nil, queue: .main) { [weak self] note in
            self?.follow(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        }
        follow(NSWorkspace.shared.frontmostApplication)
    }

    func stop() {
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        follow(nil)
        recent.removeAll()
    }

    private func follow(_ app: NSRunningApplication?) {
        generation += 1
        let current = generation
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        observer = nil
        self.app = nil
        pid = nil
        guard let app, app.activationPolicy == .regular else { return }
        let pid = app.processIdentifier
        self.app = app
        self.pid = pid
        // 关掉最后一扇窗口后，应用卡片沿用这次激活的顺序。
        note(.application(pid))
        queue.async { [weak self] in
            guard let self else { return }
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, 0.3)
            let callback: AXObserverCallback = { _, element, _, context in
                guard let context else { return }
                Unmanaged<WindowFocusHistory>.fromOpaque(context).takeUnretainedValue().focusChanged(element)
            }
            var created: AXObserver?
            var subscribed: AXObserver?
            if AXObserverCreate(pid, callback, &created) == .success, let created,
               AXObserverAddNotification(created, application, kAXFocusedWindowChangedNotification as CFString,
                                         Unmanaged.passUnretained(self).toOpaque()) == .success {
                subscribed = created
            }
            let subscription = subscribed
            let key = self.focusedKey(in: application, of: app)
            DispatchQueue.main.async {
                guard self.generation == current else { return }
                if let key { self.note(key) }
                self.observer = subscription
                if let subscription { CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(subscription), .commonModes) }
            }
        }
    }

    private func focusChanged(_ element: AXUIElement) {
        guard let app, let pid, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        let current = generation
        queue.async { [weak self] in
            guard let self else { return }
            let role = element.string(kAXRoleAttribute)
            // 依附于父窗口的表（AXSheet）弹出时焦点短暂落在表上，直接忽略，避免记入历史或触发弹窗截图。
            if role == kAXSheetRole { return }
            let key: SwitcherWindowKey?
            if role == kAXWindowRole {
                // 模态弹窗（NSAlert 等）和浮层面板虽然 role 也是 AXWindow，但不是可切换的常规窗口，直接忽略。
                key = self.listableKey(for: element, of: app)
            } else {
                key = self.focusedKey(in: AXUIElementCreateApplication(pid), of: app)
            }
            guard let key else { return }
            DispatchQueue.main.async {
                if self.generation == current { self.note(key) }
            }
        }
    }

    private func focusedKey(in application: AXUIElement, of app: NSRunningApplication) -> SwitcherWindowKey? {
        if let window = application.element(kAXFocusedWindowAttribute),
           let key = listableKey(for: window, of: app) {
            return key
        }
        // 焦点落在模态弹窗或表（AXSheet）上时，回退记录背后的常规主窗口，不把弹窗记入历史也不触碰弹窗。
        if let main = application.element(kAXMainWindowAttribute),
           let key = listableKey(for: main, of: app) {
            return key
        }
        return nil
    }

    private func listableKey(for window: AXUIElement, of app: NSRunningApplication) -> SwitcherWindowKey? {
        guard window.bool(kAXMinimizedAttribute) != true else { return nil }
        let id = PrivateAPI.windowID(of: window)
        guard WindowIndex.isListable(window, of: app, id: id) else { return nil }
        return SwitcherWindowKey(pid: app.processIdentifier, element: window, id: id)
    }

    func note(_ key: SwitcherWindowKey) {
        guard recent.first != key else { return }
        recent.removeAll { $0 == key }
        recent.insert(key, at: 0)
        onFocus?(key)
        // 长时间开着切换器却没有再次呼出时，也不会一直保留已关闭窗口的引用。
        if recent.count > 4096 { recent.removeLast() }
    }

    var ranks: [SwitcherWindowKey: Int] {
        var ranks: [SwitcherWindowKey: Int] = [:]
        for (rank, key) in recent.enumerated() {
            if ranks[key] == nil { ranks[key] = rank }
            if case .numbered(let pid, _) = key, ranks[.application(pid)] == nil {
                ranks[.application(pid)] = rank
            }
        }
        return ranks
    }
}
