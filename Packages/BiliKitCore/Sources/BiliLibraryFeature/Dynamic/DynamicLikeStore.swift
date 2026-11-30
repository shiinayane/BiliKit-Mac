import BiliModels
import Observation

/// 一个窗口里动态的赞：用户点了赞或取消之后，列表与详情按本地改动显示，不等服务端读回。
///
/// 由 `DynamicFeedSession` 持有，列表与详情页共用一份，换号、登出与关窗时随会话清空（`reset`）。拥有按动态 ID 的本地改动与
/// 改动代次；不拥有写入（App 的写入协调者乐观 `set`，失败或取消时凭返回的 `Change` 回滚），其他窗口确认成功的写入经效果
/// 路由 `confirm` 过来。只在主线程使用。
///
/// - 显示（`displayed`）：赞的状态取本地改动；计数只在条目自己的状态与本地改动不同时加减一，相同时（服务端已读回这次改动）
///   照条目的数，所以重新加载列表后不会多算一次。服务端写后立刻读到的赞数会晚一拍，不为此再读。
/// - `revision`：每次 `set` 与 `confirm` 递增并记在那一项上；`rollback` 只在那一项仍是这次改动时生效，之后的改动或别的窗口
///   确认的结果不被一次迟到的回滚抹掉。
@MainActor
@Observable
public final class DynamicLikeStore {
    /// 一次乐观改动：回滚时放回 `previous`（nil 是原来没有本地改动）。
    public struct Change: Sendable, Equatable {
        let id: DynamicID
        let previous: Bool?
        let revision: UInt64
    }

    private struct Entry: Equatable {
        let isLiked: Bool
        let revision: UInt64
    }

    private var entries: [DynamicID: Entry] = [:]
    @ObservationIgnored private var revision: UInt64 = 0

    public init() {}

    /// 按本地改动显示的条目；没有改动时原样返回。
    public func displayed(_ item: DynamicItem) -> DynamicItem {
        guard let entry = entries[item.id], entry.isLiked != item.stats.viewerLiked else {
            return item
        }
        var displayed = item
        displayed.stats = DynamicStats(
            forwardCount: item.stats.forwardCount,
            commentCount: item.stats.commentCount,
            likeCount: max(0, item.stats.likeCount + (entry.isLiked ? 1 : -1)),
            viewerLiked: entry.isLiked
        )
        return displayed
    }

    /// 界面此刻显示的是否已赞；点赞按钮据此决定发赞还是取消。
    public func isLiked(_ item: DynamicItem) -> Bool {
        entries[item.id]?.isLiked ?? item.stats.viewerLiked
    }

    /// 乐观改动：先按 `isLiked` 显示，返回回滚用的凭据。
    public func set(_ isLiked: Bool, for id: DynamicID) -> Change {
        let change = Change(id: id, previous: entries[id]?.isLiked, revision: nextRevision())
        entries[id] = Entry(isLiked: isLiked, revision: change.revision)
        return change
    }

    /// 写入失败或取消：那一项仍是这次改动时放回改动前的样子，否则不动。
    public func rollback(_ change: Change) {
        guard entries[change.id]?.revision == change.revision else { return }
        entries[change.id] = change.previous.map { Entry(isLiked: $0, revision: nextRevision()) }
    }

    /// 另一个窗口确认了这条动态的赞。
    public func confirm(_ isLiked: Bool, for id: DynamicID) {
        entries[id] = Entry(isLiked: isLiked, revision: nextRevision())
    }

    /// 换号、登出与关窗：丢掉全部本地改动。
    public func reset() {
        entries.removeAll()
        revision &+= 1
    }

    private func nextRevision() -> UInt64 {
        revision &+= 1
        return revision
    }
}
