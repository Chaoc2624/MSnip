import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 顶部暂存架双态展开（单行快取 ⇄ 顶边锁死多行网格）、3px 迷你进度条、筛选/日期分组与可见区懒加载扩展
extension ShelfPanelController {
    func setExpanded(_ expanded: Bool, animated: Bool, overrideItems: [ShelfCardItem]? = nil) {
        guard isExpanded != expanded else { return }
        isExpanded = expanded
        if expanded { edgeWatcher.ensureEscMonitorForExpanded() } else { activeFilter = .all }
        applyExpandedState(overrideItems ?? store.mergedItems(historyRing: historyRing), animated: animated)
    }

    func selectFilter(_ filter: ShelfFilterKind) {
        guard activeFilter != filter else { return }
        activeFilter = filter
        railView?.activeFilter = filter
        guard isExpanded else { return }
        applyExpandedState(cachedAllItems.isEmpty ? store.mergedItems(historyRing: historyRing) : cachedAllItems, animated: false)
    }

    private func applyExpandedState(_ items: [ShelfCardItem], animated: Bool) {
        railView?.isExpanded = isExpanded; railView?.activeFilter = activeFilter
        cachedAllItems = items
        guard let panel, let scr = NSScreen.screens.first(where: { activeScreenFrame == $0.frame }) ?? screenUnderCursor() else {
            populateCards(items); return
        }
        let targetRect = computePanelFrame(for: items, on: scr, anchorTopY: panel.frame.maxY)
        let animate = animated && isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        layoutPanel(in: animate ? panel.frame : targetRect, targetSize: targetRect.size)
        populateCards(items)
        if animate {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18; ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(targetRect, display: true)
            }
        }
    }

    func resetExpandedState() { isExpanded = false; activeFilter = .all; gridPlan = .empty }

    @objc func onGridScrollBoundsChanged() {
        loadVisibleThumbnails(); syncHoverWithCurrentMouse()
    }

    func togglePinnedOpen() {
        isPinnedOpen.toggle(); railView?.isPinned = isPinnedOpen
        if isPinnedOpen {
            edgeWatcher.stopTransientTimers(); endInteractiveActivity(); stopVisibleHoverMonitors()
            if isExpanded { edgeWatcher.ensureEscMonitorForExpanded() }
        } else if triggerMode != .alwaysShown {
            edgeWatcher.startAutoHideWatch(peekDuration: 0, fromHotkey: false); startVisibleHoverMonitors()
        }
    }

    /// 先调窗口，再按内容区排版。根视图和材质层由 AppKit 自动伸缩，提前手动设宽会重复加上宽度差。
    func layoutPanel(in rect: NSRect, targetSize: NSSize? = nil) {
        guard let panel, let rootView else { return }
        if panel.frame != rect { panel.setFrame(rect, display: false) }
        let size = targetSize ?? rootView.bounds.size
        let w = size.width, h = size.height

        if isExpanded {
            rootView.dividerX = 0; rootView.miniBarRect = .zero; rootView.miniThumbRect = .zero
            scrollView?.isHidden = true; leftNavBtn?.isHidden = true; rightNavBtn?.isHidden = true
            railView?.frame = NSRect(x: 0, y: 0, width: w, height: ShelfGridMetrics.headerHeight)
            let bodyY = ShelfGridMetrics.headerHeight
            let bodyH = max(40.0, h - bodyY - ShelfGridMetrics.bottomHandleHeight)
            gridScrollView?.isHidden = false
            gridScrollView?.frame = NSRect(x: 0, y: bodyY, width: w, height: bodyH)
            rootView.handleRect = CGRect(x: round((w - 64) * 0.5), y: h - ShelfGridMetrics.bottomHandleHeight, width: 64, height: ShelfGridMetrics.bottomHandleHeight)
        } else {
            gridScrollView?.isHidden = true; scrollView?.isHidden = false
            let railX = w - Self.railWidth
            rootView.dividerX = railX
            railView?.frame = NSRect(x: railX + 9, y: 6, width: Self.railWidth - 18, height: h - 14)
            leftNavBtn?.frame = NSRect(x: 3, y: 4, width: 22, height: h - 14)
            rightNavBtn?.frame = NSRect(x: railX - 25, y: 4, width: 22, height: h - 14)
            let overflow = !(leftNavBtn?.isHidden ?? true) || !(rightNavBtn?.isHidden ?? true)
            let inset: CGFloat = overflow ? 27 : 8, scrollW = max(60, railX - inset * 2)
            scrollView?.frame = NSRect(x: inset, y: 4, width: scrollW, height: ShelfCardView.cardSize.height)
            rootView.miniBarRect = overflow ? CGRect(x: inset, y: 88, width: scrollW, height: 4.5) : .zero
            rootView.handleRect = CGRect(x: round((w - 56) * 0.5), y: h - 6, width: 56, height: 6)
        }
        if let el = emptyLabel {
            el.stringValue = isExpanded ? L("暂无匹配条目") : L("可拖入图片、文件或文字")
            let ex: CGFloat = isExpanded ? 16 : 14
            let ew = max(60, (isExpanded ? w : w - Self.railWidth) - ex * 2)
            let cy = isExpanded ? (ShelfGridMetrics.headerHeight + max(40, h - ShelfGridMetrics.headerHeight - ShelfGridMetrics.bottomHandleHeight) * 0.5) : ((h - 6) * 0.5)
            GeekTheme.placeCentered(el, x: ex, width: ew, centerY: cy)
        }
        rootView.needsDisplay = true
    }

    func updateScrollNavButtons() {
        guard !isExpanded, let sv = scrollView, let doc = sv.documentView, let root = rootView else { return }
        let railX = root.dividerX
        let overflow = doc.frame.width > (railX - 16) + 2
        let inset: CGFloat = overflow ? 27 : 8, scrollW = max(60, railX - inset * 2)
        sv.frame = NSRect(x: inset, y: 4, width: scrollW, height: ShelfCardView.cardSize.height)
        root.miniBarRect = overflow ? CGRect(x: inset, y: 88, width: scrollW, height: 4.5) : .zero
        let maxX = max(0, doc.frame.width - sv.contentView.bounds.width), curX = sv.contentView.bounds.origin.x
        leftNavBtn?.isHidden = !overflow; rightNavBtn?.isHidden = !overflow
        leftNavBtn?.isControlEnabled = curX > 2; rightNavBtn?.isControlEnabled = curX < maxX - 2
        root.miniThumbRect = overflow ? (ShelfGridMetrics.miniScrollThumbRect(
            viewportWidth: sv.contentView.bounds.width, contentWidth: doc.frame.width,
            scrollX: curX, trackWidth: root.miniBarRect.width
        ) ?? .zero) : .zero
        root.needsDisplay = true
        loadVisibleThumbnails()
    }

    private func filterAndCount(_ items: [ShelfCardItem]) -> (ShelfFilterCounts, [ShelfCardItem]) {
        var counts = ShelfFilterCounts(all: items.count)
        var filtered: [ShelfCardItem] = []
        for item in items {
            let isH: Bool, ext: String?, pin: Bool
            switch item {
            case .history(let e): isH = true; ext = nil; pin = historyRing.isKeptOnShelf(e.id)
            case .custom(let c):
                isH = false; pin = false
                ext = (c.kind == .file) ? c.filePath.map { URL(fileURLWithPath: $0).pathExtension } : nil
            }
            if ShelfFilterKind.matches(filter: .screenshots, isHistory: isH, fileExtension: ext, isPinned: pin) { counts.screenshots += 1 }
            if ShelfFilterKind.matches(filter: .recordings, isHistory: isH, fileExtension: ext, isPinned: pin) { counts.recordings += 1 }
            if pin { counts.pinned += 1 }
            if ShelfFilterKind.matches(filter: activeFilter, isHistory: isH, fileExtension: ext, isPinned: pin) { filtered.append(item) }
        }
        return (counts, filtered)
    }

    func buildGridPlan(for items: [ShelfCardItem], width: CGFloat) -> ([ShelfCardItem], ShelfGridPlan) {
        let (_, filtered) = filterAndCount(items)
        return (filtered, layoutGrid(filtered, width: width))
    }

    private func layoutGrid(_ items: [ShelfCardItem], width: CGFloat) -> ShelfGridPlan {
        var dates: [Date] = []; dates.reserveCapacity(items.count)
        for it in items { dates.append(it.createdAt) }
        return ShelfGridMetrics.layoutGrid(dates: dates, now: Date(), calendar: .current, contentWidth: width, cardSize: ShelfCardView.cardSize)
    }

    func populateCards(_ items: [ShelfCardItem]) {
        cachedAllItems = items
        activeHoveredCard = nil
        if !selectedItemIDs.isEmpty {
            for i in selectedItemIDs.indices.reversed() {
                if !items.contains(where: { $0.id == selectedItemIDs[i] }) { selectedItemIDs.remove(at: i) }
            }
        }
        let (counts, filtered) = filterAndCount(items)
        railView?.itemCount = items.count; railView?.selectedCount = selectedItemIDs.count
        railView?.isPinned = isPinnedOpen; railView?.isExpanded = isExpanded
        railView?.filterCounts = counts; railView?.activeFilter = activeFilter

        stripView?.subviews = []
        gridDocView?.subviews = []

        let tf = DateFormatter(); tf.dateFormat = "HH:mm"
        let cardW = ShelfCardView.cardSize.width, cardH = ShelfCardView.cardSize.height
        let container: NSView?, sourceItems: [ShelfCardItem], order: [Int]?
        if isExpanded {
            guard let gridDocView, let gridScrollView else { return }
            let contentW = max(cardW + 24.0, gridScrollView.bounds.width)
            let plan = layoutGrid(filtered, width: contentW)
            gridPlan = plan
            gridDocView.frame = NSRect(x: 0, y: 0, width: contentW, height: max(gridScrollView.bounds.height, plan.contentHeight))
            sourceItems = filtered; order = plan.itemIndices; container = gridDocView
        } else {
            gridPlan = .empty
            guard let stripView, let scrollView else { return }
            let totalW = items.isEmpty ? 0 : CGFloat(items.count) * (cardW + Self.cardGap) - Self.cardGap
            stripView.frame = NSRect(x: 0, y: 0, width: max(scrollView.bounds.width, totalW), height: cardH)
            sourceItems = items; order = nil; container = stripView
        }
        let count = order?.count ?? sourceItems.count
        emptyLabel?.isHidden = count > 0
        if let container {
            for i in 0..<count {
                let item = sourceItems[order?[i] ?? i]
                let card = buildCardView(for: item, timeFormatter: tf)
                card.selectionOrder = selectedItemIDs.firstIndex(of: item.id).map { $0 + 1 }
                card.frame = isExpanded ? gridPlan.frames[i] : NSRect(x: CGFloat(i) * (cardW + Self.cardGap), y: 0, width: cardW, height: cardH)
                container.addSubview(card)
            }
            if isExpanded { container.needsDisplay = true } else { updateScrollNavButtons() }
        }
        loadVisibleThumbnails()
        if isVisible { syncHoverWithCurrentMouse() }
    }

    func loadVisibleThumbnails() {
        guard let views = (isExpanded ? gridDocView : stripView)?.subviews, !views.isEmpty else { return }
        let range: Range<Int>
        if isExpanded {
            guard let gsv = gridScrollView, views.count == gridPlan.frames.count else { return }
            let vis = gsv.contentView.bounds
            range = ShelfGridMetrics.visibleGridRange(
                frames: gridPlan.frames, visibleMinY: vis.minY,
                visibleMaxY: vis.height > 1 ? vis.maxY : (panel?.frame.height ?? 420), bufferHeight: 180
            )
        } else {
            guard let sv = scrollView else { return }
            let vis = sv.contentView.bounds
            range = ShelfGridMetrics.visibleStripIndices(
                visibleMinX: vis.minX,
                visibleMaxX: vis.width > 1 ? vis.maxX : max(360, (panel?.frame.width ?? 640) - Self.railWidth),
                itemCount: views.count, cardWidth: ShelfCardView.cardSize.width, cardGap: Self.cardGap, bufferCards: 3
            )
        }
        for idx in range { if let c = views[idx] as? ShelfCardView { loadThumbnailIfNeeded(for: c) } }
    }

    private func loadThumbnailIfNeeded(for card: ShelfCardView) {
        guard card.needsThumbnail, !card.hasLoadedThumbnail else { return }
        switch card.item {
        case .history(let e): card.setThumbnail(historyRing.shelfThumbnail(for: e))
        case .custom(let c):
            guard c.kind == .file, let p = c.filePath else { card.setThumbnail(nil); return }
            let u = URL(fileURLWithPath: p), ext = u.pathExtension
            if ShelfFilterKind.isImageExtension(ext) {
                card.setThumbnail(ShelfStore.loadCardThumbnail(fileURL: u))
            } else if ShelfFilterKind.isRecordingExtension(ext) {
                if let cached = MediaThumbnailLoader.cachedShelfThumbnail(for: u) {
                    card.setThumbnail(cached)
                } else {
                    card.setThumbnail(nil)
                    MediaThumbnailLoader.loadThumbnail(for: u, use: .shelfCard) { [weak card] img in
                        if let img { card?.setThumbnail(img) }
                    }
                }
            } else { card.setThumbnail(nil) }
        }
    }

    func scrubMiniScrollBar(toX x: CGFloat) {
        guard let sv = scrollView, let doc = sv.documentView, let root = rootView else { return }
        let targetX = ShelfGridMetrics.scrollOffsetX(
            forTrackPointX: x, trackWidth: root.miniBarRect.width, viewportWidth: sv.contentView.bounds.width, contentWidth: doc.frame.width
        )
        sv.contentView.scroll(to: NSPoint(x: targetX, y: 0))
        sv.reflectScrolledClipView(sv.contentView)
        updateScrollNavButtons(); syncHoverWithCurrentMouse()
    }

    func drawGridSections(in ctx: CGContext, rect: CGRect) {
        let dark = GeekTheme.isDark, padX = ShelfGridMetrics.gridPaddingX
        let titleColor = dark ? MSnipUITheme.rgba(0xFFFFFF99) : NSColor(white: 0.28, alpha: 0.82)
        let lineColor = (dark ? NSColor.white : NSColor.black).withAlphaComponent(0.08).cgColor
        let font = NSFont.systemFont(ofSize: 10.8, weight: .semibold)
        for raw in 0..<3 {
            let group = ShelfDateGroup(rawValue: raw)!
            guard let sec = gridPlan.section(for: group) else { continue }
            GeekTheme.drawText("\(group.title) · \(sec.count)", in: CGRect(x: padX, y: sec.y, width: 160, height: ShelfGridMetrics.sectionHeaderHeight), font: font, color: titleColor)
            ctx.setFillColor(lineColor)
            ctx.fill(CGRect(x: padX, y: sec.y + ShelfGridMetrics.sectionHeaderHeight - 1, width: max(0, rect.width - padX * 2), height: 0.5))
        }
    }

    func syncHoverWithCurrentMouse() {
        guard isVisible, let panel else { return }
        let screenPt = NSEvent.mouseLocation
        guard ShelfTriggerGeometry.containsInclusive(panel.frame.insetBy(dx: -4, dy: -4), point: screenPt) else {
            clearAllHoverStates(); return
        }
        let winPt = panel.convertPoint(fromScreen: screenPt)
        railView?.syncHover(atWindowPoint: winPt)
        let activeScroll: NSScrollView? = isExpanded ? gridScrollView : scrollView
        let activeContainer: NSView? = isExpanded ? gridDocView : stripView
        guard let sv = activeScroll, let container = activeContainer, sv.convert(sv.bounds, to: nil).contains(winPt) else {
            if let prev = activeHoveredCard { prev.clearHover(); activeHoveredCard = nil }
            return
        }
        let cp = container.convert(winPt, from: nil)
        for case let card as ShelfCardView in container.subviews where card.frame.contains(cp) {
            setActiveHoveredCard(card); card.updateHover(at: card.convert(winPt, from: nil)); return
        }
        if let prev = activeHoveredCard { prev.clearHover(); activeHoveredCard = nil }
    }
}

/// 顶部紧凑暂存条根容器：负责毛玻璃底衬、右侧分割线、3px 迷你进度条、底边中置把手与拖入高亮
final class ShelfClotheslineView: NSView {
    weak var controller: ShelfPanelController?
    var dividerX: CGFloat = 0
    var miniBarRect: CGRect = .zero
    var miniThumbRect: CGRect = .zero
    var handleRect: CGRect = .zero

    private var isDragTargeted = false { didSet { if oldValue != isDragTargeted { needsDisplay = true } } }
    private var hoverZone: Int = 0 { didSet { if oldValue != hoverZone { needsDisplay = true } } }
    private var draggingMini = false

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func cancelOperation(_ sender: Any?) { controller?.setExpanded(false, animated: true) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .png, .tiff, .string])
    }

    override func updateTrackingAreas() { super.updateTrackingAreas(); refreshBoundsTrackingArea(mouseMoved: true) }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        hoverZone = (miniThumbRect.width > 0 && miniBarRect.contains(p)) ? 1 : (handleRect.contains(p) ? 2 : 0)
        controller?.syncHoverWithCurrentMouse()
    }

    override func mouseExited(with event: NSEvent) { hoverZone = 0; controller?.clearAllHoverStates() }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if miniThumbRect.width > 0 && miniBarRect.contains(p) {
            draggingMini = true; controller?.scrubMiniScrollBar(toX: p.x - miniBarRect.minX); return
        }
        if handleRect.contains(p) { controller?.setExpanded(!(controller?.isExpanded ?? false), animated: true); return }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if draggingMini { controller?.scrubMiniScrollBar(toX: convert(event.locationInWindow, from: nil).x - miniBarRect.minX) }
        else { super.mouseDragged(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        if draggingMini { draggingMini = false } else { super.mouseUp(with: event) }
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { isDragTargeted = true; return .copy }
    override func draggingExited(_ sender: NSDraggingInfo?) { isDragTargeted = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragTargeted = false
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            controller?.addFiles(urls); return true
        }
        if let raw = pb.data(forType: .png) ?? pb.data(forType: .tiff),
           let ns = NSImage(data: raw), let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            controller?.shelve(ImageTransform.detachedCopy(cg), scale: NSScreen.main?.backingScaleFactor ?? 2.0); return true
        }
        if let txt = pb.string(forType: .string), !txt.trimmed.isEmpty {
            controller?.shelveText(txt); return true
        }
        return false
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let isDark = GeekTheme.isDark, ink: NSColor = isDark ? .white : .black
        if !GeekTheme.usesGlassSurface {
            ctx.setFillColor(MSnipUITheme.rgba(isDark ? 0x1C1F269E : 0xF7F9FBB8).cgColor)
            ctx.fill(bounds)
            ctx.strokeRoundedRect(bounds.insetBy(dx: 0.9, dy: 0.9), radius: 13.2,
                                  color: MSnipUITheme.rgba(isDark ? 0xFFFFFF1C : 0xFFFFFF9E).cgColor, lineWidth: 0.75)
        }
        if dividerX > 10 && dividerX < bounds.width - 10 {
            ctx.setFillColor(ink.withAlphaComponent(isDark ? 0.10 : 0.08).cgColor)
            ctx.fill(CGRect(x: floor(dividerX) + 0.5, y: 11, width: 1, height: bounds.height - 22))
        }
        if miniThumbRect.width > 0 {
            let ty = miniBarRect.minY + 1.0
            ctx.fillRoundedRect(CGRect(x: miniBarRect.minX, y: ty, width: miniBarRect.width, height: 3), radius: 1.5, color: ink.withAlphaComponent(0.08).cgColor)
            let c = hoverZone == 1 ? GeekTheme.accent.withAlphaComponent(0.90) : ink.withAlphaComponent(0.32)
            ctx.fillRoundedRect(CGRect(x: miniBarRect.minX + miniThumbRect.minX, y: ty, width: miniThumbRect.width, height: 3), radius: 1.5, color: c.cgColor)
        }
        if !handleRect.isEmpty {
            let pw: CGFloat = hoverZone == 2 ? 40 : 32, ph: CGFloat = (controller?.isExpanded ?? false) ? 3 : 2.5
            let pill = CGRect(x: round(handleRect.midX - pw * 0.5), y: round(handleRect.midY - ph * 0.5), width: pw, height: ph)
            let c = hoverZone == 2 ? GeekTheme.accent.withAlphaComponent(0.88) : ink.withAlphaComponent(0.24)
            ctx.fillRoundedRect(pill, radius: ph * 0.5, color: c.cgColor)
        }
        guard isDragTargeted else { return }
        let path = CGPath(roundedRect: bounds.insetBy(dx: 2.5, dy: 2.5), cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(GeekTheme.accent.withAlphaComponent(isDark ? 0.16 : 0.10).cgColor)
        ctx.addPath(path); ctx.fillPath()
        ctx.setStrokeColor(GeekTheme.accent.withAlphaComponent(0.92).cgColor)
        ctx.setLineWidth(1.8); ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.addPath(path); ctx.strokePath()
        ctx.restoreGState()
    }
}
