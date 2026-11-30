import XCTest
@testable import MacindowsCore

final class ClickPolicyTests: XCTestCase {
    private func state(running: Bool = true, front: Bool = false, hidden: Bool = false, windows: Int, minimized: Int = 0) -> AppWindowState {
        AppWindowState(isRunning: running, isFrontmost: front, isHidden: hidden, windowCount: windows, minimizedCount: minimized)
    }

    func testNotRunningIsLeftToTheDock() {
        XCTAssertEqual(dockClickAction(for: state(running: false, windows: 0)), .passThrough)
    }

    func testNoWindowsIsLeftToTheDock() {
        XCTAssertEqual(dockClickAction(for: state(front: true, windows: 0)), .passThrough)
    }

    func testSingleWindowFrontmostGetsMinimized() {
        XCTAssertEqual(dockClickAction(for: state(front: true, windows: 1)), .minimizeWindow)
        // 原生全屏窗口或不可最小化的对话框不截下点击
        let nonMinimizable = AppWindowState(isRunning: true, isFrontmost: true, isHidden: false,
                                            windowCount: 1, minimizedCount: 0, canMinimize: false)
        XCTAssertEqual(dockClickAction(for: nonMinimizable), .passThrough)
    }

    func testSingleWindowInBackgroundIsActivatedByTheDock() {
        XCTAssertEqual(dockClickAction(for: state(front: false, windows: 1)), .passThrough)
    }

    func testSingleMinimizedWindowIsRestored() {
        // 最小化之后这个 App 往往仍是「最前」的那个，再点一下要能放回来；它不在最前时也一样
        XCTAssertEqual(dockClickAction(for: state(front: true, windows: 1, minimized: 1)), .restoreWindow)
        XCTAssertEqual(dockClickAction(for: state(front: false, windows: 1, minimized: 1)), .restoreWindow)
    }

    func testHiddenAppIsShownByTheDock() {
        XCTAssertEqual(dockClickAction(for: state(front: false, hidden: true, windows: 1)), .passThrough)
        XCTAssertEqual(dockClickAction(for: state(front: false, hidden: true, windows: 1, minimized: 1)), .passThrough)
    }

    func testSingleWindowOnAnotherSpaceIsLeftToTheDock() {
        // 窗口在别的桌面上：程序坞会切过去。哪怕 App 算「最前」，也不能把看不见的窗口最小化掉
        let elsewhere = AppWindowState(isRunning: true, isFrontmost: true, isHidden: false, windowCount: 1, minimizedCount: 0, elsewhereCount: 1)
        XCTAssertEqual(dockClickAction(for: elsewhere), .passThrough)
        // 别的桌面上有窗口、这里也有：照样列出来挑
        let both = AppWindowState(isRunning: true, isFrontmost: true, isHidden: false, windowCount: 2, minimizedCount: 0, elsewhereCount: 1)
        XCTAssertEqual(dockClickAction(for: both), .showWindowList)
    }

    func testMultipleWindowsAlwaysShowTheList() {
        XCTAssertEqual(dockClickAction(for: state(front: true, windows: 2)), .showWindowList)
        XCTAssertEqual(dockClickAction(for: state(front: false, windows: 3, minimized: 3)), .showWindowList)
        XCTAssertEqual(dockClickAction(for: state(front: false, hidden: true, windows: 2)), .showWindowList)
    }
}

final class WindowFilterTests: XCTestCase {
    private func window(_ subrole: String?, level: Int? = 0, size: CGSize? = CGSize(width: 900, height: 600), title: String? = "文稿",
                        role: String? = "AXWindow", isModal: Bool? = nil, bundle: String? = "com.example.app", path: String? = nil) -> WindowTraits {
        WindowTraits(role: role, subrole: subrole, title: title, size: size, level: level, isModal: isModal, bundleID: bundle, executablePath: path)
    }

    func testStandardWindowsAreListed() {
        XCTAssertTrue(isListableWindow(window("AXStandardWindow")))
        // 层级读不到时不因此丢掉窗口
        XCTAssertTrue(isListableWindow(window("AXStandardWindow", level: nil, size: nil)))
    }

    func testDialogsOnTheNormalLevelAreListed() {
        // 最小化或被隐藏的窗口会被系统改报成对话框；有些 App 的主窗口本来就是对话框
        XCTAssertTrue(isListableWindow(window("AXDialog")))
        XCTAssertTrue(isListableWindow(window("AXDialog", isModal: false)))
    }

    func testModalAlertsAndSheetsAreNotListed() {
        // NSAlert.runModal()：AXWindow + AXDialog + modal=true + level=8
        XCTAssertFalse(isListableWindow(window("AXDialog", level: 8, size: CGSize(width: 266, height: 180), title: "", isModal: true)))
        // 哪怕在普通层级（level=0）或命中宽松应用规则，模态弹窗和 AXSheet 也不列入
        XCTAssertFalse(isListableWindow(window("AXDialog", level: 0, isModal: true)))
        XCTAssertFalse(isListableWindow(window("AXStandardWindow", level: 0, isModal: true, bundle: "com.apple.iWork.Keynote")))
        XCTAssertFalse(isListableWindow(window(nil, level: 0, size: CGSize(width: 260, height: 96), title: "", role: "AXSheet")))
        XCTAssertFalse(isListableWindow(window(nil, level: 0, size: CGSize(width: 260, height: 96), title: "", role: "AXSheet", bundle: "com.apple.iWork.Keynote")))
    }

    func testFloatingPanelsAreNotListed() {
        // 提醒条之类：类型是对话框，但浮在普通窗口上面
        XCTAssertFalse(isListableWindow(window("AXDialog", level: 3)))
        XCTAssertFalse(isListableWindow(window("AXStandardWindow", level: 8)))
        XCTAssertFalse(isListableWindow(window("AXFloatingWindow")))
        XCTAssertFalse(isListableWindow(window("AXSystemDialog")))
        XCTAssertFalse(isListableWindow(window("AXUnknown")))
        XCTAssertFalse(isListableWindow(window(nil)))
    }

    func testTinyWindowsAreNotListed() {
        XCTAssertFalse(isListableWindow(window("AXStandardWindow", size: CGSize(width: 1, height: 1))))
        // 和菜单栏一样扁的隐形窗口
        XCTAssertFalse(isListableWindow(window("AXStandardWindow", size: CGSize(width: 2560, height: 30))))
        XCTAssertTrue(isListableWindow(window("AXStandardWindow", size: CGSize(width: 100, height: 50))))
    }

    func testAppSpecificRules() {
        // JetBrains：没有标题的对话框是隐形窗口，有标题的才算
        XCTAssertFalse(isListableWindow(window("AXDialog", title: "", bundle: "com.jetbrains.intellij")))
        XCTAssertTrue(isListableWindow(window("AXDialog", title: "设置", bundle: "com.jetbrains.intellij")))
        XCTAssertTrue(isListableWindow(window("AXStandardWindow", title: "", bundle: "com.google.android.studio")))
        // Steam：窗口不报类型，靠标题认
        XCTAssertTrue(isListableWindow(window(nil, title: "Steam", bundle: "com.valvesoftware.steam")))
        XCTAssertFalse(isListableWindow(window("AXStandardWindow", title: "", bundle: "com.valvesoftware.steam")))
        // Firefox 全屏视频
        XCTAssertTrue(isListableWindow(window("AXUnknown", bundle: "org.mozilla.firefox")))
        XCTAssertFalse(isListableWindow(window("AXUnknown", size: CGSize(width: 400, height: 300), bundle: "org.mozilla.firefox")))
        // Adobe 的主窗口报成浮动窗口；别的 App 的浮动窗口不受影响
        XCTAssertTrue(isListableWindow(window("AXFloatingWindow", bundle: "com.adobe.AfterEffects")))
        // CrossOver 里的 Windows 程序
        XCTAssertTrue(isListableWindow(window("AXUnknown", bundle: nil, path: "/Users/me/Library/wine/bin/wine64-preloader")))
        XCTAssertFalse(isListableWindow(window("AXUnknown", level: 3, bundle: nil, path: "/Users/me/Library/wine/bin/wine64-preloader")))
        // 安卓模拟器
        XCTAssertTrue(isListableWindow(window("AXUnknown", title: "Pixel 9", bundle: nil, path: "/sdk/emulator/qemu/darwin-aarch64/qemu-system-aarch64")))
        XCTAssertFalse(isListableWindow(window("AXUnknown", title: "Window", bundle: nil, path: "/sdk/emulator/qemu/darwin-aarch64/qemu-system-aarch64")))
        // 置顶的 scrcpy
        XCTAssertTrue(isListableWindow(window("AXStandardWindow", level: 3, bundle: nil, path: "/opt/homebrew/bin/scrcpy")))
    }
}

final class KeptWindowTests: XCTestCase {
    private func kept(onScreen: Bool = false, layer: Int = 0, size: CGSize = CGSize(width: 1297, height: 887),
                      title: Bool = true, spaces: [Int] = [1], sharingState: Int? = nil) -> Bool {
        isKeptWindow(layer: layer, isOnScreen: onScreen, alpha: 1, size: size, hasTitle: title,
                     windowSpaces: spaces, knownSpaces: [1, 852], sharingState: sharingState)
    }

    func testAClosedMainWindowThatIsStillAroundCounts() {
        XCTAssertTrue(kept())
        XCTAssertTrue(kept(sharingState: Int(CGWindowSharingType.readOnly.rawValue)))
    }

    func testOtherWindowsDoNot() {
        // 开着的窗口不算「关掉的」
        XCTAssertFalse(kept(onScreen: true))
        // 从没显示过的隐形窗口：不在任何桌面上
        XCTAssertFalse(kept(size: CGSize(width: 500, height: 500), title: false, spaces: []))
        XCTAssertFalse(kept(spaces: []))
        // 没有标题的、和菜单栏一样扁的、浮在上面的
        XCTAssertFalse(kept(title: false))
        XCTAssertFalse(kept(size: CGSize(width: 2560, height: 30)))
        XCTAssertFalse(kept(layer: 3))
        // 挂在一个已经不存在的桌面上
        XCTAssertFalse(kept(spaces: [99]))
        // 禁止截屏（NSWindow.SharingType.none）的窗口无法取图
        XCTAssertFalse(kept(sharingState: Int(CGWindowSharingType.none.rawValue)))
    }
}

final class PreviewCapturePolicyTests: XCTestCase {
    func testWindowShareablePolicy() {
        XCTAssertFalse(isWindowShareable(sharingState: Int(CGWindowSharingType.none.rawValue)))
        XCTAssertTrue(isWindowShareable(sharingState: Int(CGWindowSharingType.readOnly.rawValue)))
        XCTAssertTrue(isWindowShareable(sharingState: Int(CGWindowSharingType.readWrite.rawValue)))
        XCTAssertTrue(isWindowShareable(sharingState: nil))
    }

    private func makeImage(width: Int = 8, height: Int = 8, bpc: Int = 8, bpp: Int = 32,
                           bitmapInfo: CGBitmapInfo, fill: [UInt8]) -> CGImage {
        let bpr = width * (bpp / 8)
        let data = Data(fill) as CFData
        let provider = CGDataProvider(data: data)!
        return CGImage(width: width, height: height, bitsPerComponent: bpc, bitsPerPixel: bpp,
                       bytesPerRow: bpr, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo,
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    func testOpaqueImageIsAlwaysVisible() {
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        let black = makeImage(bitmapInfo: bitmapInfo, fill: [UInt8](repeating: 0, count: 8 * 8 * 4))
        XCTAssertTrue(imageHasVisiblePixels(black))
    }

    func testTransparentAndVisible32BitFormats() {
        let formats: [(name: String, info: CGBitmapInfo, alphaByte: Int)] = [
            // ScreenCaptureKit / WindowServer 默认格式：BGRA8888 (little-endian + premultipliedFirst)
            ("BGRA32", CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), 3),
            ("ARGB32", CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Big.rawValue), 0),
            ("RGBA32", CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), 3),
            ("ABGR32", CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), 0),
        ]

        for format in formats {
            // 全 0 透明图必须被拦截
            let empty = makeImage(bitmapInfo: format.info, fill: [UInt8](repeating: 0, count: 8 * 8 * 4))
            XCTAssertFalse(imageHasVisiblePixels(empty), "\(format.name) all-zero should be rejected")

            // 只有 RGB 非零但 alpha 为 0 的像素仍不可见（确保读的是正确的 alpha 字节，而非 BGR/RGB）
            var zeroAlpha = [UInt8](repeating: 0, count: 8 * 8 * 4)
            for byte in 0..<4 where byte != format.alphaByte {
                zeroAlpha[byte] = 255
            }
            let invisible = makeImage(bitmapInfo: format.info, fill: zeroAlpha)
            XCTAssertFalse(imageHasVisiblePixels(invisible), "\(format.name) alpha=0 should be rejected")

            // 远离中心、仅角落有 1 个非透明像素也必须判定可见
            var cornerVisible = [UInt8](repeating: 0, count: 8 * 8 * 4)
            let lastPixel = (8 * 8 - 1) * 4
            cornerVisible[lastPixel + format.alphaByte] = 1
            let visible = makeImage(bitmapInfo: format.info, fill: cornerVisible)
            XCTAssertTrue(imageHasVisiblePixels(visible), "\(format.name) single visible corner pixel should pass")
        }
    }

    func testTransparentAndVisible16BitPerComponentImages() {
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        let empty = makeImage(width: 4, height: 4, bpc: 16, bpp: 64, bitmapInfo: info, fill: [UInt8](repeating: 0, count: 4 * 4 * 8))
        XCTAssertFalse(imageHasVisiblePixels(empty))

        var nonEmpty = [UInt8](repeating: 0, count: 4 * 4 * 8)
        nonEmpty[6] = 1 // 第一个像素的 alpha 低字节
        let visible = makeImage(width: 4, height: 4, bpc: 16, bpp: 64, bitmapInfo: info, fill: nonEmpty)
        XCTAssertTrue(imageHasVisiblePixels(visible))
    }
}

final class SpaceTests: XCTestCase {
    func testOnlyWindowsOnAnotherExistingSpaceCount() {
        let active: Set<Int> = [1, 852], known: Set<Int> = [1, 7, 852]
        XCTAssertTrue(isOnAnotherSpace(windowSpaces: [7], activeSpaces: active, knownSpaces: known))
        // 在当前桌面上的不算「别的桌面」
        XCTAssertFalse(isOnAnotherSpace(windowSpaces: [1], activeSpaces: active, knownSpaces: known))
        XCTAssertFalse(isOnAnotherSpace(windowSpaces: [7, 852], activeSpaces: active, knownSpaces: known))
        // App 留着没显示的窗口：不在任何桌面上
        XCTAssertFalse(isOnAnotherSpace(windowSpaces: [], activeSpaces: active, knownSpaces: known))
        // 挂在一个已经不存在的桌面上
        XCTAssertFalse(isOnAnotherSpace(windowSpaces: [99], activeSpaces: active, knownSpaces: known))
    }

    func testTabsOfOneWindowCollapse() {
        let tab = CGRect(x: 100, y: 80, width: 1200, height: 800)
        let frames: [CGRect?] = [tab, CGRect(x: 300, y: 200, width: 900, height: 600), tab.offsetBy(dx: 0.2, dy: -0.3), nil, tab, nil]
        // 位置大小相同的只留最前面的一个；读不到位置的不参与合并
        XCTAssertEqual(duplicateTabIndices(frames: frames), [2, 4])
        XCTAssertEqual(duplicateTabIndices(frames: []), [])
    }
}

final class GeometryTests: XCTestCase {
    func testCoordinateConversionRoundTrips() {
        let r = cocoaRect(fromTopLeft: CGRect(x: 10, y: 30, width: 100, height: 50), primaryHeight: 1440)
        XCTAssertEqual(r, CGRect(x: 10, y: 1360, width: 100, height: 50))
        XCTAssertEqual(topLeftPoint(fromCocoa: CGPoint(x: 5, y: 1440), primaryHeight: 1440), CGPoint(x: 5, y: 0))
    }

    func testDockEdgeDetection() {
        let screen = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        XCTAssertEqual(dockEdge(dockFrame: CGRect(x: 0, y: 400, width: 59, height: 600), screenFrame: screen), .left)
        XCTAssertEqual(dockEdge(dockFrame: CGRect(x: 2500, y: 400, width: 59, height: 600), screenFrame: screen), .right)
        XCTAssertEqual(dockEdge(dockFrame: CGRect(x: 800, y: 0, width: 900, height: 70), screenFrame: screen), .bottom)
    }

    func testAutoHiddenBottomDockMustFinishSlidingBeforePreview() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        // 实测的辅助功能位置：隐藏、展开到一半、完全展开。
        func boundary(_ top: CGFloat, x: CGFloat = 88) -> DockPreviewBoundary? {
            let frame = cocoaRect(fromTopLeft: CGRect(x: x, y: top, width: 1336, height: 69), primaryHeight: screen.height)
            return DockPreviewBoundary(dockFrame: frame, screenFrame: screen, edge: .bottom)
        }
        XCTAssertNil(boundary(982))
        XCTAssertNil(boundary(979))
        XCTAssertNotNil(boundary(942))
        XCTAssertNotEqual(boundary(942), boundary(903))
        XCTAssertNotEqual(boundary(904), boundary(903))
        XCTAssertNotNil(boundary(903))
        XCTAssertEqual(boundary(903), boundary(903, x: 91))
    }

    func testSideDockRevealOnOffsetDisplay() {
        let screen = CGRect(x: -1280, y: 200, width: 1280, height: 800)
        func boundary(_ x: CGFloat, _ edge: DockEdge) -> DockPreviewBoundary? {
            DockPreviewBoundary(dockFrame: CGRect(x: x, y: 260, width: 60, height: 650), screenFrame: screen, edge: edge)
        }
        XCTAssertNil(boundary(-1340, .left))
        XCTAssertNotNil(boundary(-1270, .left))
        XCTAssertNotEqual(boundary(-1295, .left), boundary(-1270, .left))
        XCTAssertNil(boundary(0, .right))
        XCTAssertNotNil(boundary(-70, .right))
        XCTAssertNotEqual(boundary(-45, .right), boundary(-70, .right))
    }

    func testPanelSitsBesideALeftDockAndStaysOnScreen() {
        let visible = CGRect(x: 59, y: 0, width: 2501, height: 1410)
        let dock = CGRect(x: 0, y: 400, width: 59, height: 600)
        let origin = panelOrigin(panelSize: CGSize(width: 300, height: 200), itemFrame: CGRect(x: 6, y: 900, width: 46, height: 46),
                                 dockFrame: dock, edge: .left, visibleFrame: visible)
        XCTAssertEqual(origin, CGPoint(x: 67, y: 823))
        // 图标靠近屏幕顶部时，悬停窗不能伸出可见区域
        let top = panelOrigin(panelSize: CGSize(width: 300, height: 200), itemFrame: CGRect(x: 6, y: 1380, width: 46, height: 46),
                              dockFrame: dock, edge: .left, visibleFrame: visible)
        XCTAssertEqual(top.y, 1204)
    }

    func testPanelSitsAboveABottomDock() {
        let visible = CGRect(x: 0, y: 70, width: 2560, height: 1340)
        let dock = CGRect(x: 800, y: 0, width: 900, height: 66)
        let origin = panelOrigin(panelSize: CGSize(width: 400, height: 160), itemFrame: CGRect(x: 820, y: 8, width: 50, height: 50),
                                 dockFrame: dock, edge: .bottom, visibleFrame: visible)
        XCTAssertEqual(origin, CGPoint(x: 645, y: 74))
        // 最左边的图标：悬停窗不能伸出屏幕左缘
        let leftmost = panelOrigin(panelSize: CGSize(width: 400, height: 160), itemFrame: CGRect(x: 20, y: 8, width: 50, height: 50),
                                   dockFrame: dock, edge: .bottom, visibleFrame: visible)
        XCTAssertEqual(leftmost.x, 6)
    }

    func testCorridorBridgesTheGapAboveABottomDock() {
        let dock = CGRect(x: 800, y: 0, width: 900, height: 89)
        let item = CGRect(x: 820, y: 8, width: 60, height: 76)
        let panel = CGRect(x: 650, y: 125, width: 400, height: 160)
        let gap = corridor(panelFrame: panel, itemFrame: item, dockFrame: dock, edge: .bottom)
        XCTAssertEqual(gap, CGRect(x: 650, y: 89, width: 400, height: 36))
        // 从图标正上方移向悬停窗的路径都在空隙里
        XCTAssertTrue(gap.contains(CGPoint(x: item.midX, y: 100)))
        XCTAssertFalse(gap.contains(CGPoint(x: 600, y: 100)))
    }

    func testCorridorCoversTheIconWhenThePanelIsPushedAside() {
        // 最左边的图标：悬停窗被屏幕边缘挤到右边，空隙仍要盖住图标正上方
        let dock = CGRect(x: 0, y: 0, width: 900, height: 89)
        let item = CGRect(x: 2, y: 8, width: 60, height: 76)
        let panel = CGRect(x: 40, y: 125, width: 300, height: 160)
        let gap = corridor(panelFrame: panel, itemFrame: item, dockFrame: dock, edge: .bottom)
        XCTAssertEqual(gap.minX, 2)
        XCTAssertEqual(gap.maxX, 340)
    }

    func testCorridorBesideALeftDock() {
        let dock = CGRect(x: 0, y: 400, width: 59, height: 600)
        let item = CGRect(x: 6, y: 900, width: 46, height: 46)
        let panel = CGRect(x: 200, y: 823, width: 300, height: 200)
        XCTAssertEqual(corridor(panelFrame: panel, itemFrame: item, dockFrame: dock, edge: .left), CGRect(x: 59, y: 823, width: 141, height: 200))
    }

    func testAimZoneCoversTheDockUnderAWidePanel() {
        // 底部程序坞：图标在下，很宽的悬停窗在上方
        let dock = CGRect(x: 236, y: 10, width: 2088, height: 79)
        let item = CGRect(x: 1000, y: 10, width: 63, height: 79)
        let panel = CGRect(x: 300, y: 125, width: 1400, height: 160)
        let zone = aimZone(panelFrame: panel, itemFrame: item, dockFrame: dock, edge: .bottom)
        // 悬停窗正下方的图标都在这一段里，不管鼠标是斜着来还是先横着走
        XCTAssertTrue(zone.contains(CGPoint(x: 937, y: 45)))
        XCTAssertTrue(zone.contains(CGPoint(x: 400, y: 20)))
        XCTAssertTrue(zone.contains(CGPoint(x: 1650, y: 80)))
        // 贴着屏幕底边也算
        XCTAssertTrue(zone.contains(CGPoint(x: 1200, y: 0)))
        // 悬停窗范围之外的图标不在其中，移过去应该立刻切换
        XCTAssertFalse(zone.contains(CGPoint(x: 250, y: 45)))
        XCTAssertFalse(zone.contains(CGPoint(x: 1800, y: 45)))
        // 程序坞上方属于另一块（悬停窗和程序坞之间的空隙），不归这里管
        XCTAssertFalse(zone.contains(CGPoint(x: 1000, y: 100)))
    }

    func testAimZoneFollowsTheIconWhenThePanelIsPushedAside() {
        let dock = CGRect(x: 0, y: 10, width: 900, height: 79)
        let item = CGRect(x: 2, y: 10, width: 60, height: 79)
        let panel = CGRect(x: 40, y: 125, width: 300, height: 160)
        let zone = aimZone(panelFrame: panel, itemFrame: item, dockFrame: dock, edge: .bottom)
        XCTAssertTrue(zone.contains(CGPoint(x: 5, y: 45)))
    }

    func testAimZoneBesideALeftDock() {
        let dock = CGRect(x: 0, y: 400, width: 59, height: 600)
        let item = CGRect(x: 6, y: 900, width: 46, height: 46)
        let panel = CGRect(x: 200, y: 600, width: 300, height: 400)
        let zone = aimZone(panelFrame: panel, itemFrame: item, dockFrame: dock, edge: .left)
        XCTAssertTrue(zone.contains(CGPoint(x: 30, y: 700)))
        XCTAssertFalse(zone.contains(CGPoint(x: 30, y: 500)))
        XCTAssertFalse(zone.contains(CGPoint(x: 100, y: 700)))
    }

    func testPassingThroughVersusArriving() {
        // 底部程序坞，悬停窗在上方（AppKit 坐标里 y 向上）
        // 甩向远处的窗口：很快，带一点向上
        XCTAssertTrue(isPassingThrough(velocity: CGVector(dx: -1800, dy: 220), edge: .bottom))
        // 先贴着程序坞快速横扫：没有向上，但速度快
        XCTAssertTrue(isPassingThrough(velocity: CGVector(dx: 900, dy: 0), edge: .bottom))
        // 慢慢斜着往上移：不快，但确实在靠近悬停窗
        XCTAssertTrue(isPassingThrough(velocity: CGVector(dx: 150, dy: 70), edge: .bottom))
        // 移到隔壁图标上减速停下：又慢又平，是到了
        XCTAssertFalse(isPassingThrough(velocity: CGVector(dx: 180, dy: 10), edge: .bottom))
        XCTAssertFalse(isPassingThrough(velocity: CGVector(dx: 0, dy: 0), edge: .bottom))
        // 往下（远离悬停窗）不算靠近
        XCTAssertFalse(isPassingThrough(velocity: CGVector(dx: 60, dy: -200), edge: .bottom))
    }

    func testPassingThroughForSideDocks() {
        XCTAssertTrue(isPassingThrough(velocity: CGVector(dx: 80, dy: 0), edge: .left))
        XCTAssertFalse(isPassingThrough(velocity: CGVector(dx: -80, dy: 100), edge: .left))
        XCTAssertTrue(isPassingThrough(velocity: CGVector(dx: -80, dy: 0), edge: .right))
    }
}
