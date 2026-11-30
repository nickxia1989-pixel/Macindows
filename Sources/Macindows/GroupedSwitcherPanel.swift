import AppKit
import MacindowsCore

/// 按应用分列的单个应用数据组。
struct SwitcherAppGroup {
    let app: NSRunningApplication
    var entries: [SwitcherEntry]

    var appPath: String? { app.bundleURL?.standardizedFileURL.path }
    var appName: String {
        app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? L("应用")
    }
}

private final class GroupedFlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class GroupedBackdropView: NSView {
    override var isFlipped: Bool { true }
    var onBlankClick: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onBlankClick?() }
}

private final class GroupedDocumentView: NSView {
    override var isFlipped: Bool { true }
    var onBlankClick: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onBlankClick?() }
}

/// 隐藏原生滚动条的横向导轨容器：同时支持触控板横滑和鼠标滚轮纵向转横向滑动。
private final class HorizontalRailScrollView: NSScrollView {
    var onScrollChanged: (() -> Void)?
    var allowsHorizontalScroll = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false
        borderType = .noBorder
        hasHorizontalScroller = false
        hasVerticalScroller = false
        autohidesScrollers = true
        horizontalScrollElasticity = .allowed
        verticalScrollElasticity = .none
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(clipBoundsChanged),
            name: NSView.boundsDidChangeNotification,
            object: contentView
        )
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func clipBoundsChanged() {
        onScrollChanged?()
    }

    override func scrollWheel(with event: NSEvent) {
        guard let doc = documentView else { super.scrollWheel(with: event); return }
        let canScrollX = allowsHorizontalScroll && doc.bounds.width > contentView.bounds.width + 1
        let canScrollY = doc.bounds.height > contentView.bounds.height + 1
        if canScrollX, !canScrollY, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
            let maxX = max(0, doc.bounds.width - contentView.bounds.width)
            let nextX = min(maxX, max(0, contentView.bounds.origin.x - event.scrollingDeltaY * scale))
            contentView.scroll(to: NSPoint(x: nextX, y: contentView.bounds.origin.y))
            reflectScrolledClipView(contentView)
            onScrollChanged?()
            return
        }
        super.scrollWheel(with: event)
        onScrollChanged?()
    }
}

/// 与程序坞视觉一致的红底白字未读角标（适配 54pt 图标比例）。
private final class GroupedUnreadBadge: NSView {
    private let height: CGFloat = 21
    private let label = NSTextField(labelWithString: "")
    private(set) var number: String?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = height / 2
        layer?.backgroundColor = NSColor(srgbRed: 0.82, green: 0.075, blue: 0.15, alpha: 1).cgColor
        layer?.borderWidth = 1.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.94).cgColor
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.42
        layer?.shadowRadius = 4
        layer?.shadowOffset = CGSize(width: 0, height: 2)
        label.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .bold)
        label.lineBreakMode = .byTruncatingTail
        label.alignment = .center
        label.textColor = .white
        addSubview(label)
        setAccessibilityElement(false)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func setNumber(_ value: String?, maxWidth: CGFloat = 56) {
        number = value
        isHidden = value == nil
        guard let value else { return }
        label.stringValue = value
        let textSize = label.intrinsicContentSize
        let width = min(maxWidth, max(height, ceil(textSize.width) + 10))
        setFrameSize(NSSize(width: width, height: height))
        label.frame = NSRect(x: 4, y: round((height - textSize.height) / 2),
                             width: max(0, width - 8), height: textSize.height)
    }
}

private enum GroupedTypography {
    static func rounded(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        let roundedDesc = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        let monoDesc = roundedDesc.addingAttributes([
            .featureSettings: [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
            ]]
        ])
        return NSFont(descriptor: monoDesc, size: size) ?? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
    }
}

/// 单个悬浮窗口缩略图与淡显标题。
private final class GroupedWindowCard: NSView {
    override var isFlipped: Bool { true }
    private static let previewRadius: CGFloat = 10

    let entry: SwitcherEntry
    let isCurrentWindow: Bool
    let windowNumber: Int?
    var onPick: (() -> Void)?
    var onClose: (() -> Void)?

    private let shotBoxFrame: CGRect
    private let focusGlow = NSView()
    private let previewShadow = NSView()
    private let shadowMask = CAShapeLayer()
    private let preview = NSImageView()
    private let fallback = NSImageView()
    private let focusRing = NSView()
    private let statusPill = NSView()
    private let statusIcon = NSImageView()
    private let windowlessPill = NSView()
    private let windowlessLabel = NSTextField(labelWithString: L("无打开窗口"))
    private let stage2Badge = NSView()
    private let stage2Label = NSTextField(labelWithString: "")
    private let closeChip = NSView()
    private let closeButton = FirstMouseButton()
    private let currentDot = NSView()
    private let titleLabel: NSTextField

    private var selectedState = false
    private var columnActiveState = false
    private var columnLockedState = false
    private var hoveredState = false
    private var tracking: NSTrackingArea?

    init(entry: SwitcherEntry, frame: NSRect, shotRect: CGRect, isCurrentWindow: Bool, windowNumber: Int?) {
        self.entry = entry
        self.shotBoxFrame = shotRect
        self.isCurrentWindow = isCurrentWindow
        self.windowNumber = windowNumber
        self.titleLabel = NSTextField(labelWithString: entry.title)
        super.init(frame: frame)
        wantsLayer = true

        focusGlow.wantsLayer = true
        focusGlow.layer?.cornerRadius = Self.previewRadius + 2
        focusGlow.layer?.cornerCurve = .continuous
        focusGlow.layer?.shadowOpacity = 0.45
        focusGlow.layer?.shadowRadius = 14
        focusGlow.layer?.shadowOffset = .zero
        focusGlow.isHidden = true
        addSubview(focusGlow)

        previewShadow.wantsLayer = true
        previewShadow.layer?.shadowColor = NSColor.black.cgColor
        previewShadow.layer?.shadowOpacity = 0.48
        previewShadow.layer?.shadowRadius = 11
        previewShadow.layer?.shadowOffset = CGSize(width: 0, height: 4)
        shadowMask.fillRule = .evenOdd
        previewShadow.layer?.mask = shadowMask
        addSubview(previewShadow)

        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.wantsLayer = true
        preview.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
        preview.layer?.cornerRadius = Self.previewRadius
        preview.layer?.cornerCurve = .continuous
        preview.layer?.masksToBounds = true
        preview.layer?.borderWidth = 0.75
        addSubview(preview)

        fallback.image = entry.app.icon ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        fallback.imageScaling = .scaleProportionallyUpOrDown
        addSubview(fallback)

        focusRing.wantsLayer = true
        focusRing.layer?.cornerRadius = Self.previewRadius + 2
        focusRing.layer?.cornerCurve = .continuous
        focusRing.layer?.borderWidth = 2.5
        focusRing.isHidden = true
        addSubview(focusRing)

        if let symbol = entry.statusSymbol {
            statusPill.wantsLayer = true
            statusPill.layer?.cornerRadius = 9
            statusPill.layer?.backgroundColor = NSColor(srgbRed: 0.04, green: 0.05, blue: 0.08, alpha: 0.72).cgColor
            statusIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: entry.statusText)
            statusIcon.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
            statusIcon.contentTintColor = .white
            statusIcon.frame = NSRect(x: 3, y: 3, width: 12, height: 12)
            statusPill.addSubview(statusIcon)
            statusPill.setAccessibilityElement(false)
            addSubview(statusPill)
        } else {
            statusPill.isHidden = true
        }

        if entry.window == nil && !entry.isFallback {
            windowlessPill.wantsLayer = true
            windowlessPill.layer?.cornerRadius = 10
            windowlessPill.layer?.backgroundColor = NSColor(srgbRed: 0.04, green: 0.05, blue: 0.08, alpha: 0.72).cgColor
            windowlessPill.layer?.borderWidth = 0.5
            windowlessPill.layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
            windowlessLabel.font = .systemFont(ofSize: 10.5, weight: .medium)
            windowlessLabel.textColor = NSColor.white.withAlphaComponent(0.86)
            windowlessLabel.alignment = .center
            windowlessPill.addSubview(windowlessLabel)
            windowlessPill.setAccessibilityElement(false)
            addSubview(windowlessPill)
        } else {
            windowlessPill.isHidden = true
        }

        if let windowNumber {
            stage2Badge.wantsLayer = true
            stage2Badge.layer?.cornerRadius = 7.5
            stage2Badge.layer?.cornerCurve = .continuous
            stage2Badge.layer?.borderWidth = 0.75
            stage2Badge.layer?.shadowColor = NSColor.black.cgColor
            stage2Badge.layer?.shadowOpacity = 0.36
            stage2Badge.layer?.shadowRadius = 6
            stage2Badge.layer?.shadowOffset = CGSize(width: 0, height: 2)
            stage2Label.stringValue = String(windowNumber)
            stage2Label.font = GroupedTypography.rounded(size: 13, weight: .semibold)
            stage2Label.alignment = .center
            stage2Label.textColor = .white
            stage2Badge.addSubview(stage2Label)
            stage2Badge.setAccessibilityElement(false)
            stage2Badge.isHidden = true
            addSubview(stage2Badge)
        }

        closeChip.wantsLayer = true
        closeChip.layer?.cornerRadius = 10
        closeChip.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.74).cgColor
        closeChip.layer?.borderWidth = 0.5
        closeChip.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        closeChip.isHidden = true
        addSubview(closeChip)

        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: L("关闭窗口"))
        closeButton.symbolConfiguration = .init(pointSize: 9, weight: .bold)
        closeButton.contentTintColor = .white
        closeButton.isBordered = false
        closeButton.toolTip = L("关闭窗口")
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.isHidden = true
        addSubview(closeButton)

        currentDot.wantsLayer = true
        currentDot.layer?.cornerRadius = 2.5
        currentDot.layer?.backgroundColor = NSColor(srgbRed: 0.38, green: 0.65, blue: 0.98, alpha: 0.92).cgColor
        currentDot.isHidden = !isCurrentWindow
        addSubview(currentDot)

        titleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.alignment = .center
        addSubview(titleLabel)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        let detail = [entry.title, entry.appName, entry.statusText].compactMap { $0 }.joined(separator: " · ")
        toolTip = detail
        setAccessibilityLabel(detail)

        positionPicture(size: entry.previewSize)
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setImage(_ image: NSImage) {
        positionPicture(size: image.size)
        preview.image = image
        preview.alphaValue = entry.isDimmedPreview ? 0.66 : 1
        fallback.isHidden = true
        updateAppearance()
    }

    func updateState(selected: Bool, columnActive: Bool, columnLocked: Bool) {
        selectedState = selected
        columnActiveState = columnActive
        columnLockedState = columnLocked
        setAccessibilitySelected(selected)
        updateAppearance()
    }

    private func positionPicture(size: CGSize?) {
        let aspect: CGFloat = {
            guard let size, size.width > 0, size.height > 0 else { return SwitcherLayout.defaultAspect }
            let raw = size.width / size.height
            return raw.isFinite && raw > 0 ? raw : SwitcherLayout.defaultAspect
        }()
        let height = min(shotBoxFrame.height, shotBoxFrame.width / aspect)
        let width = max(1, round(height * aspect))
        let picHeight = max(1, round(height))
        let picture = CGRect(
            x: round(shotBoxFrame.midX - width / 2),
            y: round(shotBoxFrame.midY - picHeight / 2),
            width: width,
            height: picHeight
        )

        preview.frame = picture
        previewShadow.frame = picture
        let shape = CGPath(roundedRect: CGRect(origin: .zero, size: picture.size),
                           cornerWidth: Self.previewRadius, cornerHeight: Self.previewRadius, transform: nil)
        previewShadow.layer?.shadowPath = shape
        let around = CGRect(origin: .zero, size: picture.size).insetBy(dx: -24, dy: -24)
        let outside = CGMutablePath()
        outside.addRect(around)
        outside.addPath(shape)
        shadowMask.frame = CGRect(origin: .zero, size: picture.size)
        shadowMask.path = outside

        let ringRect = picture.insetBy(dx: -2.2, dy: -2.2)
        focusRing.frame = ringRect
        focusGlow.frame = ringRect
        focusGlow.layer?.shadowPath = CGPath(
            roundedRect: CGRect(origin: .zero, size: ringRect.size),
            cornerWidth: Self.previewRadius + 2,
            cornerHeight: Self.previewRadius + 2,
            transform: nil
        )

        let symbolSide = min(44, round(min(picture.width, picture.height) * 0.46))
        fallback.frame = NSRect(x: picture.midX - symbolSide / 2, y: picture.midY - symbolSide / 2,
                                width: symbolSide, height: symbolSide)
        statusPill.frame = NSRect(x: picture.minX + 6, y: max(picture.minY + 6, picture.maxY - 24), width: 18, height: 18)

        if !windowlessPill.isHidden {
            windowlessLabel.sizeToFit()
            let pillW = min(picture.width - 12, windowlessLabel.frame.width + 16)
            let pillH: CGFloat = 20
            windowlessPill.frame = NSRect(x: round(picture.midX - pillW / 2), y: round(picture.midY - pillH / 2),
                                          width: pillW, height: pillH)
            windowlessLabel.frame = NSRect(x: 6, y: round((pillH - windowlessLabel.frame.height) / 2),
                                           width: max(0, pillW - 12), height: windowlessLabel.frame.height)
        }

        if windowNumber != nil {
            let badgeW: CGFloat = 24, badgeH: CGFloat = 22
            stage2Badge.frame = NSRect(x: picture.minX + 7, y: picture.minY + 7, width: badgeW, height: badgeH)
            stage2Label.sizeToFit()
            stage2Label.frame = NSRect(x: 0, y: round((badgeH - stage2Label.frame.height) / 2),
                                       width: badgeW, height: stage2Label.frame.height)
        }

        let closeSize: CGFloat = 20
        let closeRect = NSRect(x: picture.maxX - closeSize - 6, y: picture.minY + 6, width: closeSize, height: closeSize)
        closeChip.frame = closeRect
        closeButton.frame = closeRect

        layoutCaption()
    }

    private func layoutCaption() {
        let captionY = shotBoxFrame.maxY + 4
        let maxTextWidth = bounds.width - 8
        titleLabel.sizeToFit()
        let textHeight = max(16, ceil(titleLabel.frame.height))
        let dotSpace: CGFloat = isCurrentWindow ? 10 : 0
        let textWidth = min(max(24, maxTextWidth - dotSpace), ceil(titleLabel.frame.width) + 2)
        let totalWidth = textWidth + dotSpace
        let startX = round((bounds.width - totalWidth) / 2)
        if isCurrentWindow {
            currentDot.frame = NSRect(x: startX, y: captionY + round((textHeight - 5) / 2), width: 5, height: 5)
        }
        titleLabel.frame = NSRect(x: startX + dotSpace, y: captionY, width: textWidth, height: textHeight)
    }

    private func updateAppearance() {
        let showClose = hoveredState && entry.window != nil
        closeButton.isHidden = !showClose
        closeChip.isHidden = !showClose

        focusRing.isHidden = !selectedState
        focusGlow.isHidden = !selectedState

        if windowNumber != nil {
            stage2Badge.isHidden = !columnLockedState
        }

        titleLabel.font = .systemFont(ofSize: 12, weight: selectedState ? .medium : .regular)
        let titleAlpha: CGFloat
        if selectedState { titleAlpha = 0.98 }
        else if hoveredState { titleAlpha = 0.94 }
        else if columnActiveState { titleAlpha = 0.80 }
        else { titleAlpha = 0.66 }
        titleLabel.textColor = NSColor.white.withAlphaComponent(titleAlpha)
        layoutCaption()

        effectiveAppearance.performAsCurrentDrawingAppearance {
            let accent = NSColor.controlAccentColor
            focusRing.layer?.borderColor = accent.cgColor
            focusGlow.layer?.shadowColor = accent.cgColor
            preview.layer?.borderColor = NSColor.white.withAlphaComponent(
                hoveredState ? 0.34 : (preview.image == nil ? 0.16 : 0.22)
            ).cgColor

            if windowNumber != nil {
                if selectedState {
                    stage2Badge.layer?.backgroundColor = accent.withAlphaComponent(0.92).cgColor
                    stage2Badge.layer?.borderColor = NSColor.white.withAlphaComponent(0.45).cgColor
                } else {
                    stage2Badge.layer?.backgroundColor = NSColor(srgbRed: 0.07, green: 0.08, blue: 0.12, alpha: 0.74).cgColor
                    stage2Badge.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
                }
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hoveredState = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        hoveredState = false
        updateAppearance()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === closeButton ? hit : self
    }
    override func mouseDown(with event: NSEvent) { onPick?() }
    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2, entry.window != nil { onClose?() }
    }
    @objc private func closeClicked() { onClose?() }
    override func accessibilityPerformPress() -> Bool { onPick?(); return true }
}

/// 单个应用列：顶部居中 54pt 图标 + 左侧居中 SF Pro Rounded 18pt 无边框序号（1–9）+ 纵向窗口画廊。
private final class GroupedColumnView: NSView {
    override var isFlipped: Bool { true }

    let appPath: String?
    private let columnIndex: Int
    private let hasShortcut: Bool
    private let activeWash = CAGradientLayer()
    private let headerHitView = GroupedFlippedView()
    private let iconShadow = NSView()
    private let iconView = NSImageView()
    private let unreadBadge = GroupedUnreadBadge()
    private let indexLabel = NSTextField(labelWithString: "")
    private(set) var windowCards: [GroupedWindowCard] = []

    var onPickApp: (() -> Void)?
    var onPickWindow: ((Int) -> Void)?
    var onCloseWindow: ((Int) -> Void)?

    private var activeState = false
    private var lockedState = false
    private var recededState = false
    private var headerHovered = false
    private var headerTracking: NSTrackingArea?

    init(
        group: SwitcherAppGroup,
        columnIndex: Int,
        layout: GroupedSwitcherLayout.Column,
        currentKey: SwitcherWindowKey?,
        images: SwitcherPreviews.Images,
        canShowImages: Bool
    ) {
        self.appPath = group.appPath
        self.columnIndex = columnIndex
        self.hasShortcut = columnIndex < 9
        super.init(frame: layout.frame)
        wantsLayer = true
        layer?.cornerRadius = 20
        layer?.cornerCurve = .continuous

        activeWash.colors = [
            NSColor.white.withAlphaComponent(0.085).cgColor,
            NSColor.white.withAlphaComponent(0.025).cgColor,
            NSColor.clear.cgColor,
        ]
        activeWash.locations = [0, 0.65, 1]
        activeWash.startPoint = CGPoint(x: 0.5, y: 0)
        activeWash.endPoint = CGPoint(x: 0.5, y: 1)
        activeWash.cornerRadius = 20
        activeWash.cornerCurve = .continuous
        activeWash.frame = bounds
        activeWash.isHidden = true
        layer?.addSublayer(activeWash)

        let headerHeight = layout.iconFrame.maxY + GroupedSwitcherLayout.headerBottomGap
        headerHitView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
        addSubview(headerHitView)

        iconShadow.frame = layout.iconFrame
        iconShadow.wantsLayer = true
        iconShadow.layer?.shadowColor = NSColor.black.cgColor
        iconShadow.layer?.shadowOpacity = 0.44
        iconShadow.layer?.shadowRadius = 10
        iconShadow.layer?.shadowOffset = CGSize(width: 0, height: 4)
        headerHitView.addSubview(iconShadow)

        iconView.frame = layout.iconFrame
        iconView.image = group.app.icon ?? NSImage(systemSymbolName: "app", accessibilityDescription: group.appName)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.toolTip = group.appName
        headerHitView.addSubview(iconView)

        headerHitView.addSubview(unreadBadge)

        if hasShortcut {
            indexLabel.stringValue = String(columnIndex + 1)
            indexLabel.font = GroupedTypography.rounded(size: 18, weight: .semibold)
            indexLabel.alignment = .left
            indexLabel.sizeToFit()
            let textSize = indexLabel.frame.size
            // 严格与 54pt 图标水平中线居中对齐
            indexLabel.frame = NSRect(
                x: 14,
                y: round(layout.numberCenterY - textSize.height / 2),
                width: ceil(textSize.width) + 4,
                height: ceil(textSize.height)
            )
            indexLabel.wantsLayer = true
            indexLabel.setAccessibilityElement(false)
            headerHitView.addSubview(indexLabel)
        } else {
            indexLabel.isHidden = true
        }

        for (row, entry) in group.entries.enumerated() where row < layout.windowFrames.count {
            let isCurrent = currentKey != nil && entry.key == currentKey
            let card = GroupedWindowCard(
                entry: entry,
                frame: layout.windowFrames[row],
                shotRect: layout.shotFrames[row],
                isCurrentWindow: isCurrent,
                windowNumber: row < 9 ? row + 1 : nil
            )
            if canShowImages, let image = entry.window?.id.flatMap({ images[$0] }) ?? entry.lastPreview {
                card.setImage(image)
            }
            card.onPick = { [weak self] in self?.onPickWindow?(row) }
            card.onClose = { [weak self] in self?.onCloseWindow?(row) }
            addSubview(card)
            windowCards.append(card)
        }

        updateState(active: false, locked: false, receded: false, selectedWindow: nil, animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setAppBadge(_ number: String?) {
        guard number != unreadBadge.number else { return }
        unreadBadge.setNumber(number)
        if number != nil {
            let iconMaxX = iconView.frame.maxX
            let iconMinY = iconView.frame.minY
            unreadBadge.setFrameOrigin(NSPoint(
                x: round(iconMaxX - unreadBadge.frame.width * 0.52),
                y: round(iconMinY - 4)
            ))
        }
    }

    func updateState(active: Bool, locked: Bool, receded: Bool, selectedWindow: Int?, animated: Bool) {
        activeState = active
        lockedState = locked
        recededState = receded

        activeWash.isHidden = !active && !locked
        if locked {
            activeWash.colors = [
                NSColor.white.withAlphaComponent(0.115).cgColor,
                NSColor.white.withAlphaComponent(0.032).cgColor,
                NSColor.clear.cgColor,
            ]
        } else {
            activeWash.colors = [
                NSColor.white.withAlphaComponent(0.085).cgColor,
                NSColor.white.withAlphaComponent(0.025).cgColor,
                NSColor.clear.cgColor,
            ]
        }

        updateIndexStyle()

        for (row, card) in windowCards.enumerated() {
            card.updateState(
                selected: active && selectedWindow == row,
                columnActive: active,
                columnLocked: locked
            )
        }

        let targetAlpha: CGFloat = receded ? 0.22 : 1.0
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = targetAlpha
            }
        } else {
            alphaValue = targetAlpha
        }
    }

    private func updateIndexStyle() {
        guard hasShortcut else { return }
        if lockedState {
            indexLabel.textColor = NSColor(srgbRed: 0.58, green: 0.77, blue: 0.99, alpha: 0.74)
            indexLabel.layer?.shadowOpacity = 0
        } else if activeState {
            // 选定配置：SF Pro Rounded 18pt Semibold，高亮纯白
            indexLabel.textColor = NSColor.white.withAlphaComponent(0.96)
            indexLabel.layer?.shadowColor = NSColor.white.cgColor
            indexLabel.layer?.shadowOpacity = 0.28
            indexLabel.layer?.shadowRadius = 8
            indexLabel.layer?.shadowOffset = .zero
        } else if headerHovered {
            indexLabel.textColor = NSColor.white.withAlphaComponent(0.72)
            indexLabel.layer?.shadowOpacity = 0
        } else {
            indexLabel.textColor = NSColor.white.withAlphaComponent(0.42)
            indexLabel.layer?.shadowOpacity = 0
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let headerTracking { headerHitView.removeTrackingArea(headerTracking) }
        let area = NSTrackingArea(
            rect: headerHitView.bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        headerHitView.addTrackingArea(area)
        headerTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        headerHovered = true
        updateIndexStyle()
    }

    override func mouseExited(with event: NSEvent) {
        headerHovered = false
        updateIndexStyle()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else { return nil }
        let local = convert(point, from: superview)
        for card in windowCards {
            if let hit = card.hitTest(local) { return hit }
        }
        return headerHitView.frame.contains(local) ? self : nil
    }
    override func mouseDown(with event: NSEvent) { onPickApp?() }
}

/// 全屏浅磨砂「按应用分组」列阵面板。与现有 SwitcherPanel 完全独立，互不影响。
final class GroupedSwitcherPanel: NSPanel {
    var onPickApp: ((Int) -> Void)?
    var onPickWindow: ((Int, Int) -> Void)?
    var onCloseWindow: ((Int, Int) -> Void)?
    var onDismissRequest: (() -> Void)?
    var onVisibleShortcutCount: ((Int) -> Void)?

    private let previews: SwitcherPreviews
    private let root = GroupedBackdropView()
    private let backdrop = NSVisualEffectView()
    private let scrimView = GroupedFlippedView()
    private let scrimLayer = CAGradientLayer()
    private let contentHost = GroupedBackdropView()

    // 顶部居中无边框浮动标题行
    private let titleLabel = NSTextField(labelWithString: "")
    private let appNameLabel = NSTextField(labelWithString: "")
    private let statusPill = NSView()
    private let statusPillLabel = NSTextField(labelWithString: "")
    private let stagePill = NSView()
    private let stagePillLabel = NSTextField(labelWithString: "")

    // 无滚动条横向导轨 + 动态左右边缘羽化遮罩
    private let railMaskContainer = GroupedFlippedView()
    private let railFadeMask = CAGradientLayer()
    private let scrollView = HorizontalRailScrollView()
    private let documentView = GroupedDocumentView()

    private var layout: GroupedSwitcherLayout?
    private var screenFrame: NSRect = .zero
    private var columns: [GroupedColumnView] = []
    private var windowCardMap: [CGWindowID: [GroupedWindowCard]] = [:]
    private var appBadges: [String: String] = [:]
    private var builtSignature: [SwitcherWindowKey] = []
    private var lastSelectedApp: Int?
    private var isDismissing = false
    private var transitionGeneration = 0

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    @objc(hasKeyAppearance) var alwaysLooksActive: Bool { true }

    init(previews: SwitcherPreviews) {
        self.previews = previews
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        animationBehavior = .none
        appearance = NSAppearance(named: .darkAqua)

        root.wantsLayer = true
        root.onBlankClick = { [weak self] in self?.onDismissRequest?() }
        contentView = root

        backdrop.material = .fullScreenUI
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.appearance = NSAppearance(named: .darkAqua)
        root.addSubview(backdrop)

        // 独立叠加全屏浅磨砂径向微暗幕，不直接向 NSVisualEffectView.layer 插入子层，避免影响系统模糊合成
        scrimView.wantsLayer = true
        scrimLayer.type = .radial
        scrimLayer.startPoint = CGPoint(x: 0.5, y: 0.44)
        scrimLayer.endPoint = CGPoint(x: 1.15, y: 1.15)
        scrimLayer.colors = [
            NSColor(srgbRed: 0.06, green: 0.07, blue: 0.10, alpha: 0.28).cgColor,
            NSColor(srgbRed: 0.035, green: 0.045, blue: 0.07, alpha: 0.48).cgColor,
        ]
        scrimView.layer?.addSublayer(scrimLayer)
        root.addSubview(scrimView)

        contentHost.wantsLayer = true
        contentHost.onBlankClick = { [weak self] in self?.onDismissRequest?() }
        root.addSubview(contentHost)

        titleLabel.font = .systemFont(ofSize: 17, weight: .medium)
        titleLabel.textColor = NSColor.white.withAlphaComponent(0.96)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.wantsLayer = true
        titleLabel.layer?.shadowColor = NSColor.black.cgColor
        titleLabel.layer?.shadowOpacity = 0.42
        titleLabel.layer?.shadowRadius = 8
        titleLabel.layer?.shadowOffset = CGSize(width: 0, height: 2)
        contentHost.addSubview(titleLabel)

        appNameLabel.font = .systemFont(ofSize: 14, weight: .regular)
        appNameLabel.textColor = NSColor.white.withAlphaComponent(0.54)
        appNameLabel.lineBreakMode = .byTruncatingTail
        appNameLabel.maximumNumberOfLines = 1
        contentHost.addSubview(appNameLabel)

        statusPill.wantsLayer = true
        statusPill.layer?.cornerRadius = 10
        statusPill.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        statusPill.isHidden = true
        statusPillLabel.font = .systemFont(ofSize: 11, weight: .medium)
        statusPillLabel.textColor = NSColor.white.withAlphaComponent(0.88)
        statusPillLabel.alignment = .center
        statusPill.addSubview(statusPillLabel)
        contentHost.addSubview(statusPill)

        stagePill.wantsLayer = true
        stagePill.layer?.cornerRadius = 10
        stagePill.layer?.borderWidth = 0.75
        stagePill.isHidden = true
        stagePillLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        stagePillLabel.textColor = NSColor(srgbRed: 0.86, green: 0.92, blue: 1.0, alpha: 1)
        stagePillLabel.alignment = .center
        stagePill.addSubview(stagePillLabel)
        contentHost.addSubview(stagePill)

        railMaskContainer.wantsLayer = true
        railFadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        railFadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        contentHost.addSubview(railMaskContainer)

        documentView.onBlankClick = { [weak self] in self?.onDismissRequest?() }
        scrollView.documentView = documentView
        scrollView.onScrollChanged = { [weak self] in self?.updateRailFadeMask() }
        railMaskContainer.addSubview(scrollView)

        setAccessibilityTitle(L("切换窗口"))
    }

    func invalidateLayout() {
        layout = nil
        builtSignature.removeAll()
        previews.endPage()
    }

    func updateApplicationBadges(_ counts: [String: String]) {
        appBadges = counts
        for col in columns {
            col.setAppBadge(col.appPath.flatMap { counts[$0] })
        }
    }

    func present(
        groups: [SwitcherAppGroup],
        state: GroupedSwitcherState,
        currentKey: SwitcherWindowKey?,
        on screen: NSScreen,
        appBadges: [String: String]
    ) {
        guard !groups.isEmpty else { showEmpty(on: screen); return }
        let full = screen.frame
        let signature = groups.flatMap { $0.entries.map(\.key) }
        let needsRebuild = layout == nil || full != screenFrame || signature != builtSignature
        let geometry = needsRebuild
            ? GroupedSwitcherLayout(groupCounts: groups.map(\.entries.count), screenSize: full.size)
            : layout!

        let keys = groups.flatMap { group in
            group.entries.compactMap { entry in
                entry.window?.id.map { SwitcherPreviews.Window(pid: entry.app.processIdentifier, id: $0) }
            }
        }
        let maxSide = max(GroupedSwitcherLayout.columnWidth, geometry.shotHeight) * 2
        self.appBadges = appBadges

        previews.present(keys, maxSize: maxSide) { [weak self] images in
            self?.draw(
                groups: groups,
                state: state,
                currentKey: currentKey,
                screenFrame: full,
                geometry: geometry,
                signature: signature,
                needsRebuild: needsRebuild,
                images: images
            )
        } refresh: { [weak self] images in
            guard let self else { return }
            for (id, image) in images {
                self.windowCardMap[id]?.forEach { $0.setImage(image) }
            }
        }
    }

    private func draw(
        groups: [SwitcherAppGroup],
        state: GroupedSwitcherState,
        currentKey: SwitcherWindowKey?,
        screenFrame: NSRect,
        geometry: GroupedSwitcherLayout,
        signature: [SwitcherWindowKey],
        needsRebuild: Bool,
        images: SwitcherPreviews.Images
    ) {
        let wasVisible = isVisible && !isDismissing
        if needsRebuild {
            let previousScrollX = self.screenFrame == screenFrame ? scrollView.contentView.bounds.origin.x : 0
            clearColumns()
            self.screenFrame = screenFrame
            self.layout = geometry
            self.builtSignature = signature
            applyScreenFrame(screenFrame, geometry: geometry)

            let canShowImages = Thumbnailer.isAuthorized
            for (colIdx, group) in groups.enumerated() where colIdx < geometry.columns.count {
                let colView = GroupedColumnView(
                    group: group,
                    columnIndex: colIdx,
                    layout: geometry.columns[colIdx],
                    currentKey: currentKey,
                    images: images,
                    canShowImages: canShowImages
                )
                colView.onPickApp = { [weak self] in self?.onPickApp?(colIdx) }
                colView.onPickWindow = { [weak self] row in self?.onPickWindow?(colIdx, row) }
                colView.onCloseWindow = { [weak self] row in self?.onCloseWindow?(colIdx, row) }
                documentView.addSubview(colView)
                columns.append(colView)
                for card in colView.windowCards {
                    if let id = card.entry.window?.id {
                        windowCardMap[id, default: []].append(card)
                    }
                }
            }
            updateApplicationBadges(appBadges)
            if previousScrollX > 0 {
                let maxX = max(0, geometry.contentSize.width - geometry.railViewport.width)
                scrollView.contentView.scroll(to: NSPoint(x: min(maxX, previousScrollX), y: 0))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }

        let locked = state.lockedAppIndex
        for (colIdx, colView) in columns.enumerated() {
            let isActive = colIdx == state.appIndex
            let isLocked = locked == colIdx
            let isReceded = locked != nil && !isLocked
            colView.updateState(
                active: isActive,
                locked: isLocked,
                receded: isReceded,
                selectedWindow: isActive ? state.windowIndex : nil,
                animated: wasVisible
            )
        }

        if groups.indices.contains(state.appIndex),
           groups[state.appIndex].entries.indices.contains(state.windowIndex) {
            let activeGroup = groups[state.appIndex]
            let activeEntry = activeGroup.entries[state.windowIndex]
            updateTitleRow(
                entry: activeEntry,
                lockedCount: locked == state.appIndex ? activeGroup.entries.count : nil,
                frame: geometry.titleFrame
            )
        }

        if let targetX = geometry.targetScrollX(forColumn: state.appIndex, currentScrollX: scrollView.contentView.bounds.origin.x) {
            scrollRail(toX: targetX, animated: wasVisible && lastSelectedApp != nil)
        }
        lastSelectedApp = state.appIndex
        updateRailFadeMask()

        let shortcutCount = locked.map { min(9, groups[$0].entries.count) } ?? min(9, groups.count)
        reveal()
        onVisibleShortcutCount?(shortcutCount)
    }

    private func applyScreenFrame(_ full: NSRect, geometry: GroupedSwitcherLayout) {
        setFrame(full, display: false)
        let bounds = NSRect(origin: .zero, size: full.size)
        root.frame = bounds
        backdrop.frame = bounds
        scrimView.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scrimLayer.frame = bounds
        CATransaction.commit()
        contentHost.frame = bounds

        railMaskContainer.frame = geometry.railViewport
        scrollView.frame = railMaskContainer.bounds
        scrollView.allowsHorizontalScroll = geometry.needsHorizontalScroll
        documentView.frame = NSRect(origin: .zero, size: geometry.contentSize)
    }

    private func updateTitleRow(entry: SwitcherEntry, lockedCount: Int?, frame: CGRect) {
        titleLabel.stringValue = entry.title
        titleLabel.sizeToFit()

        let showAppName = entry.window != nil && entry.title != entry.appName
        appNameLabel.isHidden = !showAppName
        if showAppName {
            appNameLabel.stringValue = entry.appName
            appNameLabel.sizeToFit()
        }

        let showStatus = entry.statusText != nil
        statusPill.isHidden = !showStatus
        if let tag = entry.statusText {
            statusPillLabel.stringValue = tag
            statusPillLabel.sizeToFit()
            let w = statusPillLabel.frame.width + 16
            let h: CGFloat = 20
            statusPill.setFrameSize(NSSize(width: w, height: h))
            statusPillLabel.frame = NSRect(x: 8, y: round((h - statusPillLabel.frame.height) / 2),
                                           width: statusPillLabel.frame.width, height: statusPillLabel.frame.height)
        }

        let showStage = lockedCount != nil
        stagePill.isHidden = !showStage
        if let lockedCount {
            stagePillLabel.stringValue = String(format: L("按 1–%d"), min(9, lockedCount))
            stagePillLabel.sizeToFit()
            let w = stagePillLabel.frame.width + 16
            let h: CGFloat = 20
            stagePill.setFrameSize(NSSize(width: w, height: h))
            stagePillLabel.frame = NSRect(x: 8, y: round((h - stagePillLabel.frame.height) / 2),
                                          width: stagePillLabel.frame.width, height: stagePillLabel.frame.height)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let accent = NSColor.controlAccentColor
                stagePill.layer?.backgroundColor = accent.withAlphaComponent(0.32).cgColor
                stagePill.layer?.borderColor = accent.withAlphaComponent(0.55).cgColor
            }
        }

        let gap: CGFloat = 10
        var auxWidth: CGFloat = 0
        if showAppName { auxWidth += gap + ceil(appNameLabel.frame.width) }
        if showStatus { auxWidth += gap + statusPill.frame.width }
        if showStage { auxWidth += gap + stagePill.frame.width }

        let maxTitleW = max(80, frame.width - auxWidth)
        let titleW = min(ceil(titleLabel.frame.width) + 2, maxTitleW)
        let totalW = titleW + auxWidth
        var x = frame.minX + round((frame.width - totalW) / 2)
        let midY = frame.midY

        titleLabel.frame = NSRect(x: x, y: round(midY - titleLabel.frame.height / 2),
                                  width: titleW, height: titleLabel.frame.height)
        x += titleW

        if showAppName {
            x += gap
            appNameLabel.frame = NSRect(x: x, y: round(midY - appNameLabel.frame.height / 2) + 1,
                                        width: ceil(appNameLabel.frame.width), height: appNameLabel.frame.height)
            x += ceil(appNameLabel.frame.width)
        }
        if showStatus {
            x += gap
            statusPill.setFrameOrigin(NSPoint(x: x, y: round(midY - statusPill.frame.height / 2)))
            x += statusPill.frame.width
        }
        if showStage {
            x += gap
            stagePill.setFrameOrigin(NSPoint(x: x, y: round(midY - stagePill.frame.height / 2)))
        }
    }

    private func scrollRail(toX targetX: CGFloat, animated: Bool) {
        let clip = scrollView.contentView
        let origin = NSPoint(x: targetX, y: clip.bounds.origin.y)
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                clip.animator().setBoundsOrigin(origin)
            }, completionHandler: { [weak self] in
                self?.scrollView.reflectScrolledClipView(clip)
                self?.updateRailFadeMask()
            })
        } else {
            clip.scroll(to: origin)
            scrollView.reflectScrolledClipView(clip)
            updateRailFadeMask()
        }
    }

    private func updateRailFadeMask() {
        let viewW = railMaskContainer.bounds.width
        let contentW = documentView.bounds.width
        let maxScroll = contentW - viewW
        guard maxScroll > 4, viewW > 0 else {
            railMaskContainer.layer?.mask = nil
            return
        }
        let scrollX = scrollView.contentView.bounds.origin.x
        let fadeLeft = scrollX > 6
        let fadeRight = scrollX < maxScroll - 6
        guard fadeLeft || fadeRight else {
            railMaskContainer.layer?.mask = nil
            return
        }
        let edgeRatio = min(0.14, 72 / viewW)
        let clear = NSColor.clear.cgColor
        let solid = NSColor.black.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        railFadeMask.frame = railMaskContainer.bounds
        railFadeMask.colors = [
            fadeLeft ? clear : solid,
            solid,
            solid,
            fadeRight ? clear : solid,
        ]
        railFadeMask.locations = [
            0,
            NSNumber(value: Double(fadeLeft ? edgeRatio : 0)),
            NSNumber(value: Double(fadeRight ? 1 - edgeRatio : 1)),
            1,
        ]
        railMaskContainer.layer?.mask = railFadeMask
        CATransaction.commit()
    }

    func showEmpty(on screen: NSScreen) {
        previews.endPage()
        clearColumns()
        let full = screen.frame
        screenFrame = full
        setFrame(full, display: false)
        let bounds = NSRect(origin: .zero, size: full.size)
        root.frame = bounds
        backdrop.frame = bounds
        scrimView.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scrimLayer.frame = bounds
        CATransaction.commit()
        contentHost.frame = bounds
        appNameLabel.isHidden = true
        statusPill.isHidden = true
        stagePill.isHidden = true
        titleLabel.stringValue = L("没有可切换的窗口")
        titleLabel.sizeToFit()
        titleLabel.frame = NSRect(
            x: round((bounds.width - titleLabel.frame.width) / 2),
            y: round((bounds.height - titleLabel.frame.height) / 2),
            width: titleLabel.frame.width,
            height: titleLabel.frame.height
        )
        railMaskContainer.layer?.mask = nil
        if reveal() {
            onVisibleShortcutCount?(0)
        }
    }

    private func clearColumns() {
        for col in columns { col.removeFromSuperview() }
        columns.removeAll()
        windowCardMap.removeAll()
        builtSignature.removeAll()
        lastSelectedApp = nil
    }

    @discardableResult
    private func reveal() -> Bool {
        let fromHidden = !isVisible
        guard fromHidden || isDismissing else { return false }
        isDismissing = false
        ignoresMouseEvents = false
        contentHost.setAccessibilityHidden(false)
        if fromHidden {
            alphaValue = 0
            orderFrontRegardless()
        }
        transition(showing: true, fromHidden: fromHidden)
        return true
    }

    func dismiss(animated: Bool = true) {
        previews.endPage()
        guard animated, isVisible else { finishDismissal(); return }
        guard !isDismissing else { return }
        isDismissing = true
        ignoresMouseEvents = true
        contentHost.setAccessibilityHidden(true)
        layout = nil
        builtSignature.removeAll()
        transition(showing: false)
    }

    private func transition(showing: Bool, fromHidden: Bool = false) {
        transitionGeneration += 1
        let generation = transitionGeneration
        let duration = showing ? 0.14 : 0.09
        let curve = CAMediaTimingFunction(name: showing ? .easeOut : .easeIn)
        if let layer = contentHost.layer {
            let current = layer.presentation()?.transform ?? CATransform3DIdentity
            layer.removeAnimation(forKey: "groupedScale")
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                func scaled(_ factor: CGFloat) -> CATransform3D {
                    let dx = layer.bounds.width * (0.5 - layer.anchorPoint.x) * (1 - factor)
                    let dy = layer.bounds.height * (0.5 - layer.anchorPoint.y) * (1 - factor)
                    return CATransform3DMakeAffineTransform(CGAffineTransform(a: factor, b: 0, c: 0, d: factor, tx: dx, ty: dy))
                }
                let scale = CABasicAnimation(keyPath: "transform")
                scale.fromValue = NSValue(caTransform3D: fromHidden ? scaled(1.02) : current)
                scale.toValue = NSValue(caTransform3D: showing ? CATransform3DIdentity : scaled(1.012))
                scale.duration = duration
                scale.timingFunction = curve
                scale.fillMode = .forwards
                scale.isRemovedOnCompletion = showing
                layer.add(scale, forKey: "groupedScale")
            }
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = curve
            animator().alphaValue = showing ? 1 : 0
        }, completionHandler: { [weak self] in
            guard !showing, let self, self.transitionGeneration == generation else { return }
            self.finishDismissal()
        })
    }

    private func finishDismissal() {
        transitionGeneration += 1
        if isVisible { orderOut(nil) }
        contentHost.layer?.removeAnimation(forKey: "groupedScale")
        isDismissing = false
        layout = nil
        clearColumns()
    }
}
