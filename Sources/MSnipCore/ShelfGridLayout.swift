import CoreGraphics
import Foundation

/// 顶部暂存架展开态类型过滤（零搜索框极简 4 胶囊）
public enum ShelfFilterKind: Int, Sendable {
    case all = 0
    case screenshots = 1
    case recordings = 2
    case pinned = 3

    public var title: String {
        switch self {
        case .all:         return L("全部")
        case .screenshots: return L("截图")
        case .recordings:  return L("录屏")
        case .pinned:      return L("已置顶")
        }
    }

    private static func extCategory(_ ext: String) -> Int {
        switch ext.lowercased() {
        case "gif": return 3
        case "mp4", "mov", "m4v": return 2
        case "png", "jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "bmp", "avif", "jfif": return 1
        default: return 0
        }
    }

    public static func isRecordingExtension(_ ext: String) -> Bool {
        let c = extCategory(ext); return c == 2 || c == 3
    }

    public static func isImageExtension(_ ext: String) -> Bool {
        let c = extCategory(ext); return c == 1 || c == 3
    }

    public static func matches(filter: ShelfFilterKind, isHistory: Bool, fileExtension: String?, isPinned: Bool) -> Bool {
        let c = (!isHistory && fileExtension != nil) ? extCategory(fileExtension!) : 0
        switch filter {
        case .all:         return true
        case .screenshots: return isHistory || c == 1
        case .recordings:  return c == 2 || c == 3
        case .pinned:      return isPinned
        }
    }
}

/// 顶部暂存架展开态日期分组（今天 / 昨天 / 更早）
public enum ShelfDateGroup: Int, Sendable {
    case today = 0
    case yesterday = 1
    case earlier = 2

    public var title: String {
        switch self {
        case .today:     return L("今天")
        case .yesterday: return L("昨天")
        case .earlier:   return L("更早")
        }
    }

    static func dayBounds(relativeTo now: Date, calendar: Calendar) -> (today: Date, yesterday: Date) {
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.startOfDay(for: today.addingTimeInterval(-43200))
        return (today, yesterday)
    }

    public static func group(for date: Date, relativeTo now: Date, calendar: Calendar) -> ShelfDateGroup {
        let b = dayBounds(relativeTo: now, calendar: calendar)
        return date >= b.today ? .today : (date >= b.yesterday ? .yesterday : .earlier)
    }
}

/// 顶部暂存架各筛选维度动态计数
public struct ShelfFilterCounts: Sendable {
    public var all: Int = 0
    public var screenshots: Int = 0
    public var recordings: Int = 0
    public var pinned: Int = 0

    public init(all: Int) { self.all = all }

    public subscript(_ kind: ShelfFilterKind) -> Int {
        switch kind {
        case .all:         return all
        case .screenshots: return screenshots
        case .recordings:  return recordings
        case .pinned:      return pinned
        }
    }
}

/// 展开态多行网格完整排版计划
public struct ShelfGridPlan: Sendable {
    public let sectionY: (CGFloat, CGFloat, CGFloat)
    public let sectionCount: (Int, Int, Int)
    public let itemIndices: [Int]
    public let frames: [CGRect]
    public let contentHeight: CGFloat

    public static let empty = ShelfGridPlan(
        sectionY: (-1, -1, -1), sectionCount: (0, 0, 0),
        itemIndices: [], frames: [], contentHeight: 0
    )

    public func section(for group: ShelfDateGroup) -> (y: CGFloat, count: Int)? {
        let y = group == .today ? sectionY.0 : (group == .yesterday ? sectionY.1 : sectionY.2)
        guard y >= 0 else { return nil }
        let c = group == .today ? sectionCount.0 : (group == .yesterday ? sectionCount.1 : sectionCount.2)
        return (y, c)
    }
}

/// 顶部暂存架双态展开、迷你进度条与可见区懒加载纯几何算法（100% 可单测）
public enum ShelfGridMetrics {
    public static let headerHeight: CGFloat = 40.0
    public static let bottomHandleHeight: CGFloat = 12.0
    public static let sectionHeaderHeight: CGFloat = 22.0
    public static let gridPaddingX: CGFloat = 12.0
    public static let cardGap: CGFloat = 8.0
    public static let maxVisibleRows: Int = 4
    public static let maxScreenHeightRatio: CGFloat = 0.60

    /// 按「今天 / 昨天 / 更早」分组排版，仅展示含条目的分组；卡片按行自适应居中对齐
    public static func layoutGrid(
        dates: [Date], now: Date, calendar: Calendar, contentWidth: CGFloat, cardSize: CGSize
    ) -> ShelfGridPlan {
        guard !dates.isEmpty else { return .empty }
        let cols = max(1, Int(floor((max(cardSize.width, contentWidth - gridPaddingX * 2.0) + cardGap) / (cardSize.width + cardGap))))
        let originX = max(gridPaddingX, floor((contentWidth - (CGFloat(cols) * cardSize.width + CGFloat(cols - 1) * cardGap)) * 0.5))
        let bounds = ShelfDateGroup.dayBounds(relativeTo: now, calendar: calendar)

        var itemIndices: [Int] = [], frames: [CGRect] = []
        itemIndices.reserveCapacity(dates.count); frames.reserveCapacity(dates.count)

        var y: CGFloat = 6.0, hasSection = false
        var y0: CGFloat = -1, y1: CGFloat = -1, y2: CGFloat = -1
        var c0 = 0, c1 = 0, c2 = 0
        for g in 0..<3 {
            let startCount = itemIndices.count
            for i in dates.indices {
                let d = dates[i]
                let grp = d >= bounds.today ? 0 : (d >= bounds.yesterday ? 1 : 2)
                if grp == g { itemIndices.append(i) }
            }
            let count = itemIndices.count - startCount
            if count == 0 { continue }
            if hasSection { y += 10.0 }
            hasSection = true
            if g == 0 { y0 = y; c0 = count } else if g == 1 { y1 = y; c1 = count } else { y2 = y; c2 = count }
            y += sectionHeaderHeight + 4.0
            let rows = (count + cols - 1) / cols
            for pos in 0..<count {
                frames.append(CGRect(
                    x: originX + CGFloat(pos % cols) * (cardSize.width + cardGap),
                    y: y + CGFloat(pos / cols) * (cardSize.height + cardGap),
                    width: cardSize.width, height: cardSize.height
                ))
            }
            y += CGFloat(rows) * cardSize.height + CGFloat(max(0, rows - 1)) * cardGap
        }
        return ShelfGridPlan(
            sectionY: (y0, y1, y2), sectionCount: (c0, c1, c2),
            itemIndices: itemIndices, frames: frames, contentHeight: y + 8.0
        )
    }

    public static func expandedPanelHeight(contentHeight: CGFloat, screenVisibleHeight: CGFloat, cardHeight: CGFloat) -> CGFloat {
        let chrome = headerHeight + bottomHandleHeight
        let minH = chrome + sectionHeaderHeight + cardHeight + 18.0
        let fourRowH = chrome + sectionHeaderHeight * 2.0 + CGFloat(maxVisibleRows) * cardHeight + CGFloat(maxVisibleRows - 1) * cardGap + 32.0
        let capH = min(max(minH, floor(screenVisibleHeight * maxScreenHeightRatio)), fourRowH)
        return round(min(capH, max(minH, chrome + contentHeight)))
    }

    public static func expandedPanelFrame(collapsedFrame: CGRect, targetWidth: CGFloat, targetHeight: CGFloat, screenFrame: CGRect) -> CGRect {
        let maxW = max(360.0, screenFrame.width - 40.0)
        let w = round(min(maxW, max(collapsedFrame.width, min(maxW, max(660.0, targetWidth)))))
        let minX = screenFrame.minX + 20.0
        let x = round(min(max(minX, collapsedFrame.midX - w * 0.5), max(minX, screenFrame.maxX - w - 20.0)))
        let h = round(targetHeight)
        return CGRect(x: x, y: round(collapsedFrame.maxY - h), width: w, height: h)
    }

    private static func thumbWidth(_ viewport: CGFloat, _ content: CGFloat, _ track: CGFloat) -> CGFloat {
        max(min(26.0, track), min(track, round(track * (viewport / content))))
    }

    public static func miniScrollThumbRect(viewportWidth: CGFloat, contentWidth: CGFloat, scrollX: CGFloat, trackWidth: CGFloat) -> CGRect? {
        let maxScroll = contentWidth - viewportWidth
        guard maxScroll > 1.0, trackWidth > 4.0, viewportWidth > 1.0 else { return nil }
        let tw = thumbWidth(viewportWidth, contentWidth, trackWidth)
        return CGRect(x: round(min(1.0, max(0.0, scrollX / maxScroll)) * (trackWidth - tw)), y: 0, width: tw, height: 3.0)
    }

    public static func scrollOffsetX(forTrackPointX pointX: CGFloat, trackWidth: CGFloat, viewportWidth: CGFloat, contentWidth: CGFloat) -> CGFloat {
        let maxScroll = contentWidth - viewportWidth
        guard maxScroll > 1.0, trackWidth > 4.0 else { return 0 }
        let tw = thumbWidth(viewportWidth, contentWidth, trackWidth)
        return round(min(1.0, max(0.0, (pointX - tw * 0.5) / max(1.0, trackWidth - tw))) * maxScroll)
    }

    public static func visibleStripIndices(visibleMinX: CGFloat, visibleMaxX: CGFloat, itemCount: Int, cardWidth: CGFloat, cardGap: CGFloat, bufferCards: Int) -> Range<Int> {
        guard itemCount > 0, visibleMaxX > visibleMinX else { return 0..<0 }
        let step = max(1.0, cardWidth + cardGap)
        let first = max(0, Int(floor(visibleMinX / step)) - bufferCards)
        let last = min(itemCount - 1, Int(floor(max(0, visibleMaxX) / step)) + bufferCards)
        return first <= last ? first..<(last + 1) : 0..<0
    }

    public static func visibleGridRange(frames: [CGRect], visibleMinY: CGFloat, visibleMaxY: CGFloat, bufferHeight: CGFloat) -> Range<Int> {
        guard !frames.isEmpty, visibleMaxY > visibleMinY else { return 0..<0 }
        let lo = visibleMinY - bufferHeight, hi = visibleMaxY + bufferHeight
        var first = -1, last = -1
        for i in frames.indices where frames[i].maxY >= lo && frames[i].minY <= hi {
            if first < 0 { first = i }
            last = i
        }
        return first >= 0 ? first..<(last + 1) : 0..<0
    }
}
