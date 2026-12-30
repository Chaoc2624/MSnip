import CoreGraphics
import Foundation
import MSnipCore

func testShelfGridLayoutAndLazyWindow() {
    // 1) 类型筛选判定：全部 / 截图 / 录屏 / 已置顶
    check(ShelfFilterKind.matches(filter: .all, isHistory: true, fileExtension: nil, isPinned: false), "全部筛选应匹配历史截图")
    check(ShelfFilterKind.matches(filter: .all, isHistory: false, fileExtension: nil, isPinned: false), "全部筛选应匹配纯文本项")
    check(ShelfFilterKind.matches(filter: .screenshots, isHistory: true, fileExtension: nil, isPinned: false), "截图筛选应匹配历史截图")
    check(ShelfFilterKind.matches(filter: .screenshots, isHistory: false, fileExtension: "png", isPinned: false), "截图筛选应匹配静态图片文件")
    check(!ShelfFilterKind.matches(filter: .screenshots, isHistory: false, fileExtension: "gif", isPinned: false), "GIF 录屏不应混入截图筛选")
    check(!ShelfFilterKind.matches(filter: .screenshots, isHistory: false, fileExtension: "mp4", isPinned: false), "MP4 录屏不应混入截图筛选")
    check(ShelfFilterKind.matches(filter: .recordings, isHistory: false, fileExtension: "mp4", isPinned: false), "录屏筛选应匹配 mp4")
    check(ShelfFilterKind.matches(filter: .recordings, isHistory: false, fileExtension: "MOV", isPinned: false), "录屏筛选应不区分大小写匹配 mov")
    check(ShelfFilterKind.matches(filter: .recordings, isHistory: false, fileExtension: "gif", isPinned: false), "录屏筛选应匹配 gif 录屏")
    check(!ShelfFilterKind.matches(filter: .recordings, isHistory: true, fileExtension: nil, isPinned: false), "普通历史截图不应匹配录屏筛选")
    check(ShelfFilterKind.matches(filter: .pinned, isHistory: true, fileExtension: nil, isPinned: true), "已置顶筛选应匹配手动保留项")
    check(!ShelfFilterKind.matches(filter: .pinned, isHistory: true, fileExtension: nil, isPinned: false), "未置顶项不应匹配已置顶筛选")

    // 2) 跨天边界日期分组（今天 / 昨天 / 更早）
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 12, minute: 30, second: 0))!
    let todayStart = cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 0, minute: 0, second: 0))!
    let yesterdayEnd = todayStart.addingTimeInterval(-1)
    let yesterdayStart = cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 0, minute: 0, second: 0))!
    let earlierEnd = yesterdayStart.addingTimeInterval(-1)

    check(ShelfDateGroup.group(for: now, relativeTo: now, calendar: cal) == .today, "当前时刻应归入今天")
    check(ShelfDateGroup.group(for: todayStart, relativeTo: now, calendar: cal) == .today, "今日 00:00:00 边界应归入今天")
    check(ShelfDateGroup.group(for: yesterdayEnd, relativeTo: now, calendar: cal) == .yesterday, "昨日 23:59:59 边界应归入昨天")
    check(ShelfDateGroup.group(for: yesterdayStart, relativeTo: now, calendar: cal) == .yesterday, "昨日 00:00:00 边界应归入昨天")
    check(ShelfDateGroup.group(for: earlierEnd, relativeTo: now, calendar: cal) == .earlier, "前日 23:59:59 应归入更早")

    // 3) 仅展示非空日期分组 + 展开态顶边锁死（ΔY_top = 0px）+ 60% 屏高上限
    let cardSize = CGSize(width: 106, height: 84)
    let onlyTodayAndEarlier = [now, todayStart, earlierEnd]
    let sparsePlan = ShelfGridMetrics.layoutGrid(dates: onlyTodayAndEarlier, now: now, calendar: cal, contentWidth: 880, cardSize: cardSize)
    check(sparsePlan.section(for: .today) != nil && sparsePlan.section(for: .yesterday) == nil && sparsePlan.section(for: .earlier) != nil,
          "无昨日条目时不应生成空的昨天分组")
    check(sparsePlan.frames.count == 3 && sparsePlan.itemIndices.count == 3, "全部 3 条目应生成对应槽位")

    let emptyPlan = ShelfGridMetrics.layoutGrid(dates: [], now: now, calendar: cal, contentWidth: 880, cardSize: cardSize)
    check(emptyPlan.section(for: .today) == nil && emptyPlan.frames.isEmpty && emptyPlan.contentHeight == 0, "空数组应返回空网格计划")

    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let collapsed = CGRect(x: 200, y: 840, width: 720, height: 98) // maxY = 938
    let bigDates = (0..<200).map { i -> Date in
        if i < 40 { return now.addingTimeInterval(Double(-i * 60)) }
        if i < 100 { return yesterdayEnd.addingTimeInterval(Double(-(i - 40) * 60)) }
        return earlierEnd.addingTimeInterval(Double(-(i - 100) * 3600))
    }
    let bigPlan = ShelfGridMetrics.layoutGrid(dates: bigDates, now: now, calendar: cal, contentWidth: 880, cardSize: cardSize)
    check(bigPlan.section(for: .today)?.count == 40 && bigPlan.section(for: .yesterday)?.count == 60 && bigPlan.section(for: .earlier)?.count == 100,
          "200 项跨天样本分组条目计数应严格守恒")
    check(bigPlan.frames.count == 200, "200 项应生成 200 个槽位")

    let expandedH = ShelfGridMetrics.expandedPanelHeight(contentHeight: bigPlan.contentHeight, screenVisibleHeight: 900, cardHeight: 84)
    check(expandedH <= floor(900 * ShelfGridMetrics.maxScreenHeightRatio) + 0.5, "展开高度不得超过屏幕可用高度的 60%")
    let expandedFrame = ShelfGridMetrics.expandedPanelFrame(
        collapsedFrame: collapsed,
        targetWidth: 880,
        targetHeight: expandedH,
        screenFrame: screen
    )
    check(abs(expandedFrame.maxY - collapsed.maxY) < 0.001, "展开态必须严格锁死顶边 ΔY_top = 0px")
    check(expandedFrame.minX >= screen.minX + 20 && expandedFrame.maxX <= screen.maxX - 20, "展开宽度须钳制在屏幕安全边距内")

    // 4) 3px 迷你进度条纯数学与点击/拖拽定位
    check(ShelfGridMetrics.miniScrollThumbRect(viewportWidth: 600, contentWidth: 580, scrollX: 0, trackWidth: 600) == nil,
          "未溢出时不应显示迷你进度条")
    let thumbStart = ShelfGridMetrics.miniScrollThumbRect(viewportWidth: 600, contentWidth: 6000, scrollX: 0, trackWidth: 600)
    let thumbEnd = ShelfGridMetrics.miniScrollThumbRect(viewportWidth: 600, contentWidth: 6000, scrollX: 5400, trackWidth: 600)
    check(thumbStart != nil && thumbStart!.minX == 0 && thumbStart!.height == 3.0, "起点滑块应贴左且高 3px")
    check(thumbEnd != nil && abs(thumbEnd!.maxX - 600) < 0.5, "终点滑块应严格贴右")
    let midScroll = ShelfGridMetrics.scrollOffsetX(forTrackPointX: 300, trackWidth: 600, viewportWidth: 600, contentWidth: 6000)
    check(abs(midScroll - 2700) <= 5, "点击轨道中点应定位到总可滚距离中点，实际 \(midScroll)")

    // 5) 200 项可见区懒加载索引窗口切片
    let stripWin = ShelfGridMetrics.visibleStripIndices(visibleMinX: 0, visibleMaxX: 900, itemCount: 200, cardWidth: 106, cardGap: 7, bufferCards: 3)
    check(stripWin.lowerBound == 0 && stripWin.count < 20, "单行首屏可见区含缓冲应远小于 200 项，实际 \(stripWin.count)")
    let stripMid = ShelfGridMetrics.visibleStripIndices(visibleMinX: 11300, visibleMaxX: 12200, itemCount: 200, cardWidth: 106, cardGap: 7, bufferCards: 3)
    check(stripMid.lowerBound >= 95 && stripMid.upperBound <= 115, "单行滚至中部应精准切出中部窗口，实际 \(stripMid)")

    let gridTopHits = ShelfGridMetrics.visibleGridRange(frames: bigPlan.frames, visibleMinY: 0, visibleMaxY: 360, bufferHeight: 180)
    check(!gridTopHits.isEmpty && gridTopHits.count < 70, "200 项网格首屏懒加载应仅命中可见区含缓冲子集，实际 \(gridTopHits.count)")
    let gridBottomHits = ShelfGridMetrics.visibleGridRange(
        frames: bigPlan.frames,
        visibleMinY: bigPlan.contentHeight - 360,
        visibleMaxY: bigPlan.contentHeight,
        bufferHeight: 180
    )
    check(!gridBottomHits.isEmpty && gridBottomHits.upperBound == 200 && gridBottomHits.lowerBound > 100,
          "200 项网格滚到底部应仅命中尾部窗口，实际 \(gridBottomHits)")
}
