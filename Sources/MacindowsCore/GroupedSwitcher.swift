import CoreGraphics

/// ⌘Tab 窗口切换器的展示方案。
public enum SwitcherStyle: String, Equatable, CaseIterable {
    /// 现有方案：所有窗口按最近使用顺序平铺。
    case recentGrid = "recentGrid"
    /// 新方案：窗口按应用分列组织，全屏浅磨砂展示，支持两段数字直达。
    case byApp = "byApp"
}

/// 按应用分组模式下的两段选择与导航状态。
public struct GroupedSwitcherState: Equatable {
    public enum DigitOutcome: Equatable {
        case pick(appIndex: Int, windowIndex: Int)
        case lock(appIndex: Int)
        case ignored
    }

    public private(set) var appIndex: Int
    public private(set) var windowIndex: Int
    /// 非 nil 表示已通过第一段数字锁定到某多窗应用，等待第二段数字选择窗口。
    public private(set) var lockedAppIndex: Int?
    /// 面板尚未就绪（枚举期间）收到的额外步进次数，列表确定后应用。
    private var queuedAppSteps: Int = 0
    private var queuedWindowSteps: Int = 0
    private let initialBackwards: Bool
    private var initialized = false

    public init(backwards: Bool) {
        self.appIndex = 0
        self.windowIndex = 0
        self.lockedAppIndex = nil
        self.initialBackwards = backwards
    }

    /// 面板就绪后根据各列窗口数量、当前所在位置与上一个活跃窗口确定初始焦点，并消化枚举期间的按键。
    public mutating func resolveInitial(
        groupCounts: [Int],
        current: (appIndex: Int, windowIndex: Int)?,
        previous: (appIndex: Int, windowIndex: Int)?,
        preferredWindow: (Int) -> Int
    ) {
        guard !groupCounts.isEmpty else {
            appIndex = 0
            windowIndex = 0
            lockedAppIndex = nil
            initialized = true
            return
        }
        if initialBackwards {
            if let current {
                appIndex = (current.appIndex - 1 + groupCounts.count) % groupCounts.count
                windowIndex = clampWindow(preferredWindow(appIndex), in: groupCounts[appIndex])
            } else {
                appIndex = groupCounts.count - 1
                windowIndex = clampWindow(preferredWindow(appIndex), in: groupCounts[appIndex])
            }
        } else if let previous,
                  groupCounts.indices.contains(previous.appIndex),
                  previous.windowIndex < groupCounts[previous.appIndex] {
            appIndex = previous.appIndex
            windowIndex = previous.windowIndex
        } else if let current {
            if groupCounts.count > 1 {
                appIndex = (current.appIndex + 1) % groupCounts.count
                windowIndex = clampWindow(preferredWindow(appIndex), in: groupCounts[appIndex])
            } else {
                appIndex = current.appIndex
                windowIndex = groupCounts[current.appIndex] > 1
                    ? (current.windowIndex + 1) % groupCounts[current.appIndex]
                    : current.windowIndex
            }
        } else {
            appIndex = 0
            windowIndex = clampWindow(preferredWindow(0), in: groupCounts[0])
        }

        initialized = true
        let extraApps = queuedAppSteps
        let extraWindows = queuedWindowSteps
        queuedAppSteps = 0
        queuedWindowSteps = 0

        if extraApps != 0 {
            stepApp(by: extraApps, groupCounts: groupCounts, preferredWindow: preferredWindow)
        }
        if extraWindows != 0 {
            stepWindow(by: extraWindows, groupCounts: groupCounts)
        }
    }

    public mutating func stepApp(by delta: Int, groupCounts: [Int], preferredWindow: (Int) -> Int) {
        guard initialized else {
            queuedAppSteps += delta
            return
        }
        guard !groupCounts.isEmpty else { return }
        lockedAppIndex = nil
        appIndex = ((appIndex + delta) % groupCounts.count + groupCounts.count) % groupCounts.count
        windowIndex = clampWindow(preferredWindow(appIndex), in: groupCounts[appIndex])
    }

    public mutating func stepWindow(by delta: Int, groupCounts: [Int]) {
        guard initialized else {
            queuedWindowSteps += delta
            return
        }
        guard groupCounts.indices.contains(appIndex) else { return }
        let count = groupCounts[appIndex]
        guard count > 1 else {
            windowIndex = 0
            return
        }
        windowIndex = ((windowIndex + delta) % count + count) % count
    }

    public mutating func select(appIndex newApp: Int, windowIndex newWindow: Int, groupCounts: [Int], lock: Bool = false) {
        guard groupCounts.indices.contains(newApp) else { return }
        appIndex = newApp
        windowIndex = clampWindow(newWindow, in: groupCounts[newApp])
        lockedAppIndex = lock && groupCounts[newApp] > 1 ? newApp : nil
    }

    /// 两段数字（仅 1–9）：第 1 段定位应用（单窗应用一步直达、多窗应用锁定该列）；第 2 段直达该列对应窗口。
    public mutating func handleDigit(
        _ digit: Int,
        groupCounts: [Int],
        preferredWindow: (Int) -> Int
    ) -> DigitOutcome {
        guard initialized, (1...9).contains(digit) else { return .ignored }
        let idx = digit - 1
        if let locked = lockedAppIndex {
            guard groupCounts.indices.contains(locked), idx < groupCounts[locked] else {
                return .ignored
            }
            appIndex = locked
            windowIndex = idx
            lockedAppIndex = nil
            return .pick(appIndex: locked, windowIndex: idx)
        }
        guard idx < min(9, groupCounts.count) else { return .ignored }
        let winCount = groupCounts[idx]
        guard winCount > 0 else { return .ignored }
        appIndex = idx
        if winCount == 1 {
            windowIndex = 0
            return .pick(appIndex: idx, windowIndex: 0)
        }
        windowIndex = clampWindow(preferredWindow(idx), in: winCount)
        lockedAppIndex = idx
        return .lock(appIndex: idx)
    }

    /// Esc：若处于第 2 阶段锁定态则退回第 1 阶段全览（返回 true）；否则交给调用方关闭面板（返回 false）。
    public mutating func handleEscape() -> Bool {
        guard lockedAppIndex != nil else { return false }
        lockedAppIndex = nil
        return true
    }

    /// 关闭窗口或退出应用导致分组结构变更后，维持合理焦点。
    public mutating func clamp(groupCounts: [Int]) {
        guard !groupCounts.isEmpty else {
            appIndex = 0
            windowIndex = 0
            lockedAppIndex = nil
            return
        }
        appIndex = min(max(0, appIndex), groupCounts.count - 1)
        windowIndex = clampWindow(windowIndex, in: groupCounts[appIndex])
        if let locked = lockedAppIndex {
            if locked >= groupCounts.count || groupCounts[locked] <= 1 {
                lockedAppIndex = nil
            } else {
                appIndex = locked
            }
        }
    }

    private func clampWindow(_ idx: Int, in count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(0, idx), count - 1)
    }
}

/// 全屏浅磨砂「按应用分组」列阵的几何排布计算。坐标原点在内容区左上角。
public struct GroupedSwitcherLayout: Equatable {
    public static let columnWidth: CGFloat = 212
    public static let columnPaddingX: CGFloat = 12
    public static let columnPaddingTop: CGFloat = 14
    public static let columnPaddingBottom: CGFloat = 16
    public static let columnGap: CGFloat = 14
    public static let iconSide: CGFloat = 54
    public static let headerBottomGap: CGFloat = 18
    public static let windowGap: CGFloat = 14
    public static let captionHeight: CGFloat = 22
    public static let titleBarHeight: CGFloat = 46
    public static let titleToRailGap: CGFloat = 14
    public static let edgeInset: CGFloat = 48
    public static let defaultShotHeight: CGFloat = 118
    public static let minShotHeight: CGFloat = 68

    public struct Column: Equatable {
        public let frame: CGRect
        public let iconFrame: CGRect
        public let numberCenterY: CGFloat
        public let windowFrames: [CGRect]
        public let shotFrames: [CGRect]
    }

    public let screenSize: CGSize
    public let titleFrame: CGRect
    public let railViewport: CGRect
    public let contentSize: CGSize
    public let shotHeight: CGFloat
    public let columns: [Column]
    public let needsHorizontalScroll: Bool

    public init(groupCounts: [Int], screenSize: CGSize) {
        self.screenSize = screenSize
        guard !groupCounts.isEmpty, screenSize.width > 0, screenSize.height > 0 else {
            titleFrame = .zero
            railViewport = .zero
            contentSize = .zero
            shotHeight = Self.defaultShotHeight
            columns = []
            needsHorizontalScroll = false
            return
        }

        let maxRows = max(1, groupCounts.max() ?? 1)
        let headerBlock = Self.columnPaddingTop + Self.iconSide + Self.headerBottomGap
        let maxAvailableHeight = max(240, screenSize.height - 96)
        let maxRailHeight = max(180, maxAvailableHeight - Self.titleBarHeight - Self.titleToRailGap)

        // 常规 1–4 扇窗保持 188×118 黄金比例；单个应用开极多窗时平滑压缩单张高度，尽量一屏纵向看全。
        let fixedPerColumn = headerBlock + Self.columnPaddingBottom
        let gapTotal = CGFloat(max(0, maxRows - 1)) * Self.windowGap
        let captionsTotal = CGFloat(maxRows) * Self.captionHeight
        let fitHeight = floor((maxRailHeight - fixedPerColumn - gapTotal - captionsTotal) / CGFloat(maxRows))
        let resolvedShotHeight = min(Self.defaultShotHeight, max(Self.minShotHeight, fitHeight))
        self.shotHeight = resolvedShotHeight

        let shotWidth = Self.columnWidth - 2 * Self.columnPaddingX
        let itemHeight = resolvedShotHeight + Self.captionHeight
        let tallestColumnHeight = fixedPerColumn + CGFloat(maxRows) * itemHeight + gapTotal

        let rawContentWidth = CGFloat(groupCounts.count) * Self.columnWidth
            + CGFloat(max(0, groupCounts.count - 1)) * Self.columnGap
        let horizontalPadding: CGFloat = 24
        let totalContentWidth = rawContentWidth + 2 * horizontalPadding
        let viewportWidth = max(Self.columnWidth, screenSize.width - 2 * Self.edgeInset)
        let scrollable = totalContentWidth > viewportWidth
        self.needsHorizontalScroll = scrollable

        let railHeight = min(maxRailHeight, tallestColumnHeight + 8)
        let totalBlockHeight = Self.titleBarHeight + Self.titleToRailGap + railHeight
        let blockTop = max(36, floor((screenSize.height - totalBlockHeight) / 2))

        self.titleFrame = CGRect(
            x: Self.edgeInset,
            y: blockTop,
            width: max(120, screenSize.width - 2 * Self.edgeInset),
            height: Self.titleBarHeight
        )
        self.railViewport = CGRect(
            x: Self.edgeInset,
            y: blockTop + Self.titleBarHeight + Self.titleToRailGap,
            width: viewportWidth,
            height: railHeight
        )

        let startX: CGFloat = scrollable
            ? horizontalPadding
            : floor((viewportWidth - rawContentWidth) / 2)
        self.contentSize = CGSize(
            width: scrollable ? totalContentWidth : viewportWidth,
            height: max(railHeight, tallestColumnHeight + 8)
        )

        var builtColumns: [Column] = []
        for (colIdx, count) in groupCounts.enumerated() {
            let colX = startX + CGFloat(colIdx) * (Self.columnWidth + Self.columnGap)
            let rows = max(1, count)
            let colHeight = fixedPerColumn + CGFloat(rows) * itemHeight + CGFloat(max(0, rows - 1)) * Self.windowGap
            let colFrame = CGRect(x: colX, y: 4, width: Self.columnWidth, height: colHeight)
            let iconX = round((Self.columnWidth - Self.iconSide) / 2)
            let iconFrame = CGRect(x: iconX, y: Self.columnPaddingTop, width: Self.iconSide, height: Self.iconSide)

            var windowFrames: [CGRect] = []
            var shotFrames: [CGRect] = []
            for row in 0..<count {
                let y = headerBlock + CGFloat(row) * (itemHeight + Self.windowGap)
                let wFrame = CGRect(x: Self.columnPaddingX, y: y, width: shotWidth, height: itemHeight)
                let sFrame = CGRect(x: 0, y: 0, width: shotWidth, height: resolvedShotHeight)
                windowFrames.append(wFrame)
                shotFrames.append(sFrame)
            }
            builtColumns.append(Column(
                frame: colFrame,
                iconFrame: iconFrame,
                numberCenterY: iconFrame.midY,
                windowFrames: windowFrames,
                shotFrames: shotFrames
            ))
        }
        self.columns = builtColumns
    }

    /// 计算让指定列舒适落入可视区域内的目标横向滚动位置；不需要滚动时返回 nil。
    public func targetScrollX(forColumn index: Int, currentScrollX: CGFloat) -> CGFloat? {
        guard needsHorizontalScroll, columns.indices.contains(index) else { return nil }
        let col = columns[index].frame
        let maxScroll = max(0, contentSize.width - railViewport.width)
        let margin: CGFloat = 84
        let visibleLeft = currentScrollX + margin
        let visibleRight = currentScrollX + railViewport.width - margin
        if col.minX >= visibleLeft && col.maxX <= visibleRight {
            return nil
        }
        let centered = col.midX - railViewport.width / 2
        return min(maxScroll, max(0, round(centered)))
    }
}
