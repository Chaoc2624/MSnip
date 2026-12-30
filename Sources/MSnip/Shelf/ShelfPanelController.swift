import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 顶部高密度实用暂存条（MSnip Shelf）控制器：
/// 仅 `98pt` 紧凑高度、零浪费顶栏、右侧 3 行规整工具列与自适应宽度卡片带，兼顾 550ms 顶边悬停呼出与 3 模式切换（截图静默入架不弹窗打扰）。
@MainActor
final class ShelfPanelController: NSObject {
    static let panelHeight: CGFloat = 98.0
    /// 右侧操作栏宽度（含「展开网格 / 钉住 / 关闭」三枚图标，英文计数与「Collage」更长，略放宽）
    static var railWidth: CGFloat { MSnipL10n.usesEnglish ? 150.0 : 130.0 }
    static let cardGap: CGFloat = 7.0

    var onCopyHistory: ((CaptureHistoryEntry) -> Void)?
    var onEditHistory: ((CaptureHistoryEntry) -> Void)?
    var onPinHistory: ((CaptureHistoryEntry) -> Void)?
    var onOCRHistory: ((CaptureHistoryEntry) -> Void)?
    var onEditImage: ((CGImage, CGFloat, String, URL?) -> Void)?
    var onPinImage: ((CGImage, CGFloat) -> Void)?
    var onOCRImage: ((CGImage, CGFloat) -> Void)?
    var onPinText: ((String) -> Void)?
    var onOpenCollageStudio: (([CaptureHistoryEntry], [(String, CGImage, CGFloat)]) -> Void)?
    var onPreviewImages: (([HistoryPreviewController.Source], Int) -> Void)?
    var onHistoryMutated: (() -> Void)?

    private(set) lazy var store = ShelfStore()
    unowned let historyRing: CaptureHistoryRing
    let edgeWatcher = ShelfEdgeWatcher()

    var panel: NSPanel?
    var effectView: MSnipGlassBackdropView?
    var rootView: ShelfClotheslineView?
    var scrollView: ShelfHorizontalScrollView?
    var stripView: GeekFlippedView?
    var railView: ShelfActionRailView?
    var leftNavBtn: GeekCustomDrawView?
    var rightNavBtn: GeekCustomDrawView?
    var emptyLabel: NSTextField?
    var gridScrollView: NSScrollView?
    var gridDocView: GeekCustomDrawView?
    var gridPlan: ShelfGridPlan = .empty
    var cachedAllItems: [ShelfCardItem] = []
    var isExpanded = false
    var activeFilter: ShelfFilterKind = .all
    weak var activeHoveredCard: ShelfCardView?
    var selectedItemIDs: [UUID] = []
    private var contextMenuItem: ShelfCardItem?

    var isPinnedOpen = false
    private var manuallyHidden = false
    private(set) var isVisible = false
    var activeScreenFrame: NSRect?
    private var lastTriggerAnchorX: CGFloat?
    var hoverGlobalMonitor: Any?
    var hoverLocalMonitor: Any?
    private var interactiveActivityToken: NSObjectProtocol?
    private var idleTeardownWork: DispatchWorkItem?
    nonisolated(unsafe) private var appearanceObserver: NSObjectProtocol?

    var triggerMode: TopShelfTriggerMode {
        get { edgeWatcher.triggerMode }
        set { configureTrigger(mode: newValue, zone: triggerZone) }
    }
    var triggerZone: TopShelfTriggerZone {
        get { edgeWatcher.triggerZone }
        set { configureTrigger(mode: triggerMode, zone: newValue) }
    }
    var isSuppressed: (() -> Bool)? { get { edgeWatcher.isSuppressed } set { edgeWatcher.isSuppressed = newValue } }

    init(historyRing: CaptureHistoryRing) {
        self.historyRing = historyRing
        super.init()
        edgeWatcher.onTriggerShow = { [weak self] anchorX in
            self?.show(on: nil, peekDuration: 0, fromHotkey: false, triggerAnchorX: anchorX)
        }
        edgeWatcher.onTriggerHide = { [weak self] in self?.hide(manual: false) }
        edgeWatcher.hasItemsProvider = { [weak self] in
            guard let self else { return false }
            return !self.store.customItems.isEmpty || !self.historyRing.shelfEntries(includingRecent: self.store.includesRecent).isEmpty
        }
        edgeWatcher.panelFrameProvider = { [weak self] in self?.panel?.frame }
        edgeWatcher.panelScreenFrameProvider = { [weak self] in self?.activeScreenFrame }
        edgeWatcher.isPinnedProvider = { [weak self] in self?.isPinnedOpen ?? false }
        edgeWatcher.isVisibleProvider = { [weak self] in self?.isVisible ?? false }
        edgeWatcher.isExpandedProvider = { [weak self] in self?.isExpanded ?? false }
        edgeWatcher.onCollapseExpanded = { [weak self] in self?.setExpanded(false, animated: true) }
        appearanceObserver = NotificationCenter.default.addObserver(forName: .msnipAppearanceDidChange, object: nil, queue: .main) { [weak self] _ in
            runOnMain { [weak self] in self?.applyTheme() }
        }
    }

    deinit {
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs) }
        NotificationCenter.default.removeObserver(self)
    }

    func configureTrigger(mode: TopShelfTriggerMode, zone: TopShelfTriggerZone) {
        let modeChanged = (edgeWatcher.triggerMode != mode)
        edgeWatcher.configure(mode: mode, zone: zone)
        guard modeChanged else { return }
        manuallyHidden = (mode == .manualOnly)
        switch mode {
        case .alwaysShown:
            isPinnedOpen = false
            show(on: screenUnderCursor(), peekDuration: 0, fromHotkey: false)
        case .manualOnly:
            isPinnedOpen = false
            if isVisible { hide(manual: true) }
        case .topEdgeHover:
            isPinnedOpen = false
            if isVisible { edgeWatcher.startAutoHideWatch(peekDuration: 0, fromHotkey: false) }
        }
    }

    func presentInitiallyIfNeeded() {
        if triggerMode == .alwaysShown && !manuallyHidden {
            show(on: screenUnderCursor(), peekDuration: 0, fromHotkey: false)
        }
    }

    func toggle() {
        if isVisible {
            hide(manual: true)
        } else {
            manuallyHidden = false
            show(on: screenUnderCursor(), peekDuration: 0, fromHotkey: true)
        }
    }

    func notifyNewCaptureRecorded() {
        if isVisible {
            reloadCards()
            return
        }
        if triggerMode == .alwaysShown && !manuallyHidden {
            show(on: screenUnderCursor(), peekDuration: 0, fromHotkey: false)
        }
    }

    func show(on screen: NSScreen? = nil, peekDuration: TimeInterval = 0, fromHotkey: Bool = false, triggerAnchorX: CGFloat? = nil) {
        guard let targetScreen = screen ?? screenUnderCursor() else { return }
        idleTeardownWork?.cancel(); idleTeardownWork = nil
        if !isVisible { resetExpandedState() }
        activeScreenFrame = targetScreen.frame
        lastTriggerAnchorX = fromHotkey ? nil : triggerAnchorX
        ensurePanelBuilt()
        guard let panel else { return }
        applyTheme()
        let items = store.mergedItems(historyRing: historyRing)
        let targetRect = computePanelFrame(for: items, on: targetScreen)
        layoutPanel(in: isVisible ? targetRect : targetRect.offsetBy(dx: 0, dy: 14))
        populateCards(items)
        // 仅在短暂自动收起悬停期内保活，常驻/钉住/热键打开均不阻止 macOS App Nap 节能
        if triggerMode != .alwaysShown && !isPinnedOpen && !fromHotkey {
            if interactiveActivityToken == nil {
                let opts: ProcessInfo.ActivityOptions = [.userInteractive, .latencyCritical]
                interactiveActivityToken = ProcessInfo.processInfo.beginActivity(options: opts, reason: "MSnip Top Shelf Hover Tracking")
            }
        } else {
            endInteractiveActivity()
        }
        startVisibleHoverMonitors()

        if !isVisible {
            panel.alphaValue = 0.0; panel.orderFrontRegardless(); isVisible = true
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.17; ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(targetRect, display: true); panel.animator().alphaValue = 1.0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.syncHoverWithCurrentMouse() }
            })
        } else {
            panel.orderFrontRegardless()
            syncHoverWithCurrentMouse()
        }
        edgeWatcher.startAutoHideWatch(peekDuration: peekDuration, fromHotkey: fromHotkey)
    }

    func endInteractiveActivity() {
        if let tok = interactiveActivityToken {
            ProcessInfo.processInfo.endActivity(tok)
            interactiveActivityToken = nil
        }
    }

    func hide(manual: Bool = false) {
        edgeWatcher.stopTransientTimers()
        stopVisibleHoverMonitors()
        endInteractiveActivity()
        if manual { manuallyHidden = true }
        clearAllHoverStates()
        guard isVisible, let panel else {
            resetExpandedState()
            return
        }
        isVisible = false
        // 锁屏时淡出动画的完成回调可能推迟到解锁，空闲时间从收起时算。
        scheduleIdlePanelTeardown()
        let endRect = panel.frame.offsetBy(dx: 0, dy: 14)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14; ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(endRect, display: true); panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self, weak panel] in
            MainActor.assumeIsolated {
                guard let self, let panel, self.panel === panel, !self.isVisible else { return }
                panel.orderOut(nil)
                self.resetExpandedState()
                self.stripView?.subviews = []
                self.gridDocView?.subviews = []
            }
        })
    }

    /// 隐藏后闲置 30 秒自动销毁 `NSVisualEffectView` 面板视图树并归还内存页（下次悬停毫秒级按需重建）
    private func scheduleIdlePanelTeardown() {
        idleTeardownWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isVisible else { return }
                self.idleTeardownWork = nil
                NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
                self.panel?.discardAnimatedPanel()
                self.panel = nil
                self.effectView = nil; self.rootView = nil; self.scrollView = nil; self.stripView = nil
                self.railView = nil; self.leftNavBtn = nil; self.rightNavBtn = nil; self.emptyLabel = nil
                self.gridScrollView = nil; self.gridDocView = nil
                self.cachedAllItems = []
                self.resetExpandedState()
                self.activeHoveredCard = nil
                self.historyRing.releaseShelfThumbnailCache()
                MemoryRelief.schedule(delay: 0.05)
            }
        }
        idleTeardownWork = work
        DispatchQueue.mainAfter(30.0, execute: work)
    }

    func refreshIfVisible() { if isVisible { reloadCards() } }

    /// 拖入和划词统一存为文字，不经过剪贴板或文件路径识别。
    func shelveText(_ text: String) {
        guard store.addText(text) else { return ToastHUD.show(message: L("未能加入暂存架，请重试"), essential: true) }
        refreshIfVisible()
        ToastHUD.show(message: L("已加入暂存架"))
    }

    func addFromClipboard() {
        let pb = NSPasteboard.general
        if let (image, scale) = SmartClipboardProjectionManager.shared.ownedClipboardImage() {
            shelve(image, scale: scale)
        } else if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
                  !urls.isEmpty {
            addFiles(urls)
        } else if let image = ClipboardAndSave.readImageFromClipboard(),
                  let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            shelve(cg, scale: NSScreen.main?.backingScaleFactor ?? 2.0)
        } else if let text = pb.string(forType: .string), let url = ShelfStore.resolveClipboardLocalFileURL(from: text) {
            addFiles([url])
        } else if let text = pb.string(forType: .string), store.addText(text) {
            reloadCards()
            ToastHUD.show(message: L("已将剪贴板文本挂上暂存架"))
        } else { ToastHUD.show(message: L("剪贴板暂无可加入的图片、文件或文本")) }
    }

    func reloadCards() {
        let items = store.mergedItems(historyRing: historyRing)
        if isVisible, let scr = NSScreen.screens.first(where: { activeScreenFrame == $0.frame }) ?? screenUnderCursor() {
            layoutPanel(in: computePanelFrame(for: items, on: scr, anchorTopY: panel?.frame.maxY))
        }
        populateCards(items)
    }

    func setActiveHoveredCard(_ card: ShelfCardView) {
        if activeHoveredCard !== card {
            activeHoveredCard?.clearHover()
            activeHoveredCard = card
        }
    }

    // MARK: - Construction & Layout

    func computePanelFrame(for items: [ShelfCardItem], on screen: NSScreen, anchorTopY: CGFloat? = nil) -> NSRect {
        let maxW = min(1140.0, screen.frame.width - 40.0)
        let w = ShelfTriggerGeometry.dockPanelWidth(
            itemCount: items.count,
            cardWidth: ShelfCardView.cardSize.width,
            cardGap: Self.cardGap,
            railWidth: Self.railWidth,
            maxWidth: maxW
        )
        let h = Self.panelHeight
        let metrics = ShelfEdgeWatcher.screenMetrics(for: screen)
        let avoidNotch = (lastTriggerAnchorX != nil) ? edgeWatcher.resolvedAvoidance(for: screen).avoidNotch : false
        let x = ShelfTriggerGeometry.panelOriginX(
            panelWidth: w,
            metrics: metrics,
            triggerAnchorX: lastTriggerAnchorX,
            avoidNotch: avoidNotch
        )
        let y = round((anchorTopY ?? (screen.visibleFrame.maxY - 3.0)) - h)
        let collapsed = NSRect(x: x, y: y, width: w, height: h)
        guard isExpanded else { return collapsed }
        let expandedW = min(maxW, max(w, min(maxW, 880.0)))
        let (_, plan) = buildGridPlan(for: items, width: expandedW)
        let targetH = ShelfGridMetrics.expandedPanelHeight(contentHeight: plan.contentHeight, screenVisibleHeight: screen.visibleFrame.height, cardHeight: ShelfCardView.cardSize.height)
        let anchorRect = (anchorTopY != nil && panel != nil)
            ? NSRect(x: panel!.frame.minX, y: anchorTopY! - panel!.frame.height, width: panel!.frame.width, height: panel!.frame.height)
            : collapsed
        return ShelfGridMetrics.expandedPanelFrame(collapsedFrame: anchorRect, targetWidth: expandedW, targetHeight: targetH, screenFrame: screen.frame)
    }

    private func ensurePanelBuilt() {
        guard panel == nil else { return }
        let initRect = NSRect(x: 0, y: 0, width: 640, height: Self.panelHeight)
        let p = NSPanel(contentRect: initRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true; p.level = .statusBar; p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.animationBehavior = .none
        p.acceptsMouseMovedEvents = true

        let host = NSView(frame: initRect)
        let ev = MSnipGlassBackdropView(frame: initRect, role: .floatingPanel, cornerRadius: 14, keepClassicVibrancy: true)
        ev.autoresizingMask = [.width, .height]
        ev.layer?.borderWidth = 0.75
        host.addSubview(ev)

        let root = ShelfClotheslineView(frame: initRect)
        root.autoresizingMask = [.width, .height]
        root.controller = self
        host.addSubview(root)

        let sv = ShelfHorizontalScrollView(frame: .zero)
        sv.configureOverlayScroll(vertical: false, horizontalElasticity: .automatic)
        sv.onScrollOffsetChanged = { [weak self] in self?.updateScrollNavButtons(); self?.syncHoverWithCurrentMouse() }
        let strip = GeekFlippedView(frame: .zero)
        sv.documentView = strip; root.addSubview(sv)

        let rail = ShelfActionRailView(frame: .zero)
        rail.controller = self
        root.addSubview(rail)

        func makeNavArrow(symbol: String, tip: String, deltaX: CGFloat) -> GeekCustomDrawView {
            let b = GeekCustomDrawView(tracksHover: true, pointingHandCursor: true) { view, ctx, rect in
                let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let pill = CGRect(x: round(rect.midX - 9.5), y: round(rect.midY - 19), width: 19, height: 38)
                if view.isControlEnabled && (view.isHovered || view.isPressed) {
                    let fill = isDark
                        ? NSColor.white.withAlphaComponent(view.isPressed ? 0.18 : 0.11)
                        : NSColor.black.withAlphaComponent(view.isPressed ? 0.13 : 0.07)
                    ctx.fillRoundedRect(pill, radius: 7, color: fill.cgColor)
                }
                let alpha: CGFloat = !view.isControlEnabled ? 0.22 : (view.isHovered ? 0.95 : 0.68)
                GeekTheme.drawSymbol(symbol, pointSize: 11.0, weight: .semibold, in: pill, alpha: alpha, tint: isDark ? .white : NSColor(white: 0.16, alpha: 1))
            }
            b.toolTip = tip
            b.onClick = { [weak self] in self?.scrollView?.scrollBy(deltaX: deltaX) }
            return b
        }
        let lBtn = makeNavArrow(symbol: "chevron.left", tip: L("向左翻页"), deltaX: -340); root.addSubview(lBtn)
        let rBtn = makeNavArrow(symbol: "chevron.right", tip: L("向右翻页"), deltaX: 340); root.addSubview(rBtn)

        let empty = NSTextField(labelWithString: L("可拖入图片、文件或文字"))
        empty.font = .systemFont(ofSize: 11.5, weight: .regular); empty.alignment = .center; root.addSubview(empty)

        let gsv = NSScrollView(frame: .zero)
        gsv.configureOverlayScroll(vertical: true, horizontalElasticity: .none)
        gsv.contentView.postsBoundsChangedNotifications = true
        gsv.isHidden = true
        let doc = GeekCustomDrawView(flipped: true) { [weak self] _, ctx, rect in self?.drawGridSections(in: ctx, rect: rect) }
        gsv.documentView = doc; root.addSubview(gsv)
        NotificationCenter.default.addObserver(self, selector: #selector(onGridScrollBoundsChanged), name: NSView.boundsDidChangeNotification, object: gsv.contentView)

        p.contentView = host
        panel = p; effectView = ev; rootView = root; scrollView = sv; stripView = strip
        railView = rail; leftNavBtn = lBtn; rightNavBtn = rBtn; emptyLabel = empty
        gridScrollView = gsv; gridDocView = doc
    }

}

/// 顶部实用暂存条主题、多选、预览、右键与拼图扩展
extension ShelfPanelController {
    func setMenuTrackingPaused(_ paused: Bool) {
        edgeWatcher.isPausedForMenuTracking = paused
    }

    func applyTheme() {
        let isDark = GeekTheme.isDark
        let glass = GeekTheme.usesGlassSurface
        let app = NSAppearance(named: isDark ? .darkAqua : .aqua)
        panel?.appearance = app
        effectView?.appearance = app
        effectView?.syncStyle()
        effectView?.layer?.borderWidth = glass ? 0 : 0.75
        effectView?.layer?.borderColor = glass ? nil : (isDark ? MSnipUITheme.rgba(0xFFFFFF29) : MSnipUITheme.rgba(0x0000001F)).cgColor
        emptyLabel?.textColor = isDark
            ? MSnipUITheme.rgba(0x8591A6FF)
            : MSnipUITheme.rgba(0x707D8FFF)
        if let rootView { ResultWindowChrome.invalidateSubtree(rootView) }
    }

    func toggleSelection(for item: ShelfCardItem) {
        if let idx = selectedItemIDs.firstIndex(of: item.id) {
            selectedItemIDs.remove(at: idx)
        } else {
            selectedItemIDs.append(item.id)
        }
        if let views = (isExpanded ? gridDocView : stripView)?.subviews {
            for case let card as ShelfCardView in views {
                card.selectionOrder = selectedItemIDs.firstIndex(of: card.item.id).map { $0 + 1 }
            }
        }
        railView?.selectedCount = selectedItemIDs.count
    }

    func handlePreview(_ target: ShelfCardItem) {
        var displayed: [ShelfCardItem] = []
        if let views = (isExpanded ? gridDocView : stripView)?.subviews {
            for case let card as ShelfCardView in views { displayed.append(card.item) }
        }
        let items = displayed.isEmpty ? store.mergedItems(historyRing: historyRing) : displayed
        let ring = historyRing
        let defaultScale = NSScreen.main?.backingScaleFactor ?? 2.0
        var previewPairs: [(id: UUID, source: HistoryPreviewController.Source)] = []
        for item in items {
            switch item {
            case .history(let entry):
                let src = HistoryPreviewController.historySource(entry, in: ring)
                previewPairs.append((item.id, src))
            case .custom(let custom) where custom.kind == .file:
                guard let path = custom.filePath, FileManager.default.fileExists(atPath: path) else { continue }
                let url = URL(fileURLWithPath: path)
                guard ShelfFilterKind.isImageExtension(url.pathExtension) else { continue }
                let src = HistoryPreviewController.Source(
                    title: custom.title, pixelWidth: 0, pixelHeight: 0, scaleFactor: defaultScale,
                    fileURL: url,
                    thumbnail: { ShelfStore.loadCardThumbnail(fileURL: url, maxPixelSize: 120) },
                    loadImage: { ImageOrientationLoader.loadOrientedCGImage(from: url) }
                )
                previewPairs.append((item.id, src))
            default:
                continue
            }
        }
        guard let idx = previewPairs.firstIndex(where: { $0.id == target.id }) else {
            NSSound.beep()
            return
        }
        if triggerMode != .alwaysShown && !isPinnedOpen {
            hide(manual: false)
        }
        onPreviewImages?(previewPairs.map(\.source), idx)
    }

    func buildContextMenu(for item: ShelfCardItem) -> NSMenu? {
        guard case .custom(let c) = item else { return nil }
        contextMenuItem = item
        let menu = NSMenu()
        func add(_ title: String, _ sel: Selector) {
            let it = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            it.target = self; menu.addItem(it)
        }
        if c.kind == .text {
            add(L("复制文本"), #selector(shelfCtxCopy))
            add(L("贴成便签"), #selector(shelfCtxPin))
        } else if c.kind == .file {
            add(L("打开文件"), #selector(shelfCtxOpenFile))
            add(L("在访达中显示"), #selector(shelfCtxReveal))
            add(L("复制文件"), #selector(shelfCtxCopy))
        }
        menu.addItem(.separator())
        add(L("从暂存架移除"), #selector(shelfCtxRemove))
        return menu
    }

    func handleContextMenu(_ item: ShelfCardItem, with event: NSEvent) {
        guard isVisible, panel?.isVisible == true, let host = rootView, let menu = buildContextMenu(for: item) else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: host)
    }

    @objc private func shelfCtxCopy() { if let item = contextMenuItem { handleCopy(item) } }
    @objc private func shelfCtxPin() { if let item = contextMenuItem { handlePin(item) } }
    @objc private func shelfCtxRemove() { if let item = contextMenuItem { handleRemove(item) } }
    @objc private func shelfCtxOpenFile() {
        if case .custom(let c) = contextMenuItem, let p = c.filePath { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
    }
    @objc private func shelfCtxReveal() {
        if case .custom(let c) = contextMenuItem, let p = c.filePath { ClipboardAndSave.revealInFinder(URL(fileURLWithPath: p)) }
    }

    /// 将当前 ⌘ 勾选的条目（或默认最近 2 张截图）送入多图拼接与合并 PDF 工作室
    func triggerCollageStudio() {
        let allItems = store.mergedItems(historyRing: historyRing)
        let byID = Dictionary(uniqueKeysWithValues: allItems.map { ($0.id, $0) })
        let chosen = selectedItemIDs.compactMap { byID[$0] }
        selectedItemIDs.removeAll()
        hide(manual: triggerMode != .alwaysShown)

        if chosen.isEmpty {
            onOpenCollageStudio?([], [])
            return
        }
        var imgs: [(String, CGImage, CGFloat)] = []
        let tf = DateFormatter(); tf.dateFormat = "HH:mm:ss"
        for it in chosen {
            switch it {
            case .history(let e):
                if let cg = historyRing.loadCGImage(for: e) { imgs.append((L("截图 %@", tf.string(from: e.createdAt)), cg, e.scaleFactor)) }
            case .custom(let c):
                if c.kind == .file, let p = c.filePath, let cg = loadImage(at: p) {
                    imgs.append((c.title, cg, 2.0))
                } else if c.kind == .text, let txt = c.textContent, let cg = TextPinCardRenderer.render(text: txt, scale: 2.0) {
                    imgs.append((c.title, cg, 2.0))
                }
            }
        }
        onOpenCollageStudio?([], imgs)
    }

    /// 仅在短暂悬停展开期间启用全局监听；常驻/钉住模式走面板内局部 `NSTrackingArea`，屏幕外零唤醒
    func startVisibleHoverMonitors() {
        if triggerMode == .alwaysShown || isPinnedOpen { stopVisibleHoverMonitors(); return }
        guard hoverGlobalMonitor == nil, hoverLocalMonitor == nil else { return }
        hoverGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncHoverWithCurrentMouse() }
        }
        hoverLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] ev in
            self?.syncHoverWithCurrentMouse()
            return ev
        }
    }

    func stopVisibleHoverMonitors() {
        if let m = hoverGlobalMonitor { NSEvent.removeMonitor(m); hoverGlobalMonitor = nil }
        if let m = hoverLocalMonitor { NSEvent.removeMonitor(m); hoverLocalMonitor = nil }
    }

    func clearAllHoverStates() {
        if let prev = activeHoveredCard { prev.clearHover(); activeHoveredCard = nil }
        railView?.clearHover()
    }
}

#if DEBUG
extension ShelfPanelController {
    /// 覆盖 640 点初始窗口放大、缩小、再次展开，以及滚动回调重新布局的路径。
    static func auditScrollBounds(to dir: URL, suffix: String) -> [String] {
        let ring = CaptureHistoryRing(directoryURL: dir.appendingPathComponent("shelf-samples"))
        let shelf = ShelfPanelController(historyRing: ring)
        defer { withExtendedLifetime(ring) {} }
        let oldStyle = GeekTheme.currentSurfaceStyle
        defer { GeekTheme.currentSurfaceStyle = oldStyle }
        let items = (1...15).map {
            ShelfCardItem.custom(ShelfCustomItem(kind: .text, title: "#\($0)", textContent: "MSnip \($0)"))
        }
        shelf.ensurePanelBuilt()
        guard let host = shelf.panel?.contentView, let root = shelf.rootView, let rail = shelf.railView,
              let scroll = shelf.scrollView, let next = shelf.rightNavBtn else { return ["Shelf unavailable"] }
        var failures: [String] = []
        for style in [AppSurfaceStyle.frosted, .classic, .liquidGlass] {
            GeekTheme.currentSurfaceStyle = style
            shelf.applyTheme()
            for (width, count) in [(1140, 15), (680, 15), (1140, 2)] {
                shelf.layoutPanel(in: NSRect(x: 0, y: 0, width: CGFloat(width), height: panelHeight))
                shelf.populateCards(Array(items.prefix(count)))
                scroll.contentView.scroll(to: NSPoint(x: count == 15 ? 52 : 0, y: 0))
                scroll.reflectScrolledClipView(scroll.contentView)
                scroll.onScrollOffsetChanged?()
                host.layoutSubtreeIfNeeded()
                let buttonsOK = [39, 69].allSatisfy {
                    host.hitTest(rail.convert(CGPoint(x: 18, y: $0), to: host)) === rail
                }
                if root.bounds.size != host.bounds.size || shelf.effectView?.bounds.size != host.bounds.size ||
                    scroll.frame.maxX > root.dividerX || rail.frame.minX < root.dividerX || !buttonsOK ||
                    next.isHidden != (count == 2) || (!next.isHidden && scroll.frame.maxX > next.frame.minX) {
                    failures.append("Shelf \(style) \(width)pt / \(count): scroll or action bounds")
                }
                if style == .frosted && count == 15 {
                    DebugSettingsSnapshot.writePNG(host, named: "\(suffix)-shelf-scroll-\(width)", to: dir, background: GeekTheme.windowBg)
                }
            }
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        if let ctx = CGContext(data: nil, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 64,
                               space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
           let cg = ctx.makeImage(),
           let e1 = ring.record(cgImage: cg, scaleFactor: 2),
           let e2 = ring.record(cgImage: cg, scaleFactor: 2) {
            var previewed: (count: Int, index: Int)?
            shelf.onPreviewImages = { srcs, idx in previewed = (srcs.count, idx) }
            shelf.populateCards([.history(e2), items[0], .history(e1)])
            if let cards = shelf.stripView?.subviews.compactMap({ $0 as? ShelfCardView }), cards.count == 3,
               let ev = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                cards[1].rightMouseDown(with: ev)
                if previewed != nil { failures.append("Shelf: text card right-click should not open image preview") }
                if (shelf.buildContextMenu(for: items[0])?.items.count ?? 0) < 3 {
                    failures.append("Shelf: text card context menu missing expected actions")
                }
                cards[2].rightMouseDown(with: ev)
                if previewed?.count != 2 || previewed?.index != 1 {
                    failures.append("Shelf: right-click on second image card did not open preview at index 1")
                }
                ring.flushPendingWrites()
                if ring.shelfThumbnail(for: e1) == nil || ring.residentShelfThumbnailCount == 0 {
                    failures.append("Shelf: missing cached thumbnail before teardown")
                }
                if let sampleURL = ring.fileURL(for: e1) {
                    if ShelfStore.resolveClipboardLocalFileURL(from: "'\(sampleURL.path)'")?.standardizedFileURL != sampleURL.standardizedFileURL {
                        failures.append("Shelf: quoted local image path from clipboard was not resolved")
                    }
                    if ShelfStore.resolveClipboardLocalFileURL(from: "see \(sampleURL.path) please") != nil {
                        failures.append("Shelf: sentence containing path should stay plain text")
                    }
                }
            } else {
                failures.append("Shelf: could not build mixed preview cards")
            }
        }
        // 审计展开态：顶边锁死（ΔY_top = 0px）、4 胶囊筛选切换、收起复原与 200 项懒加载
        shelf.layoutPanel(in: NSRect(x: 100, y: 780, width: 740, height: panelHeight))
        shelf.populateCards(items)
        let topBeforeExpand = shelf.panel?.frame.maxY ?? 0
        shelf.setExpanded(true, animated: false, overrideItems: items)
        host.layoutSubtreeIfNeeded()
        if !shelf.isExpanded || abs((shelf.panel?.frame.maxY ?? 0) - topBeforeExpand) > 0.5 {
            failures.append("Shelf: expanded panel top edge drifted (ΔY_top != 0)")
        }
        if shelf.railView?.isExpanded != true || shelf.gridScrollView?.isHidden != false {
            failures.append("Shelf: expanded header or grid scroll view hidden")
        }
        DebugSettingsSnapshot.writePNG(host, named: "\(suffix)-shelf-expanded", to: dir, background: GeekTheme.windowBg)
        shelf.selectFilter(.recordings)
        if shelf.emptyLabel?.isHidden != false {
            failures.append("Shelf: empty recording filter should show empty label")
        }
        shelf.setExpanded(false, animated: false, overrideItems: items)
        if shelf.isExpanded || abs((shelf.panel?.frame.maxY ?? 0) - topBeforeExpand) > 0.5 {
            failures.append("Shelf: collapsed panel top edge drifted")
        }
        // 不等待动画回调，直接模拟隐藏后满 30 秒的回收。
        shelf.isVisible = true
        shelf.hide(manual: true)
        if let work = shelf.idleTeardownWork {
            work.perform()
            work.cancel()
            if shelf.panel != nil || shelf.stripView != nil || shelf.gridDocView != nil || ring.residentShelfThumbnailCount != 0 {
                failures.append("Shelf: hidden panel or thumbnails not released")
            }
        } else { failures.append("Shelf: waiting for the hide animation to schedule cleanup") }
        return failures
    }
}
#endif
