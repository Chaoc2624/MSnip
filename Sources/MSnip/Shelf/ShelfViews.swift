import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 高密度实用型暂存卡片（`106 × 84pt`）：
/// - 静态底图与正文独立缓存，鼠标滑过时不重采样缩略图、不重新排版正文；
/// - 字数、选中序号、边框和操作按钮在覆盖层绘制。
final class ShelfCardView: NSView, NSDraggingSource {
    static let cardSize = NSSize(width: 106, height: 84)

    let item: ShelfCardItem
    private var thumbnail: NSImage?
    private var thumbCG: CGImage?
    let needsThumbnail: Bool
    private(set) var hasLoadedThumbnail: Bool
    private let titleText: String
    private let subtitleText: String
    private let symbolName: String?
    private let textSnippet: String?
    private let canOCR: Bool
    private let isFileNonImage: Bool
    private let overlayView = GeekCustomDrawView(frame: NSRect(origin: .zero, size: ShelfCardView.cardSize), flipped: true, passThrough: true)
    private var isCardHovered = false
    private var hoveredBtnTag: Int?

    weak var controller: ShelfPanelController?

    var selectionOrder: Int? { didSet { if oldValue != selectionOrder { overlayView.needsDisplay = true } } }
    private var dragStartPoint: NSPoint?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(item: ShelfCardItem, thumbnail: NSImage?, title: String, subtitle: String, symbol: String?, textSnippet: String?, canOCR: Bool, isFileNonImage: Bool, needsThumbnail: Bool) {
        self.item = item; self.thumbnail = thumbnail
        self.thumbCG = thumbnail?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        self.needsThumbnail = needsThumbnail
        self.hasLoadedThumbnail = (thumbnail != nil) || !needsThumbnail
        self.titleText = title; self.subtitleText = subtitle; self.symbolName = symbol
        // 五行预览只排版开头一小段。字数、复制、贴图和拖出仍使用完整原文。
        self.textSnippet = textSnippet.map { String($0.prefix(256)) }
        self.canOCR = canOCR; self.isFileNonImage = isFileNonImage
        super.init(frame: NSRect(origin: .zero, size: Self.cardSize))
        self.wantsLayer = true; self.layerContentsRedrawPolicy = .onSetNeedsDisplay
        overlayView.wantsLayer = true; overlayView.layerContentsRedrawPolicy = .onSetNeedsDisplay
        overlayView.onDraw = { [weak self] _, ctx, b in self?.drawOverlay(in: ctx, bounds: b) }
        addSubview(overlayView)
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    func setThumbnail(_ image: NSImage?) {
        hasLoadedThumbnail = true
        let nextCG = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        guard thumbnail !== image || thumbCG !== nextCG else { return }
        thumbnail = image
        thumbCG = nextCG
        needsDisplay = true
    }

    private func setOverlayHover(active: Bool, btnTag: Int?) {
        guard isCardHovered != active || hoveredBtnTag != btnTag else { return }
        isCardHovered = active; hoveredBtnTag = btnTag
        overlayView.needsDisplay = true
    }

    func clearHover() { setOverlayHover(active: false, btnTag: nil); toolTip = nil }

    func updateHover(at localPoint: CGPoint) {
        guard bounds.contains(localPoint) else { clearHover(); return }
        controller?.setActiveHoveredCard(self)
        let hit = actionSlots().slots.first(where: { $0.rect.contains(localPoint) })?.tag
        setOverlayHover(active: true, btnTag: hit)
        switch hit {
        case 3:  toolTip = L("标注与编辑")
        case 0:  toolTip = isFileNonImage ? L("在访达中显示") : L("贴图到桌面")
        case 1:  toolTip = L("提取文字 (OCR)")
        case 2:  toolTip = L("从暂存架移除")
        default: toolTip = nil
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override func mouseEntered(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) { clearHover() }

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.control, .command, .option]) == .control, canOCR {
            dragStartPoint = nil
            controller?.handlePreview(item)
            return
        }
        let p = convert(event.locationInWindow, from: nil)
        if let hit = actionSlots().slots.first(where: { $0.rect.contains(p) }) {
            switch hit.tag {
            case 3: controller?.handleEdit(item)
            case 0: controller?.handlePin(item)
            case 1: controller?.handleOCR(item)
            case 2: controller?.handleRemove(item)
            default: break
            }
            return
        }
        dragStartPoint = p
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStartPoint else { return }
        let cur = convert(event.locationInWindow, from: nil)
        guard hypot(cur.x - start.x, cur.y - start.y) >= 5.0 else { return }
        dragStartPoint = nil
        guard let writer = controller?.pasteboardWriter(for: item) else { return }
        let di = NSDraggingItem(pasteboardWriter: writer)
        let dragImg = thumbnail ?? NSImage(size: NSSize(width: 64, height: 46))
        di.setDraggingFrame(NSRect(x: cur.x - 32, y: cur.y - 23, width: 64, height: 46), contents: dragImg)
        beginDraggingSession(with: [di], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStartPoint != nil else { return }
        dragStartPoint = nil
        if event.modifierFlags.contains(.command) { controller?.toggleSelection(for: item); return }
        if event.clickCount == 2, canOCR { controller?.handlePreview(item); return }
        controller?.handleCopy(item)
    }

    override func rightMouseDown(with event: NSEvent) {
        dragStartPoint = nil
        if canOCR {
            controller?.handlePreview(item)
        } else if let controller {
            controller.handleContextMenu(item, with: event)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .generic]
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let cardR = bounds.insetBy(dx: 0.5, dy: 0.5)
        ctx.saveGState()
        let bg: NSColor = (textSnippet != nil)
            ? (isDark ? MSnipUITheme.rgba(0x363329F0) : MSnipUITheme.rgba(0xFCF9EDFA))
            : (isDark ? NSColor(white: 0.16, alpha: 0.94) : NSColor(white: 0.96, alpha: 0.98))
        ctx.drawRoundedRect(cardR, radius: 8.5, fill: bg.cgColor,
                            stroke: (isDark ? MSnipUITheme.rgba(0xFFFFFF1C) : MSnipUITheme.rgba(0x0000001A)).cgColor, lineWidth: 0.8)
        ctx.restoreGState()

        if let textSnippet {
            drawTextCard(textSnippet, in: ctx, dark: isDark)
            return
        }

        let mediaR = CGRect(x: 3.5, y: 3.5, width: bounds.width - 7, height: 61)
        let mediaClip = CGPath(roundedRect: mediaR, cornerWidth: 5.5, cornerHeight: 5.5, transform: nil)
        ctx.saveGState()
        ctx.addPath(mediaClip); ctx.clip()
        ctx.setFillColor((isDark ? NSColor(white: 0.10, alpha: 1) : NSColor(white: 0.91, alpha: 1)).cgColor)
        ctx.fill(mediaR)
        if let cg = thumbCG {
            let iw = max(1, CGFloat(cg.width)), ih = max(1, CGFloat(cg.height))
            let sc = max(mediaR.width / iw, mediaR.height / ih)
            let dw = iw * sc, dh = ih * sc
            let dst = CGRect(x: mediaR.midX - dw * 0.5, y: mediaR.midY - dh * 0.5, width: dw, height: dh)
            ctx.saveGState()
            ctx.translateBy(x: 0, y: dst.minY + dst.maxY); ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .medium; ctx.draw(cg, in: dst)
            ctx.restoreGState()
        } else if let sym = symbolName {
            GeekTheme.drawSymbol(sym, pointSize: 20, weight: .regular, in: mediaR, alpha: 0.82, tint: GeekTheme.inkSecondary)
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor((isDark ? MSnipUITheme.rgba(0xFFFFFF1A) : MSnipUITheme.rgba(0x00000017)).cgColor)
        ctx.setLineWidth(0.6); ctx.addPath(mediaClip); ctx.strokePath()
        ctx.restoreGState()

        let footY: CGFloat = 67.5
        let metaFont = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .regular)
        let metaW = min(50.0, ceil(GeekTheme.measureTextWidth(subtitleText, font: metaFont)))
        let titleW = max(24.0, bounds.width - 12.0 - metaW - 4.0)
        GeekTheme.drawText(titleText, in: CGRect(x: 5.5, y: footY - 0.5, width: titleW, height: 13), font: .systemFont(ofSize: 9.8, weight: .medium), color: GeekTheme.inkPrimary)
        GeekTheme.drawText(subtitleText, in: CGRect(x: bounds.width - 5.5 - metaW, y: footY, width: metaW, height: 12), font: metaFont, color: GeekTheme.inkMuted, align: .right)
    }

    private func drawTextCard(_ snippet: String, in ctx: CGContext, dark: Bool) {
        let tint = MSnipUITheme.rgba(dark ? 0xE8C27AE0 : 0x986315EF)
        GeekTheme.drawSymbol("doc.text", pointSize: 8.5, weight: .semibold,
                             in: CGRect(x: 7.5, y: 6.5, width: 10, height: 10), alpha: 0.98, tint: tint)
        GeekTheme.drawText(L("文本"), in: CGRect(x: 22, y: 5, width: 24, height: 13),
                           font: .systemFont(ofSize: 8.7, weight: .semibold), color: tint)
        let lineHeight: CGFloat = 11.5
        let body = CGRect(x: 8, y: 22, width: bounds.width - 16, height: ceil(5 * lineHeight))
        ctx.setFillColor(MSnipUITheme.rgba(dark ? 0xE8C27A40 : 0xBE914846).cgColor)
        ctx.fill(CGRect(x: body.minX, y: 19, width: body.width, height: 0.5))

        let ink = MSnipUITheme.rgba(dark ? 0xF2EFE6FF : 0x2E2B26FF)
        let large = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        if !snippet.contains(where: \.isNewline), GeekTheme.measureTextWidth(snippet, font: large) <= body.width {
            GeekTheme.drawText(snippet, in: body.offsetBy(dx: 0, dy: -2), font: large, color: ink, align: .center)
            return
        }
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        style.lineBreakMode = .byWordWrapping
        (snippet as NSString).draw(with: body, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                   attributes: [.font: NSFont.systemFont(ofSize: 9.2), .foregroundColor: ink, .paragraphStyle: style])
    }

    private func actionSlots() -> (pill: CGRect, slots: [(tag: Int, rect: CGRect, sym: String, danger: Bool)]) {
        var defs: [(Int, String, Bool)] = []
        if canOCR { defs.append((3, "pencil", false)) }
        defs.append((0, isFileNonImage ? "folder" : "pin", false))
        if canOCR { defs.append((1, "text.viewfinder", false)) }
        defs.append((2, "xmark", true))
        let slotW: CGFloat = 18, slotH: CGFloat = 18, padX: CGFloat = 2
        let pillW = CGFloat(defs.count) * slotW + padX * 2
        let pill = CGRect(x: bounds.width - 4 - pillW, y: textSnippet == nil ? 5 : 2, width: pillW, height: slotH + 2)
        var slots: [(Int, CGRect, String, Bool)] = []
        var x = pill.minX + padX
        for (tag, sym, danger) in defs {
            slots.append((tag, CGRect(x: x, y: pill.minY + 1, width: slotW, height: slotH), sym, danger))
            x += slotW
        }
        return (pill, slots)
    }

    private func drawOverlay(in ctx: CGContext, bounds: CGRect) {
        // 悬停时用操作按钮替换字数，正文保持不动。
        if textSnippet != nil && !isCardHovered {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            GeekTheme.drawText(subtitleText, in: CGRect(x: 46, y: 5, width: bounds.width - 54, height: 13),
                               font: .monospacedDigitSystemFont(ofSize: 8.5, weight: .regular),
                               color: MSnipUITheme.rgba(dark ? 0xC8BEA9FF : 0x837B6AFF), align: .right)
        }
        guard isCardHovered || selectionOrder != nil else { return }
        let cardR = bounds.insetBy(dx: 0.7, dy: 0.7)
        ctx.saveGState()
        ctx.drawRoundedRect(
            cardR, radius: 8.5,
            fill: isCardHovered ? MSnipUITheme.rgba(GeekTheme.isDark ? 0xFFFFFF0B : 0xFFFFFF4C).cgColor : nil,
            stroke: GeekTheme.accent.cgColor,
            lineWidth: selectionOrder != nil ? 1.8 : 1.45
        )
        ctx.restoreGState()

        if let order = selectionOrder {
            let badge = textSnippet == nil ? CGRect(x: 5, y: 5, width: 17, height: 17)
                                           : CGRect(x: 4.5, y: 3.5, width: 16, height: 16)
            ctx.saveGState()
            ctx.setFillColor(GeekTheme.accent.cgColor); ctx.fillEllipse(in: badge)
            GeekTheme.drawText("\(order)", in: badge, font: .monospacedDigitSystemFont(ofSize: 9.5, weight: .bold), color: .white, align: .center)
            ctx.restoreGState()
        }

        if isCardHovered {
            let (pill, slots) = actionSlots()
            ctx.saveGState()
            ctx.drawRoundedRect(pill, radius: 6, fill: MSnipUITheme.rgba(0x14171FD1).cgColor,
                                stroke: MSnipUITheme.rgba(0xFFFFFF33).cgColor, lineWidth: 0.6)
            for btn in slots {
                if hoveredBtnTag == btn.tag {
                    ctx.fillRoundedRect(btn.rect.insetBy(dx: 0.5, dy: 0.5), radius: 4.5,
                                        color: (btn.danger ? NSColor.systemRed : GeekTheme.accent).withAlphaComponent(0.94).cgColor)
                }
                ToolbarView.drawSymbol(btn.sym, in: btn.rect.insetBy(dx: 1.5, dy: 1.5), alpha: 0.98, tint: .white)
            }
            ctx.restoreGState()
        }
    }
}

/// 支持「普通鼠标上下滚轮直接左右滚动 + 触控板双指横向轻扫 + 一键平滑翻页」或滚轮透传的滚动容器
final class ShelfHorizontalScrollView: NSScrollView {
    var onScrollOffsetChanged: (() -> Void)?
    var convertsVerticalWheelToHorizontal = true
    var forwardsScrollWheelToParent = false

    override func scrollWheel(with event: NSEvent) {
        if forwardsScrollWheelToParent {
            nextResponder?.scrollWheel(with: event)
            return
        }
        guard convertsVerticalWheelToHorizontal else { super.scrollWheel(with: event); return }
        guard let doc = documentView else { super.scrollWheel(with: event); return }
        let maxX = max(0, doc.frame.width - contentView.bounds.width)
        guard maxX > 0.5 else { return }
        if event.hasPreciseScrollingDeltas && abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            super.scrollWheel(with: event); onScrollOffsetChanged?(); return
        }
        let nextX = ShelfTriggerGeometry.nextHorizontalScrollX(
            currentX: contentView.bounds.origin.x, maxX: maxX,
            deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY, hasPreciseDeltas: event.hasPreciseScrollingDeltas
        )
        contentView.scroll(to: NSPoint(x: nextX, y: 0))
        reflectScrolledClipView(contentView); onScrollOffsetChanged?()
    }

    func scrollBy(deltaX: CGFloat) {
        guard let doc = documentView else { return }
        let maxX = max(0, doc.frame.width - contentView.bounds.width)
        guard maxX > 0.5 else { return }
        let targetX = min(max(0, contentView.bounds.origin.x + deltaX), maxX)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18; ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            contentView.animator().setBoundsOrigin(NSPoint(x: targetX, y: 0))
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reflectScrolledClipView(self.contentView); self.onScrollOffsetChanged?()
            }
        })
    }
}

// MARK: - 暂存架顶栏与卡片操作控件

/// 顶部暂存条控制栏：单行态居右竖排，展开态自动切换为顶栏横排（左 4 过滤胶囊 + 右核心操作），复用全部绘制与状态机
final class ShelfActionRailView: NSView {
    var itemCount: Int = 0 { didSet { if oldValue != itemCount { needsDisplay = true } } }
    var selectedCount: Int = 0 { didSet { if oldValue != selectedCount { needsDisplay = true } } }
    var isPinned: Bool = false { didSet { if oldValue != isPinned { needsDisplay = true } } }
    var isExpanded: Bool = false { didSet { if oldValue != isExpanded { hoveredTag = -1; pressedTag = -1; needsDisplay = true } } }
    var activeFilter: ShelfFilterKind = .all { didSet { if oldValue != activeFilter { needsDisplay = true } } }
    var filterCounts: ShelfFilterCounts = ShelfFilterCounts(all: 0) { didSet { needsDisplay = true } }

    weak var controller: ShelfPanelController?

    // tag: 0...3 = filter, 4 = expand/collapse, 5 = pin, 6 = close, 7 = clipboard, 8 = collage
    private var hoveredTag: Int = -1 { didSet { if oldValue != hoveredTag { needsDisplay = true; syncToolTip() } } }
    private var pressedTag: Int = -1 { didSet { if oldValue != pressedTag { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func slotRects() -> [CGRect] {
        var rects = Array(repeating: CGRect.zero, count: 9)
        let w = bounds.width
        if !isExpanded {
            rects[6] = CGRect(x: w - 21, y: 0, width: 21, height: 21)
            rects[5] = CGRect(x: w - 44, y: 0, width: 21, height: 21)
            rects[4] = CGRect(x: w - 67, y: 0, width: 21, height: 21)
            rects[7] = CGRect(x: 0, y: 27, width: w, height: 25)
            rects[8] = CGRect(x: 0, y: 57, width: w, height: 25)
            return rects
        }
        let pillH: CGFloat = 24, pillY = round((bounds.height - pillH) * 0.5)
        var rx = w - 10
        rx -= 24; rects[6] = CGRect(x: rx, y: pillY, width: 24, height: pillH); rx -= 28
        rects[4] = CGRect(x: rx, y: pillY, width: 24, height: pillH); rx -= 28
        rects[5] = CGRect(x: rx, y: pillY, width: 24, height: pillH); rx -= 6
        let en = MSnipL10n.usesEnglish
        let cw: CGFloat = selectedCount > 0 ? (en ? 92 : 76) : (en ? 76 : 62)
        rx -= cw; rects[8] = CGRect(x: rx, y: pillY, width: cw, height: pillH); rx -= 6
        let clipW: CGFloat = en ? 84 : 68
        rx -= clipW; rects[7] = CGRect(x: rx, y: pillY, width: clipW, height: pillH)
        let maxR = rx - 10, font = NSFont.systemFont(ofSize: 11.0, weight: .medium)
        var lx: CGFloat = 12
        for raw in 0..<4 {
            let k = ShelfFilterKind(rawValue: raw)!
            let fw = min(ceil(GeekTheme.measureTextWidth("\(k.title) \(filterCounts[k])", font: font)) + 16, maxR - lx)
            if fw < 28 { break }
            rects[raw] = CGRect(x: lx, y: pillY, width: fw, height: pillH); lx += fw + 6
        }
        return rects
    }

    private var collageLabel: String { selectedCount > 0 ? L("拼图 (%@)", selectedCount) : L("拼图") }

    private func hitTag(at pt: CGPoint) -> Int {
        let rects = slotRects()
        for tag in 0..<9 where !rects[tag].isEmpty && rects[tag].contains(pt) { return tag }
        return -1
    }

    override func resetCursorRects() {
        for r in slotRects() where !r.isEmpty { addCursorRect(r, cursor: .pointingHand) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override func mouseMoved(with event: NSEvent) {
        hoveredTag = hitTag(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) { hoveredTag = -1; pressedTag = -1 }

    func clearHover() {
        if hoveredTag >= 0 { hoveredTag = -1 }
    }

    func syncHover(atWindowPoint winPt: CGPoint) {
        let lp = convert(winPt, from: nil)
        hoveredTag = bounds.contains(lp) ? hitTag(at: lp) : -1
    }

    override func mouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        pressedTag = hitTag(at: convert(event.locationInWindow, from: nil))
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { FloatingTooltipHUD.hide(for: self) }
    }

    override func mouseUp(with event: NSEvent) {
        let up = hitTag(at: convert(event.locationInWindow, from: nil))
        let fire = (up >= 0 && up == pressedTag) ? up : -1
        pressedTag = -1
        if let kind = ShelfFilterKind(rawValue: fire) { controller?.selectFilter(kind); return }
        switch fire {
        case 4: controller?.setExpanded(!(controller?.isExpanded ?? false), animated: true)
        case 5: controller?.togglePinnedOpen()
        case 6: controller?.isPinnedOpen = false; isPinned = false; controller?.hide(manual: true)
        case 7: controller?.addFromClipboard()
        case 8: controller?.triggerCollageStudio()
        default: break
        }
    }

    private func syncToolTip() {
        guard hoveredTag >= 4, hoveredTag < 9 else { FloatingTooltipHUD.hide(for: self); return }
        let anchor = slotRects()[hoveredTag]
        guard !anchor.isEmpty else { FloatingTooltipHUD.hide(for: self); return }
        let tip: String
        switch hoveredTag {
        case 4: tip = isExpanded ? L("收起") : L("展开")
        case 5: tip = isPinned ? L("取消钉住（离开后自动收起）") : L("钉住暂存架保持展开")
        case 6: tip = L("收起暂存架 (Esc)")
        case 7: tip = L("将当前剪贴板图片、文件或文本加入暂存架")
        case 8: tip = L("打开多图拼接窗口（⌘+点击卡片可先自选顺序）")
        default: return
        }
        FloatingTooltipHUD.show(tip, anchorRectInView: anchor, of: self)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let isDark = GeekTheme.isDark
        let collageTitle = collageLabel

        if !isExpanded {
            GeekTheme.drawText(
                L("%@ 项", itemCount),
                in: CGRect(x: 1, y: 1, width: max(20, bounds.width - 70), height: 19),
                font: .monospacedDigitSystemFont(ofSize: 11.2, weight: .semibold),
                color: isDark ? MSnipUITheme.rgba(0xFFFFFFC2) : NSColor(white: 0.24, alpha: 0.88)
            )
        }

        let rects = slotRects()
        for tag in 0..<9 where !rects[tag].isEmpty {
            let r = rects[tag], hov = (hoveredTag == tag), prs = (pressedTag == tag)
            if tag <= 3 {
                let kind = ShelfFilterKind(rawValue: tag)!
                Self.drawRowButton(in: ctx, rect: r, symbol: nil, title: "\(kind.title) \(filterCounts[kind])",
                                   accented: kind == activeFilter, hovered: hov, pressed: prs, isDark: isDark)
            } else if tag <= 6 {
                let sym = tag == 4 ? (isExpanded ? "chevron.up" : "square.grid.2x2") : (tag == 5 ? (isPinned ? "pin.fill" : "pin") : "xmark")
                Self.drawIconButton(in: ctx, rect: r, symbol: sym, active: tag == 5 && isPinned, hovered: hov, pressed: prs, danger: tag == 6, isDark: isDark)
            } else {
                Self.drawRowButton(in: ctx, rect: r, symbol: tag == 7 ? "plus.square.on.square" : "rectangle.split.2x2",
                                   title: tag == 7 ? L("剪贴板") : collageTitle, accented: tag == 8 && selectedCount >= 2,
                                   hovered: hov, pressed: prs, isDark: isDark)
            }
        }

        if isExpanded {
            ctx.setFillColor((isDark ? MSnipUITheme.rgba(0xFFFFFF18) : MSnipUITheme.rgba(0x00000012)).cgColor)
            ctx.fill(CGRect(x: 10, y: bounds.height - 1, width: max(0, bounds.width - 20), height: 1))
        }
    }

    static func drawIconButton(
        in ctx: CGContext, rect r: CGRect, symbol: String,
        active: Bool, hovered: Bool, pressed: Bool, danger: Bool, isDark: Bool
    ) {
        if active || hovered || pressed {
            let fill: NSColor
            if active {
                fill = GeekTheme.accent.withAlphaComponent(pressed ? 0.95 : 0.88)
            } else if danger && hovered {
                fill = NSColor.systemRed.withAlphaComponent(pressed ? 0.24 : 0.14)
            } else {
                fill = isDark
                    ? NSColor.white.withAlphaComponent(pressed ? 0.18 : 0.11)
                    : NSColor.black.withAlphaComponent(pressed ? 0.12 : 0.065)
            }
            ctx.fillRoundedRect(r, radius: 6, color: fill.cgColor)
        }
        let tint: NSColor = active
            ? .white
            : (danger && hovered ? .systemRed : (isDark ? MSnipUITheme.rgba(0xFFFFFFCC) : NSColor(white: 0.22, alpha: 0.86)))
        GeekTheme.drawSymbol(symbol, pointSize: 10.5, weight: .semibold, in: r, alpha: 0.96, tint: tint)
    }

    static func drawRowButton(
        in ctx: CGContext, rect r: CGRect, symbol: String?, title: String,
        accented: Bool, hovered: Bool, pressed: Bool, isDark: Bool
    ) {
        let fill: NSColor, stroke: NSColor, fg: NSColor
        if accented {
            fill = GeekTheme.accent.withAlphaComponent(pressed ? 0.96 : (hovered ? 0.92 : 0.86))
            stroke = GeekTheme.accent.withAlphaComponent(0.95)
            fg = .white
        } else {
            let base: NSColor = isDark ? .white : .black
            fill = base.withAlphaComponent(pressed ? 0.14 : (hovered ? 0.10 : 0.06))
            stroke = base.withAlphaComponent(hovered ? 0.16 : 0.09)
            fg = isDark ? MSnipUITheme.rgba(0xFFFFFFEB) : NSColor(white: 0.14, alpha: 0.94)
        }
        ctx.drawRoundedRect(r.insetBy(dx: 0.5, dy: 0.5), radius: symbol == nil ? 12 : 7, fill: fill.cgColor, stroke: stroke.cgColor, lineWidth: 0.75)
        if let symbol {
            let iconR = CGRect(x: r.minX + 7, y: r.minY, width: 13, height: r.height)
            GeekTheme.drawSymbol(symbol, pointSize: 10.8, weight: .medium, in: iconR, alpha: accented ? 0.96 : 0.82, tint: fg)
            GeekTheme.drawText(title, in: CGRect(x: iconR.maxX + 5, y: r.minY, width: r.maxX - iconR.maxX - 9, height: r.height),
                               font: .systemFont(ofSize: 11.2, weight: .medium), color: fg)
        } else {
            GeekTheme.drawText(title, in: r, font: .systemFont(ofSize: 11.0, weight: .medium), color: fg, align: .center)
        }
    }
}
