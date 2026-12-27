import AppKit
import MSnipCore

/// 按来源应用保存在本机，不随设置导入导出。未记录、已提示但未开启、明确开启三种状态。
@MainActor
struct SelectionAppRule {
    private let defaults: UserDefaults
    private let key: String

    init?(_ bundleID: String?, defaults: UserDefaults = .standard) {
        guard let id = bundleID?.trimmed.lowercased(), !id.isEmpty,
              !TextTranslationPipeline.isSensitiveBundleID(id) else { return nil }
        self.defaults = defaults
        key = "MSnipSelectionMenuCopy." + id
    }

    var enabled: Bool {
        get { defaults.object(forKey: key) as? Bool == true }
        nonmutating set { defaults.set(newValue, forKey: key) }
    }

    /// 仅在小窗确实能展示提示时调用。关闭窗口也不重复推荐。
    func takeSuggestion() -> Bool {
        guard defaults.object(forKey: key) == nil else { return false }
        enabled = false
        return true
    }
}

/// 绑定这一轮取词的应用。用户切换前台窗口后，按钮仍只修改原来的标识。
@MainActor
struct SelectionAppControl {
    private let rule: SelectionAppRule
    private let name: String
    private let icon = NSImageView()
    private let title = ResultWindowChrome.makeLabel("", size: 11.5, weight: .semibold, color: ResultTheme.inkPrimary)
    private let detail = ResultWindowChrome.makeLabel(
        L("读不到选文时会临时复制，可能误复制图片、表格或留下剪贴板记录。"),
        size: 11, weight: .regular, color: ResultTheme.inkSecondary
    )
    let banner = NSView()
    let manage = OCRPillButton(title: "", height: 22, fontSize: 11)
    let toggle = OCRPillButton(title: "", height: 22, fontSize: 11)
    let dismiss = OCRPillButton(title: "", symbol: "xmark", height: 22, fontSize: 11)

    init(owner: TextTranslateWindowController, rule: SelectionAppRule, name: String, icon: NSImage?) {
        self.rule = rule
        self.name = name
        toggle.style = .accent
        self.icon.image = icon
        self.icon.isHidden = icon == nil
        self.icon.imageScaling = .scaleProportionallyUpOrDown
        title.lineBreakMode = .byWordWrapping
        detail.lineBreakMode = .byWordWrapping
        banner.addSubview(self.icon)
        banner.addSubview(title)
        banner.addSubview(detail)
        banner.addSubview(dismiss)
        banner.addSubview(toggle)
        owner.window?.contentView?.addSubview(banner)
        owner.window?.contentView?.addSubview(manage)
        manage.isBorderless = true
        if let icon {
            manage.customIconDrawer = { _, rect, _ in
                icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
        manage.toolTip = L("管理 %@ 的增强划词", name)
        manage.onClick = { [weak owner] in owner?.selectionControl?.show(in: owner, expanded: true) }
        dismiss.isBorderless = true
        dismiss.onClick = { [weak owner] in owner?.selectionControl?.show(in: owner, expanded: false) }
        toggle.onClick = { [weak owner, weak toggle] in
            guard let owner, let control = owner.selectionControl, control.toggle === toggle else { return }
            // 置顶小窗可能仍在，但用户已经关掉了总开关或系统权限。
            let enable = !control.manage.isToggledOn
            guard !enable || owner.canEnableSelection?() == true else {
                owner.refreshSelectionAvailability()
                return
            }
            control.rule.enabled = enable
            control.show(in: owner, expanded: enable, undo: enable)
        }
        show(in: nil, expanded: rule.takeSuggestion())
    }

    private func show(in owner: TextTranslateWindowController?, expanded: Bool, undo: Bool = false) {
        let enabled = rule.enabled
        banner.isHidden = !expanded
        manage.isHidden = expanded
        manage.isToggledOn = enabled
        if enabled {
            title.stringValue = L("已为%@开启增强划词", name)
            toggle.title = undo ? L("撤销") : L("关闭增强划词")
            toggle.setAccessibilityLabel(nil)
        }
        if !expanded {
            manage.style = enabled ? .accent : .subtle
            manage.setAccessibilityLabel(enabled ? title.stringValue : manage.toolTip)
        }
        detail.isHidden = enabled
        dismiss.toolTip = owner == nil ? L("不再提示") : L("收起增强划词提示")
        dismiss.setAccessibilityLabel(dismiss.toolTip)
        owner?.relayoutContent(autoAdjustHeight: true)
    }

    /// 先按小窗实际宽度排提示，再把所占高度交给译文区。说明换行时不挤掉末行。
    func layoutBanner(width: CGFloat, pad: CGFloat, footer: CGFloat) -> CGFloat {
        guard !banner.isHidden else { return 0 }
        let left: CGFloat = icon.isHidden ? 10 : 34
        let closeX = width - 29
        let available = closeX - 4 - 6 - left
        // 按钮放不下完整应用名时改在标题中换行。旁白始终读出带应用名的操作。
        if !manage.isToggledOn {
            let full = L("仅为%@开启", name)
            let fits = toggle.resultLabelWidth(full) <= available - 110
            let caption = fits ? full : L("仅为此应用开启")
            if toggle.title != caption {
                toggle.title = caption
                toggle.setAccessibilityLabel(full)
                title.stringValue = fits ? L("下次选中文字时，自动显示工具条？") : L("在 %@ 中自动显示划词工具条？", name)
            }
        }
        let action = toggle.intrinsicContentSize
        let titleWidth = max(1, available - action.width)
        let detailWidth = width - left - 8
        func fit(_ label: NSTextField, _ width: CGFloat) -> NSSize {
            let area = NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
            return label.cell?.cellSize(forBounds: area) ?? label.intrinsicContentSize
        }
        let heading = fit(title, titleWidth)
        let lineHeight = max(action.height, ceil(heading.height))
        let detailHeight = detail.isHidden ? 0 : ceil(fit(detail, detailWidth).height)
        let height = 10 + lineHeight + (detail.isHidden ? 0 : max(22, detailHeight + 6))
        banner.frame = NSRect(x: pad, y: footer, width: width, height: height)
        let center = height - 5 - lineHeight / 2
        icon.frame = NSRect(x: 10, y: round(center - 9), width: 18, height: 18)
        let rightX = closeX - 4 - action.width
        let actionX = manage.isToggledOn ? min(rightX, left + ceil(heading.width) + 6) : rightX
        title.frame = NSRect(x: left, y: round(center - heading.height / 2), width: actionX - left - 6, height: ceil(heading.height))
        detail.frame = NSRect(x: left, y: 7, width: detailWidth, height: detailHeight)
        dismiss.frame = NSRect(x: closeX, y: round(center - 11), width: 24, height: 22)
        toggle.frame = NSRect(x: actionX, y: round(center - action.height / 2), width: action.width, height: action.height)
        return height + 6
    }

    /// 返回管理入口是否占用底栏左侧。复制成功等短时提示优先，结束后恢复入口。
    func layoutFooter(pad: CGFloat, footer: CGFloat, available: CGFloat, showingFeedback: Bool) -> Bool {
        guard banner.isHidden else { return false }
        manage.isHidden = showingFeedback
        guard !showingFeedback else { return false }
        let full = manage.isToggledOn ? L("%@ · 增强划词已开启", name) : L("%@ · 增强划词…", name)
        let caption = manage.resultLabelWidth(full) <= available ? full : L("增强划词")
        if manage.title != caption { manage.title = caption }
        let size = manage.intrinsicContentSize
        manage.frame = NSRect(x: pad, y: round((footer - size.height) / 2), width: size.width, height: size.height)
        return true
    }
}

extension TextTranslateWindowController {
    func refreshSelectionAvailability() {
        guard selectionControl != nil, canEnableSelection?() != true else { return }
        resetSelectionControl()
        relayoutContent(autoAdjustHeight: true)
    }

    @inline(never) func resetSelectionControl() {
        selectionControl?.banner.removeFromSuperview()
        selectionControl?.manage.removeFromSuperview()
        selectionControl = nil
    }
}
