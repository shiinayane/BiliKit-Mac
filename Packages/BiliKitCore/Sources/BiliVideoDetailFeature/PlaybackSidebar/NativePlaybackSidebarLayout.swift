import AppKit
import BiliApplication
import BiliVideoCollectionUI

/// 侧栏的单列布局：BiliVideoCollectionUI 的测高单列布局，条目身份是侧栏条目。
///
/// 行高由控制器经 `heightProvider` 提供，行高缓存在本 Feature（下方的缓存键）；文字测量用 BiliCommentsUI 的
/// `NativePlaybackSidebarTextLayout`，与评论行共用。
typealias NativePlaybackSidebarLayout = NativeMeasuredColumnLayout<NativePlaybackSidebarItemID>

/// 行高缓存的键：条目身份、宽度桶（半点精度）与内容 revision，任一变化都重新测量。
struct NativePlaybackSidebarHeightCacheKey: Hashable {
    let itemID: NativePlaybackSidebarItemID
    let widthBucket: Int
    let revision: Int
}

extension CostBoundedLRUCacheLimits {
    /// 侧栏行高缓存：每条行高的成本记 1，总成本上限即条目上限 2048（identity × 宽度桶 × 内容 revision）。
    ///
    /// 调小则改宽度、滚回或回到旧宽度时更常重新测量；调大只多占少量内存（每项一个 key 与一个 CGFloat）。
    static let sidebarRowHeights = CostBoundedLRUCacheLimits(
        maximumItemCost: 1,
        maximumTotalCost: 2_048
    )
}
