import AppKit
import MacindowsCore

/// 一个手势对应一次窗口快照。按住时列表冻结，提前松手则在枚举完成后直接切换。
final class WindowSwitcher {
    private final class Session {
        let gesture: Int
        let style: SwitcherStyle
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        var cycle: WindowCycle
        var groupedState: GroupedSwitcherState
        var entries: [SwitcherEntry] = []
        var groups: [SwitcherAppGroup] = []
        var preferredWindowByPID: [pid_t: SwitcherWindowKey] = [:]
        var currentKey: SwitcherWindowKey?
        var visiblePage: Range<Int> = 0..<0
        var appBadges: [String: String] = [:]
        var appOrder: [String: Int] = [:]
        var pendingApps: [pid_t: NSRunningApplication] = [:]
        var deadlineTimer: Timer?
        var ready = false
        var hasCurrent = false
        var released = false

        var selected: Int? {
            cycle.index(count: entries.count, hasCurrent: hasCurrent)
        }

        var groupCounts: [Int] {
            groups.map(\.entries.count)
        }

        init(_ gesture: Int, style: SwitcherStyle, backwards: Bool, initialOrder: [String: Int]) {
            self.gesture = gesture
            self.style = style
            self.cycle = WindowCycle(backwards: backwards)
            self.groupedState = GroupedSwitcherState(backwards: backwards)
            self.appOrder = initialOrder
        }

        func preferredWindowIndex(forApp index: Int) -> Int {
            guard groups.indices.contains(index) else { return 0 }
            let group = groups[index]
            if let key = preferredWindowByPID[group.app.processIdentifier],
               let match = group.entries.firstIndex(where: { $0.key == key }) {
                return match
            }
            if let main = group.entries.firstIndex(where: { $0.window?.isMain == true }) {
                return main
            }
            return 0
        }
    }

    var onBegin: (() -> Void)?
    var readApplicationDockInfo: (() -> (badges: [String: String], order: [String: Int]))?
    var cachedApplicationOrder: (() -> [String: Int])?
    /// 切换器尚未记录最后关闭画面时，向程序坞无窗口预览模块借图（例如飞书、备忘录等保留窗口）。
    var fallbackWindowlessPreview: ((NSRunningApplication) -> NSImage?)?

    var style: SwitcherStyle = .recentGrid {
        didSet {
            guard style != oldValue else { return }
            dismiss(animated: false)
        }
    }

    private let previewCache: SharedPreviewCache
    private let history = WindowFocusHistory()
    private var shortcut: SwitcherShortcut?
    private var panel: SwitcherPanel?
    private var groupedPanel: GroupedSwitcherPanel?
    private var session: Session?
    /// 刚刚由本切换器触发的目标进程，短时间内允许前台进程从旧值过渡到它而不误取消下一次连按。
    private var lastPickedPID: pid_t?
    private var lastPickedUntil: TimeInterval = 0
    private let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "macindows.switcher-windows"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 4
        return queue
    }()

    init(previewCache: SharedPreviewCache = SharedPreviewCache()) {
        self.previewCache = previewCache
    }

    var isRunning: Bool { shortcut != nil }

    func lastClosedPreview(for app: NSRunningApplication) -> NSImage? {
        panel?.lastClosedPreview(for: app)
    }

    /// 程序坞悬停点击切换窗口时也记入最近使用顺序，保持两边排序一致。
    func noteFocused(app: NSRunningApplication, window: AppWindow) {
        guard shortcut != nil else { return }
        history.note(SwitcherWindowKey(pid: app.processIdentifier, element: window.element, id: window.id))
    }

    func start() {
        guard shortcut == nil else { return }
        let input = SwitcherShortcut()
        input.onAction = { [weak self, weak input] gesture, action in
            guard let self, let input, self.shortcut === input else { return }
            self.handle(gesture, action)
        }
        guard input.start() else { log("window switcher: could not install keyboard shortcut"); return }
        shortcut = input

        let panel = SwitcherPanel(previewCache: previewCache)
        panel.onPick = { [weak self] in self?.pick($0) }
        panel.onClose = { [weak self] in self?.closeEntry(at: $0) }
        panel.onTurnPage = { [weak self] delta in self?.turnPage(by: delta) }
        panel.onPageChange = { [weak self] range in
            guard let self, let session = self.session, session.style == .recentGrid else { return }
            session.visiblePage = range
            self.shortcut?.panelDidShow(for: session.gesture, shortcutCount: min(9, range.count))
        }
        self.panel = panel

        let groupedPanel = GroupedSwitcherPanel(previews: panel.previews)
        groupedPanel.onPickApp = { [weak self] appIndex in self?.pickOrLockGroupedApp(at: appIndex) }
        groupedPanel.onPickWindow = { [weak self] appIndex, winIndex in self?.pickGrouped(appIndex: appIndex, windowIndex: winIndex) }
        groupedPanel.onCloseWindow = { [weak self] appIndex, winIndex in self?.closeGroupedEntry(appIndex: appIndex, windowIndex: winIndex) }
        groupedPanel.onDismissRequest = { [weak self] in self?.dismiss() }
        groupedPanel.onVisibleShortcutCount = { [weak self] count in
            guard let self, let session = self.session, session.style == .byApp else { return }
            self.shortcut?.panelDidShow(for: session.gesture, shortcutCount: count)
        }
        self.groupedPanel = groupedPanel

        history.onFocus = { [weak panel] key in panel?.focusPreview(key) }
        history.start()
    }

    func stop() {
        dismiss(animated: false)
        panel?.stopPreviews()
        history.onFocus = nil
        history.stop()
        shortcut?.stop()
        shortcut = nil
        panel = nil
        groupedPanel = nil
    }

    func checkShortcut() { shortcut?.reviveIfNeeded() }

    func mouseDown(at point: CGPoint) {
        guard session != nil else { return }
        let location = CGPoint(x: point.x, y: primaryScreenHeight - point.y)
        if let panel, panel.isVisible, !panel.ignoresMouseEvents, panel.cardFrame.contains(location) { return }
        if let groupedPanel, groupedPanel.isVisible, !groupedPanel.ignoresMouseEvents, groupedPanel.frame.contains(location) { return }
        dismiss()
    }

    private func handle(_ gesture: Int, _ action: SwitcherShortcut.Action) {
        switch action {
        case .step(let backwards):
            if let session, session.gesture == gesture {
                switch session.style {
                case .recentGrid:
                    session.cycle.step(backwards: backwards)
                case .byApp:
                    session.groupedState.stepApp(
                        by: backwards ? -1 : 1,
                        groupCounts: session.groupCounts,
                        preferredWindow: { session.preferredWindowIndex(forApp: $0) }
                    )
                }
                update(session)
            } else {
                dismiss()
                let initialOrder = cachedApplicationOrder?() ?? [:]
                let session = Session(gesture, style: style, backwards: backwards, initialOrder: initialOrder)
                self.session = session
                onBegin?()
                load(session)
            }
        case .grave(let shift):
            guard let session, session.gesture == gesture else { return }
            switch session.style {
            case .recentGrid:
                session.cycle.step(backwards: !shift)
            case .byApp:
                session.groupedState.stepWindow(by: shift ? -1 : 1, groupCounts: session.groupCounts)
            }
            update(session)
        case .move(let direction):
            guard let session, session.gesture == gesture, session.ready else { return }
            switch session.style {
            case .recentGrid:
                guard let current = session.selected,
                      let next = panel?.neighbor(from: current, direction: direction) else { return }
                session.cycle.setIndex(next, hasCurrent: session.hasCurrent)
            case .byApp:
                switch direction {
                case .left:
                    session.groupedState.stepApp(by: -1, groupCounts: session.groupCounts,
                                                 preferredWindow: { session.preferredWindowIndex(forApp: $0) })
                case .right:
                    session.groupedState.stepApp(by: 1, groupCounts: session.groupCounts,
                                                 preferredWindow: { session.preferredWindowIndex(forApp: $0) })
                case .up:
                    session.groupedState.stepWindow(by: -1, groupCounts: session.groupCounts)
                case .down:
                    session.groupedState.stepWindow(by: 1, groupCounts: session.groupCounts)
                }
            }
            update(session)
        case .closeSelected:
            guard let session, session.gesture == gesture, session.ready else { return }
            switch session.style {
            case .recentGrid:
                if let index = session.selected { closeEntry(at: index) }
            case .byApp:
                closeGroupedEntry(appIndex: session.groupedState.appIndex, windowIndex: session.groupedState.windowIndex)
            }
        case .minimizeSelected:
            guard let session, session.gesture == gesture, session.ready else { return }
            switch session.style {
            case .recentGrid:
                if let index = session.selected { minimizeEntry(at: index) }
            case .byApp:
                minimizeGroupedEntry(appIndex: session.groupedState.appIndex, windowIndex: session.groupedState.windowIndex)
            }
        case .hideSelected:
            guard let session, session.gesture == gesture, session.ready else { return }
            switch session.style {
            case .recentGrid:
                if let index = session.selected { hideEntry(at: index) }
            case .byApp:
                hideGroupedEntry(appIndex: session.groupedState.appIndex)
            }
        case .quitSelected:
            guard let session, session.gesture == gesture, session.ready else { return }
            switch session.style {
            case .recentGrid:
                if let index = session.selected { quitEntry(at: index) }
            case .byApp:
                quitGroupedEntry(appIndex: session.groupedState.appIndex)
            }
        case .commit:
            guard let session, session.gesture == gesture else { return }
            session.released = true
            update(session)
        case .escape:
            guard let session, session.gesture == gesture else { return }
            if session.style == .byApp, session.groupedState.handleEscape() {
                update(session)
            } else {
                dismiss()
            }
        case .cancel:
            if session?.gesture == gesture { dismiss() }
        case .selectShortcut(let offset):
            guard let session, session.gesture == gesture else { return }
            switch session.style {
            case .recentGrid:
                guard panel?.isVisible == true else { return }
                let target = session.visiblePage.lowerBound + offset
                guard session.visiblePage.contains(target), session.entries.indices.contains(target) else { return }
                pick(target)
            case .byApp:
                guard groupedPanel?.isVisible == true else { return }
                let outcome = session.groupedState.handleDigit(
                    offset + 1,
                    groupCounts: session.groupCounts,
                    preferredWindow: { session.preferredWindowIndex(forApp: $0) }
                )
                switch outcome {
                case .pick(let appIndex, let windowIndex):
                    pickGrouped(appIndex: appIndex, windowIndex: windowIndex)
                case .lock:
                    update(session)
                case .ignored:
                    break
                }
            }
        }
    }

    private func load(_ session: Session) {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }
        guard !apps.isEmpty else {
            session.ready = true
            update(session)
            return
        }
        for app in apps { session.pendingApps[app.processIdentifier] = app }

        // 个别应用卡顿时不让整个切换器无限干等：140ms 后先用已就绪的窗口弹出，未应答的作为应用兜底卡保留。
        let deadline = Timer(timeInterval: 0.14, repeats: false) { [weak self, weak session] _ in
            guard let self, let session, self.session === session, !session.ready else { return }
            self.finalize(session)
        }
        RunLoop.main.add(deadline, forMode: .common)
        session.deadlineTimer = deadline

        // 程序坞应答较晚时也能先显示窗口、松键切换。
        if let readApplicationDockInfo {
            workers.addOperation { [weak self, weak session] in
                let info = readApplicationDockInfo()
                DispatchQueue.main.async {
                    guard let self, let session, self.session === session else { return }
                    session.appBadges = info.badges
                    if !session.ready, !info.order.isEmpty {
                        session.appOrder = info.order
                    }
                    switch session.style {
                    case .recentGrid:
                        self.panel?.updateApplicationBadges(info.badges)
                    case .byApp:
                        self.groupedPanel?.updateApplicationBadges(info.badges)
                    }
                }
            }
        }
        // 整批枚举共用一份桌面布局与窗口列表快照，避免每个应用重复向窗口服务器查询。
        workers.addOperation { [weak self, weak session] in
            guard let self, session != nil else { return }
            let context = WindowIndex.SnapshotContext.capture()
            for app in apps {
                self.workers.addOperation { [weak self, weak session] in
                    guard session != nil else { return }
                    let snapshot = WindowIndex.snapshot(of: app, context: context)
                    DispatchQueue.main.async { [weak self, weak session] in
                        guard let self, let session, self.session === session, !session.ready else { return }
                        session.pendingApps.removeValue(forKey: app.processIdentifier)
                        if !app.isTerminated {
                            if let snapshot {
                                let lastPreview = self.panel?.preview(for: snapshot)
                                    ?? (snapshot.windows.isEmpty ? self.fallbackWindowlessPreview?(app) : nil)
                                if snapshot.windows.isEmpty {
                                    session.entries.append(SwitcherEntry(app: app, window: nil, lastPreview: lastPreview))
                                } else {
                                    session.entries += snapshot.windows.map { SwitcherEntry(app: app, window: $0) }
                                }
                            } else {
                                // 应用一时未应答时仍保留为兜底卡片，避免从 ⌘Tab 里消失。
                                let preview = self.panel?.lastClosedPreview(for: app) ?? self.fallbackWindowlessPreview?(app)
                                session.entries.append(SwitcherEntry(app: app, window: nil, lastPreview: preview, isFallback: true))
                            }
                        }
                        if session.pendingApps.isEmpty {
                            self.finalize(session)
                        }
                    }
                }
            }
        }
    }

    private func finalize(_ session: Session) {
        guard !session.ready else { return }
        session.deadlineTimer?.invalidate()
        session.deadlineTimer = nil
        for app in session.pendingApps.values where !app.isTerminated {
            let preview = panel?.lastClosedPreview(for: app) ?? fallbackWindowlessPreview?(app)
            session.entries.append(SwitcherEntry(app: app, window: nil, lastPreview: preview, isFallback: true))
        }
        session.pendingApps.removeAll()
        session.ready = true
        switch session.style {
        case .recentGrid:
            sortRecentGrid(session)
        case .byApp:
            organizeByApp(session)
        }
        update(session)
    }

    private func detectCurrentEntryIndex(in entries: [SwitcherEntry], frontPID: pid_t?) -> Int? {
        let candidates = entries.indices.filter {
            let entry = entries[$0]
            guard entry.app.processIdentifier == frontPID, !entry.app.isHidden, let window = entry.window else { return false }
            return !window.isMinimized && window.isOnCurrentSpace
        }
        var current = candidates.first { entries[$0].window?.isMain == true }
        if current == nil, let frontPID {
            // 有些应用不标记主窗口。可见层级仅用于辨认当前窗口，其他窗口保留自己的使用顺序。
            let visible = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            for info in visible where info[kCGWindowOwnerPID as String] as? pid_t == frontPID {
                if let id = info[kCGWindowNumber as String] as? CGWindowID,
                   let match = candidates.first(where: { entries[$0].window?.id == id }) {
                    current = match
                    break
                }
            }
        }
        if current == nil {
            current = entries.firstIndex { $0.app.processIdentifier == frontPID && $0.window == nil && !$0.app.isHidden }
        }
        return current
    }

    private func sortRecentGrid(_ session: Session) {
        let ranks = history.ranks
        session.entries.sort { a, b in
            let left = ranks[a.key] ?? .max, right = ranks[b.key] ?? .max
            if left != right { return left < right }
            // 未观察到焦点时，按应用启动时间、进程和窗口号给两种卡片一致且稳定的次序。
            let aLaunch = a.app.launchDate ?? .distantPast, bLaunch = b.app.launchDate ?? .distantPast
            if aLaunch != bLaunch { return aLaunch > bLaunch }
            if a.app.processIdentifier != b.app.processIdentifier { return a.app.processIdentifier > b.app.processIdentifier }
            if a.window?.id != b.window?.id { return (a.window?.id ?? 0) > (b.window?.id ?? 0) }
            return a.title < b.title
        }
        if let current = detectCurrentEntryIndex(in: session.entries, frontPID: session.frontPID) {
            let entry = session.entries.remove(at: current)
            history.note(entry.key)
            session.entries.insert(entry, at: 0)
            session.hasCurrent = true
        }
    }

    /// 按应用分组模式：列顺序固定（程序坞次序 → 启动时间升序 → 名称 → 进程号），列内窗口固定（窗口号升序）；
    /// 但呼出时默认选中「上一个使用的应用及其最近窗口」，确保轻按 ⌘Tab 依然能直接切回上一个应用。
    private func organizeByApp(_ session: Session) {
        let priorRanks = history.ranks
        let currentIndex = detectCurrentEntryIndex(in: session.entries, frontPID: session.frontPID)
        if let currentIndex {
            let entry = session.entries[currentIndex]
            session.currentKey = entry.key
            session.hasCurrent = true
            history.note(entry.key)
        }

        // 按 PID 分组，每组内部保持 WindowIndex.snapshot 给出的固定窗口顺序（窗口号递增）。
        var grouped: [pid_t: SwitcherAppGroup] = [:]
        for entry in session.entries {
            let pid = entry.app.processIdentifier
            if var existing = grouped[pid] {
                existing.entries.append(entry)
                grouped[pid] = existing
            } else {
                grouped[pid] = SwitcherAppGroup(app: entry.app, entries: [entry])
            }
        }

        let dockOrder = session.appOrder
        var groups = Array(grouped.values)
        for idx in groups.indices {
            groups[idx].entries.sort { a, b in
                let left = a.window?.id.map(Int.init) ?? Int.max
                let right = b.window?.id.map(Int.init) ?? Int.max
                if left != right { return left < right }
                return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
            }
        }
        groups.sort { a, b in
            let leftDock = a.appPath.flatMap { dockOrder[$0] } ?? .max
            let rightDock = b.appPath.flatMap { dockOrder[$0] } ?? .max
            if leftDock != rightDock { return leftDock < rightDock }
            let leftLaunch = a.app.launchDate ?? .distantFuture
            let rightLaunch = b.app.launchDate ?? .distantFuture
            if leftLaunch != rightLaunch { return leftLaunch < rightLaunch }
            let nameOrder = a.appName.localizedCaseInsensitiveCompare(b.appName)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return a.app.processIdentifier < b.app.processIdentifier
        }
        session.groups = groups

        // 记录每个应用最近活跃的窗口，以便用 Tab / 左右键进入该列时直接高亮它最近用过的那扇窗。
        var preferred: [pid_t: SwitcherWindowKey] = [:]
        for group in groups {
            if let best = group.entries.min(by: { (priorRanks[$0.key] ?? .max) < (priorRanks[$1.key] ?? .max) }),
               priorRanks[best.key] != nil {
                preferred[group.app.processIdentifier] = best.key
            }
        }
        session.preferredWindowByPID = preferred

        var currentLoc: (appIndex: Int, windowIndex: Int)?
        if let currentKey = session.currentKey {
            outer: for (aIdx, group) in groups.enumerated() {
                if let wIdx = group.entries.firstIndex(where: { $0.key == currentKey }) {
                    currentLoc = (aIdx, wIdx)
                    break outer
                }
            }
        }

        // 优先找「与当前应用不同的上一个最近使用应用及其窗口」；若只有一个应用在运行则退回同应用内另一扇窗。
        var previousOtherApp: (rank: Int, appIndex: Int, windowIndex: Int)?
        var previousAnyOther: (rank: Int, appIndex: Int, windowIndex: Int)?
        for (aIdx, group) in groups.enumerated() {
            for (wIdx, entry) in group.entries.enumerated() {
                if let currentKey = session.currentKey, entry.key == currentKey { continue }
                guard let rank = priorRanks[entry.key] else { continue }
                if previousAnyOther == nil || rank < previousAnyOther!.rank {
                    previousAnyOther = (rank, aIdx, wIdx)
                }
                if currentLoc?.appIndex != aIdx {
                    if previousOtherApp == nil || rank < previousOtherApp!.rank {
                        previousOtherApp = (rank, aIdx, wIdx)
                    }
                }
            }
        }
        let chosenPrev = previousOtherApp ?? previousAnyOther
        let previousLoc = chosenPrev.map { (appIndex: $0.appIndex, windowIndex: $0.windowIndex) }

        session.groupedState.resolveInitial(
            groupCounts: session.groupCounts,
            current: currentLoc,
            previous: previousLoc,
            preferredWindow: { session.preferredWindowIndex(forApp: $0) }
        )
    }

    private func update(_ session: Session) {
        guard session.ready else { return }
        let currentFront = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if currentFront != session.frontPID {
            let recentlyPicked = ProcessInfo.processInfo.systemUptime < lastPickedUntil
                && (currentFront == lastPickedPID || session.frontPID == lastPickedPID)
            if !recentlyPicked && !session.released {
                dismiss()
                return
            }
        }
        switch session.style {
        case .recentGrid:
            if session.released {
                if let index = session.selected { pick(index) } else { dismiss() }
            } else if let screen = session.screen {
                if let choice = session.selected {
                    panel?.present(entries: session.entries, selected: choice, on: screen, appBadges: session.appBadges)
                } else {
                    panel?.showEmpty(on: screen)
                }
            }
        case .byApp:
            if session.released {
                if session.groups.indices.contains(session.groupedState.appIndex),
                   session.groups[session.groupedState.appIndex].entries.indices.contains(session.groupedState.windowIndex) {
                    pickGrouped(appIndex: session.groupedState.appIndex, windowIndex: session.groupedState.windowIndex)
                } else {
                    dismiss()
                }
            } else if let screen = session.screen {
                if !session.groups.isEmpty {
                    groupedPanel?.present(
                        groups: session.groups,
                        state: session.groupedState,
                        currentKey: session.currentKey,
                        on: screen,
                        appBadges: session.appBadges
                    )
                } else {
                    groupedPanel?.showEmpty(on: screen)
                }
            }
        }
    }

    private func turnPage(by delta: Int) {
        guard let session, session.style == .recentGrid, session.ready, let selected = session.selected,
              let target = panel?.pageFirstIndex(offsetBy: delta, from: selected) else { return }
        session.cycle.setIndex(target, hasCurrent: session.hasCurrent)
        update(session)
    }

    // MARK: 最近平铺操作（保持原有逻辑不变）

    private func closeEntry(at index: Int) {
        guard let session, session.ready, session.entries.indices.contains(index) else { return }
        let entry = session.entries[index]
        guard let window = entry.window else { return }
        log("switcher close window \(window.id.map(String.init) ?? "-") of \(entry.appName)")
        WindowIndex.actions.async { [weak self] in
            WindowIndex.close(window, of: entry.app) {
                self?.dismiss()
            }
        }
        removeEntries(in: session, matching: { $0 == index }, anchor: index)
    }

    private func minimizeEntry(at index: Int) {
        guard let session, session.ready, session.entries.indices.contains(index) else { return }
        let entry = session.entries[index]
        guard let window = entry.window, !window.isMinimized, window.canMinimize else { return }
        log("switcher minimize window \(window.id.map(String.init) ?? "-") of \(entry.appName)")
        session.entries[index].window = window.with(minimized: true)
        WindowIndex.actions.async { WindowIndex.minimize(window) }
        panel?.invalidateLayout()
        update(session)
    }

    private func hideEntry(at index: Int) {
        guard let session, session.ready, session.entries.indices.contains(index) else { return }
        let entry = session.entries[index]
        guard !entry.app.isHidden else { return }
        log("switcher hide \(entry.appName)")
        WindowIndex.hide(entry.app)
        panel?.invalidateLayout()
        update(session)
    }

    private func quitEntry(at index: Int) {
        guard let session, session.ready, session.entries.indices.contains(index) else { return }
        let app = session.entries[index].app
        let pid = app.processIdentifier
        log("switcher quit \(session.entries[index].appName)")
        WindowIndex.quit(app)
        removeEntries(in: session, matching: { session.entries[$0].app.processIdentifier == pid }, anchor: index)
    }

    private func removeEntries(in session: Session, matching shouldRemove: (Int) -> Bool, anchor: Int) {
        let kept = session.entries.enumerated().filter { !shouldRemove($0.offset) }.map(\.element)
        session.entries = kept
        if kept.isEmpty {
            dismiss()
            return
        }
        let clamped = min(anchor, kept.count - 1)
        session.cycle.setIndex(clamped, hasCurrent: session.hasCurrent)
        panel?.invalidateLayout()
        update(session)
    }

    private func pick(_ index: Int) {
        guard let session, session.ready, session.entries.indices.contains(index) else { return }
        focus(session.entries[index])
    }

    // MARK: 按应用分组操作

    private func pickOrLockGroupedApp(at appIndex: Int) {
        guard let session, session.style == .byApp, session.ready,
              session.groups.indices.contains(appIndex) else { return }
        let group = session.groups[appIndex]
        if group.entries.count == 1 {
            pickGrouped(appIndex: appIndex, windowIndex: 0)
        } else {
            let preferred = session.preferredWindowIndex(forApp: appIndex)
            session.groupedState.select(appIndex: appIndex, windowIndex: preferred,
                                        groupCounts: session.groupCounts, lock: true)
            update(session)
        }
    }

    private func pickGrouped(appIndex: Int, windowIndex: Int) {
        guard let session, session.ready,
              session.groups.indices.contains(appIndex),
              session.groups[appIndex].entries.indices.contains(windowIndex) else { return }
        focus(session.groups[appIndex].entries[windowIndex])
    }

    private func closeGroupedEntry(appIndex: Int, windowIndex: Int) {
        guard let session, session.ready,
              session.groups.indices.contains(appIndex),
              session.groups[appIndex].entries.indices.contains(windowIndex) else { return }
        let entry = session.groups[appIndex].entries[windowIndex]
        guard let window = entry.window else { return }
        log("grouped switcher close window \(window.id.map(String.init) ?? "-") of \(entry.appName)")
        WindowIndex.actions.async { [weak self] in
            WindowIndex.close(window, of: entry.app) {
                self?.dismiss()
            }
        }
        session.groups[appIndex].entries.remove(at: windowIndex)
        if session.groups[appIndex].entries.isEmpty {
            session.groups.remove(at: appIndex)
        }
        if session.groups.isEmpty {
            dismiss()
            return
        }
        session.groupedState.clamp(groupCounts: session.groupCounts)
        groupedPanel?.invalidateLayout()
        update(session)
    }

    private func minimizeGroupedEntry(appIndex: Int, windowIndex: Int) {
        guard let session, session.ready,
              session.groups.indices.contains(appIndex),
              session.groups[appIndex].entries.indices.contains(windowIndex) else { return }
        let entry = session.groups[appIndex].entries[windowIndex]
        guard let window = entry.window, !window.isMinimized, window.canMinimize else { return }
        log("grouped switcher minimize window \(window.id.map(String.init) ?? "-") of \(entry.appName)")
        session.groups[appIndex].entries[windowIndex].window = window.with(minimized: true)
        WindowIndex.actions.async { WindowIndex.minimize(window) }
        groupedPanel?.invalidateLayout()
        update(session)
    }

    private func hideGroupedEntry(appIndex: Int) {
        guard let session, session.ready, session.groups.indices.contains(appIndex) else { return }
        let app = session.groups[appIndex].app
        guard !app.isHidden else { return }
        log("grouped switcher hide \(session.groups[appIndex].appName)")
        WindowIndex.hide(app)
        groupedPanel?.invalidateLayout()
        update(session)
    }

    private func quitGroupedEntry(appIndex: Int) {
        guard let session, session.ready, session.groups.indices.contains(appIndex) else { return }
        let app = session.groups[appIndex].app
        log("grouped switcher quit \(session.groups[appIndex].appName)")
        WindowIndex.quit(app)
        session.groups.remove(at: appIndex)
        if session.groups.isEmpty {
            dismiss()
            return
        }
        session.groupedState.clamp(groupCounts: session.groupCounts)
        groupedPanel?.invalidateLayout()
        update(session)
    }

    // MARK: 共用切窗与收起

    private func focus(_ entry: SwitcherEntry) {
        history.note(entry.key)
        lastPickedPID = entry.app.processIdentifier
        lastPickedUntil = ProcessInfo.processInfo.systemUptime + 0.45
        dismiss()
        WindowIndex.actions.async {
            guard !entry.app.isTerminated else { return }
            if let window = entry.window {
                // 提交前复核窗口是否已经关闭或改变了最小化状态。
                guard window.element.string(kAXRoleAttribute) == kAXWindowRole else { return }
                let minimized = window.element.bool(kAXMinimizedAttribute) ?? window.isMinimized
                WindowIndex.focus(window.with(minimized: minimized), of: entry.app)
            } else if let snapshot = WindowIndex.snapshot(of: entry.app) {
                // 按住 ⌘ 期间应用可能已经有了窗口，这时直接切过去。
                if let window = snapshot.windows.first(where: \.isMain) ?? snapshot.windows.first {
                    WindowIndex.focus(window, of: entry.app)
                } else {
                    WindowIndex.reopen(entry.app)
                }
            } else {
                WindowIndex.activate(entry.app)
            }
        }
    }

    private func dismiss(animated: Bool = true) {
        if let session {
            session.deadlineTimer?.invalidate()
            session.deadlineTimer = nil
            shortcut?.end(session.gesture)
        }
        session = nil
        workers.cancelAllOperations()
        panel?.dismiss(animated: animated)
        groupedPanel?.dismiss(animated: animated)
    }
}
