import BiliApplication
import BiliModels

/// 搜索工作集已加载的条目，按条件的分类区分：综合与视频是视频列表（综合另带第一页的置顶用户），专栏与用户各一种列表。
///
/// 一份搜索工作集只装一种列表，由第一页请求的分类决定（`init(emptyFor:)`）；响应的条目种类与列表不符时 `merge` 返回
/// false，调用方按无效响应处理。去重键分别是 BVID、`cv` 号与 MID，其余分页规则同 `PagedVideoList`。
enum SearchListing: Sendable, Equatable {
    case videos(PagedVideoList<SearchVideo, FeedRequest>, topUsers: [SearchUser])
    case articles(PagedVideoList<SearchArticle, FeedRequest>)
    case users(PagedVideoList<SearchUser, FeedRequest>)

    init(emptyFor criteria: SearchCriteria) {
        switch criteria {
        case .all, .video: self = .videos(PagedVideoList(stallPolicy: .stop), topUsers: [])
        case .article: self = .articles(PagedVideoList(stallPolicy: .stop))
        case .user: self = .users(PagedVideoList(stallPolicy: .stop))
        }
    }

    /// 没有任何可显示的内容（综合的置顶用户也算内容）；搜索页据此显示空结果。
    var isEmpty: Bool {
        switch self {
        case .videos(let list, let topUsers): list.items.isEmpty && topUsers.isEmpty
        case .articles(let list): list.items.isEmpty
        case .users(let list): list.items.isEmpty
        }
    }

    var pagination: FeedPaginationPresentation {
        switch self {
        case .videos(let list, _): FeedPaginationPresentation(list)
        case .articles(let list): FeedPaginationPresentation(list)
        case .users(let list): FeedPaginationPresentation(list)
        }
    }

    var isRefreshing: Bool {
        switch self {
        case .videos(let list, _): list.isRefreshing
        case .articles(let list): list.isRefreshing
        case .users(let list): list.isRefreshing
        }
    }

    mutating func beginLoadMore() -> FeedRequest? {
        switch self {
        case .videos(var list, let topUsers):
            defer { self = .videos(list, topUsers: topUsers) }
            return list.beginLoadMore()
        case .articles(var list):
            defer { self = .articles(list) }
            return list.beginLoadMore()
        case .users(var list):
            defer { self = .users(list) }
            return list.beginLoadMore()
        }
    }

    mutating func failLoadMore(_ error: ContentApplicationError) {
        switch self {
        case .videos(var list, let topUsers):
            list.failLoadMore(error)
            self = .videos(list, topUsers: topUsers)
        case .articles(var list):
            list.failLoadMore(error)
            self = .articles(list)
        case .users(var list):
            list.failLoadMore(error)
            self = .users(list)
        }
    }

    mutating func cancelPendingWork() {
        switch self {
        case .videos(var list, let topUsers):
            list.cancelPendingWork()
            self = .videos(list, topUsers: topUsers)
        case .articles(var list):
            list.cancelPendingWork()
            self = .articles(list)
        case .users(var list):
            list.cancelPendingWork()
            self = .users(list)
        }
    }

    mutating func beginRefresh() {
        switch self {
        case .videos(var list, let topUsers):
            list.beginRefresh()
            self = .videos(list, topUsers: topUsers)
        case .articles(var list):
            list.beginRefresh()
            self = .articles(list)
        case .users(var list):
            list.beginRefresh()
            self = .users(list)
        }
    }

    /// 并入属于 `criteria` 的一页；`requested` 为 nil 时是第一页（首次加载或刷新成功），否则是加载更多请求的那一页。
    ///
    /// 置顶用户只随第一页替换：加载更多不改它（接口之后各页重复同一批，映射层已丢弃）。条目种类与列表不符时不改动并返回 false。
    mutating func merge(
        _ page: SearchResultPage,
        criteria: SearchCriteria,
        requested: FeedRequest?
    ) -> Bool {
        // 按页码翻页：未到总页数时下一页沿用同一条件。
        let next: FeedRequest? =
            page.pageNumber < page.totalPages
            ? .search(SearchRequest(criteria: criteria, page: page.pageNumber + 1))
            : nil
        switch (self, page.results) {
        case (.videos(var list, let topUsers), .videos(let videos, let pageUsers)):
            list.merge(
                VideoListPage(items: videos, nextCursor: next),
                requested: requested,
                key: \.bvid
            )
            self = .videos(list, topUsers: requested == nil ? pageUsers : topUsers)
        case (.articles(var list), .articles(let articles)):
            list.merge(
                VideoListPage(items: articles, nextCursor: next),
                requested: requested,
                key: \.id
            )
            self = .articles(list)
        case (.users(var list), .users(let users)):
            list.merge(
                VideoListPage(items: users, nextCursor: next),
                requested: requested,
                key: \.id
            )
            self = .users(list)
        default:
            return false
        }
        return true
    }
}
