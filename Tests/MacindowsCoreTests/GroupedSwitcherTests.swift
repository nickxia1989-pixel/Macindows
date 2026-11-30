import XCTest
import MacindowsCore

final class GroupedSwitcherTests: XCTestCase {
    private let screen = CGSize(width: 1512, height: 982)

    func testInitialSelectionLandsOnPreviousAppAndWindowWhileKeepingFixedColumns() {
        let counts = [3, 3, 2, 1]
        var state = GroupedSwitcherState(backwards: false)
        // 当前在 0 号应用第 0 窗，上一个在 2 号应用第 1 窗
        state.resolveInitial(groupCounts: counts, current: (0, 0), previous: (2, 1)) { _ in 0 }
        XCTAssertEqual(state.appIndex, 2)
        XCTAssertEqual(state.windowIndex, 1)
        XCTAssertNil(state.lockedAppIndex)
    }

    func testInitialBackwardsStepsLeftFromCurrentApp() {
        let counts = [2, 3, 1]
        var state = GroupedSwitcherState(backwards: true)
        state.resolveInitial(groupCounts: counts, current: (0, 0), previous: (1, 1)) { app in app == 2 ? 0 : 1 }
        XCTAssertEqual(state.appIndex, 2)
        XCTAssertEqual(state.windowIndex, 0)
    }

    func testQueuedTabsDuringEnumerationApplyAfterInitialResolution() {
        let counts = [2, 3, 2, 1]
        var state = GroupedSwitcherState(backwards: false)
        // 枚举完成前连按了 2 次额外 Tab
        state.stepApp(by: 1, groupCounts: [], preferredWindow: { _ in 0 })
        state.stepApp(by: 1, groupCounts: [], preferredWindow: { _ in 0 })
        state.resolveInitial(groupCounts: counts, current: (0, 0), previous: (1, 2)) { app in
            app == 3 ? 0 : 1
        }
        // 从 previous=1 向右跳 2 列 -> 3
        XCTAssertEqual(state.appIndex, 3)
        XCTAssertEqual(state.windowIndex, 0)
    }

    func testTwoStageDigitsSingleWindowPicksImmediatelyMultiWindowLocksThenPicks() {
        let counts = [3, 1, 2]
        var state = GroupedSwitcherState(backwards: false)
        state.resolveInitial(groupCounts: counts, current: (0, 0), previous: (2, 0)) { _ in 0 }

        // 按 2：单窗应用一步直达
        XCTAssertEqual(state.handleDigit(2, groupCounts: counts, preferredWindow: { _ in 0 }),
                       .pick(appIndex: 1, windowIndex: 0))
        XCTAssertNil(state.lockedAppIndex)

        // 按 1：多窗应用进入第 2 阶段锁定
        XCTAssertEqual(state.handleDigit(1, groupCounts: counts, preferredWindow: { _ in 1 }),
                       .lock(appIndex: 0))
        XCTAssertEqual(state.lockedAppIndex, 0)
        XCTAssertEqual(state.appIndex, 0)
        XCTAssertEqual(state.windowIndex, 1)

        // 第 2 阶段按超范围数字 8：忽略并保持锁定
        XCTAssertEqual(state.handleDigit(8, groupCounts: counts, preferredWindow: { _ in 0 }), .ignored)
        XCTAssertEqual(state.lockedAppIndex, 0)

        // 第 2 阶段按 3：直达第 0 列第 2 扇窗口并解除锁定
        XCTAssertEqual(state.handleDigit(3, groupCounts: counts, preferredWindow: { _ in 0 }),
                       .pick(appIndex: 0, windowIndex: 2))
        XCTAssertNil(state.lockedAppIndex)
    }

    func testDigitsLimitedStrictlyToOneThroughNine() {
        let counts = Array(repeating: 1, count: 12)
        var state = GroupedSwitcherState(backwards: false)
        state.resolveInitial(groupCounts: counts, current: (0, 0), previous: (1, 0)) { _ in 0 }

        XCTAssertEqual(state.handleDigit(0, groupCounts: counts, preferredWindow: { _ in 0 }), .ignored)
        XCTAssertEqual(state.handleDigit(10, groupCounts: counts, preferredWindow: { _ in 0 }), .ignored)
        XCTAssertEqual(state.handleDigit(9, groupCounts: counts, preferredWindow: { _ in 0 }),
                       .pick(appIndex: 8, windowIndex: 0))
    }

    func testEscapeUnlocksStageTwoFirstThenRequestsDismiss() {
        let counts = [3, 2]
        var state = GroupedSwitcherState(backwards: false)
        state.resolveInitial(groupCounts: counts, current: (0, 0), previous: (1, 0)) { _ in 0 }

        XCTAssertFalse(state.handleEscape())
        _ = state.handleDigit(1, groupCounts: counts, preferredWindow: { _ in 0 })
        XCTAssertEqual(state.lockedAppIndex, 0)
        XCTAssertTrue(state.handleEscape())
        XCTAssertNil(state.lockedAppIndex)
        XCTAssertFalse(state.handleEscape())
    }

    func testSteppingAppClearsStageTwoLockAndSelectsPreferredWindow() {
        let counts = [3, 3, 2]
        var state = GroupedSwitcherState(backwards: false)
        state.resolveInitial(groupCounts: counts, current: (0, 0), previous: (1, 0)) { _ in 0 }

        _ = state.handleDigit(1, groupCounts: counts, preferredWindow: { _ in 0 })
        XCTAssertEqual(state.lockedAppIndex, 0)

        state.stepApp(by: 1, groupCounts: counts, preferredWindow: { app in app == 1 ? 2 : 0 })
        XCTAssertNil(state.lockedAppIndex)
        XCTAssertEqual(state.appIndex, 1)
        XCTAssertEqual(state.windowIndex, 2)

        state.stepWindow(by: 1, groupCounts: counts)
        XCTAssertEqual(state.windowIndex, 0)
        state.stepWindow(by: -1, groupCounts: counts)
        XCTAssertEqual(state.windowIndex, 2)
    }

    func testClampUnlocksWhenLockedAppShrinksToOneWindow() {
        var state = GroupedSwitcherState(backwards: false)
        state.resolveInitial(groupCounts: [2, 2], current: (0, 0), previous: (1, 0)) { _ in 0 }
        _ = state.handleDigit(1, groupCounts: [2, 2], preferredWindow: { _ in 0 })
        XCTAssertEqual(state.lockedAppIndex, 0)

        state.clamp(groupCounts: [1, 2])
        XCTAssertNil(state.lockedAppIndex)
        XCTAssertEqual(state.appIndex, 0)
        XCTAssertEqual(state.windowIndex, 0)
    }

    func testLayoutCentersFewColumnsAndEnablesScrollForManyColumns() {
        let few = GroupedSwitcherLayout(groupCounts: [3, 2, 1, 1], screenSize: screen)
        XCTAssertFalse(few.needsHorizontalScroll)
        XCTAssertEqual(few.columns.count, 4)
        XCTAssertEqual(few.shotHeight, GroupedSwitcherLayout.defaultShotHeight)
        // 居中对称：首列左边距与末列右边距近似相等
        let leftGap = few.columns.first!.frame.minX
        let rightGap = few.contentSize.width - few.columns.last!.frame.maxX
        XCTAssertEqual(leftGap, rightGap, accuracy: 2)

        let many = GroupedSwitcherLayout(groupCounts: Array(repeating: 2, count: 12), screenSize: screen)
        XCTAssertTrue(many.needsHorizontalScroll)
        XCTAssertGreaterThan(many.contentSize.width, many.railViewport.width)
        XCTAssertNotNil(many.targetScrollX(forColumn: 11, currentScrollX: 0))
    }

    func testLayoutCompactsVerticallyForTallColumnsWithoutClipping() {
        let tall = GroupedSwitcherLayout(groupCounts: [8, 2, 1], screenSize: CGSize(width: 1440, height: 860))
        XCTAssertLessThan(tall.shotHeight, GroupedSwitcherLayout.defaultShotHeight)
        XCTAssertGreaterThanOrEqual(tall.shotHeight, GroupedSwitcherLayout.minShotHeight)
        XCTAssertEqual(tall.columns[0].windowFrames.count, 8)
    }
}
