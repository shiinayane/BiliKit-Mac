import BiliModels

/// 读哪一份动态：关注动态流的某种列表，或一个人空间里的动态。
public enum DynamicFeedSource: Sendable, Hashable {
    /// 关注的人的动态（「动态」来源）。
    case following(DynamicFeedFilter)
    /// 这个人（MID）空间里的动态（整页空间页的「动态」），按时间倒序，置顶的排第一。
    case space(memberID: Int64)
}

/// 动态的一页请求：读哪一份与上一页给出的游标（第一页为 nil）；同时是 `PagedVideoList` 的游标，翻页沿用同一份来源。
public struct DynamicFeedCursor: Sendable, Hashable {
    public let source: DynamicFeedSource
    public let offset: DynamicFeedOffset?

    public init(source: DynamicFeedSource, offset: DynamicFeedOffset? = nil) {
        self.source = source
        self.offset = offset
    }

    /// 关注动态流某种列表的一页。
    public init(filter: DynamicFeedFilter, offset: DynamicFeedOffset? = nil) {
        self.init(source: .following(filter), offset: offset)
    }
}

/// 远端给出的一页动态：本页能展示的动态、接口返回的原始条数与下一页游标（接口说没有更多时为 nil）。
public struct DynamicFeedRemotePage: Sendable, Equatable {
    public let items: [DynamicItem]
    /// 接口这一页返回的条数，含解码失败、折叠（`visible=false`）而丢掉的条目。
    ///
    /// 空页判断按它而不按 `items.count`：一页全是折叠项时后面仍可能有动态，仍给出下一页游标。
    public let rowCount: Int
    public let nextOffset: DynamicFeedOffset?

    public init(items: [DynamicItem], rowCount: Int, nextOffset: DynamicFeedOffset?) {
        self.items = items
        self.rowCount = rowCount
        self.nextOffset = nextOffset
    }
}

/// 关注动态流、空间动态与新动态数的读取 port；都只按账户读取，本地无凭据时失败、不匿名回退（空间动态未登录时接口返回
/// 空列表而不是错误，匿名请求会被误读成“没有动态”）。
///
/// 实现是 BiliAPI 的 `BiliDynamicFeedRepository`；失败抛出 `ContentApplicationError`，取消原样传播。
public protocol DynamicFeedRepository: Sendable {
    func page(_ cursor: DynamicFeedCursor) async throws -> DynamicFeedRemotePage
    /// 上次读取动态流之后的新动态数；读取动态流后服务端把它清零（实测）。
    func unreadCount() async throws -> Int
}

/// 动态流的读取规则：到底判断只写在这里，去重与条目上限由调用方的 `PagedVideoList` 承担。
public struct DynamicFeedUseCase: Sendable {
    private let repository: any DynamicFeedRepository

    public init(repository: any DynamicFeedRepository) {
        self.repository = repository
    }

    /// 读取 `cursor` 这一页，并给出下一页游标。
    ///
    /// 接口没给下一页游标或返回空页时到底；游标不前进（回环）由 `PagedVideoList` 识别。
    package func page(
        _ cursor: DynamicFeedCursor
    ) async throws -> VideoListPage<DynamicItem, DynamicFeedCursor> {
        let remote = try await repository.page(cursor)
        let next =
            remote.rowCount == 0
            ? nil
            : remote.nextOffset.map { DynamicFeedCursor(source: cursor.source, offset: $0) }
        return VideoListPage(items: remote.items, nextCursor: next)
    }

    public func unreadCount() async throws -> Int {
        try await repository.unreadCount()
    }
}

/// 按动态 ID 读一条动态的 port：只按账户读取，本地无凭据时失败、不匿名回退（调用方回到浏览器打开）。
///
/// 实现是 BiliAPI 的 `BiliDynamicFeedRepository`；失败（含条目被隐藏、内容认不出）抛出 `ContentApplicationError`，
/// 取消原样传播。
public protocol DynamicItemRepository: Sendable {
    func item(id: DynamicID) async throws -> DynamicItem
    /// 专栏 cv 号对应的动态 ID；查不到时失败。
    func dynamicID(forArticle cv: Int64) async throws -> DynamicID
}

/// 按动态 ID（或专栏 cv 号）读一条动态的入口：正文与评论里的动态与专栏链接在应用内打开时用。
public struct DynamicItemUseCase: Sendable {
    private let repository: any DynamicItemRepository

    public init(repository: any DynamicItemRepository) {
        self.repository = repository
    }

    public func item(id: DynamicID) async throws -> DynamicItem {
        try await repository.item(id: id)
    }

    /// 按专栏 cv 号读出这篇专栏的动态：先查动态 ID，再按 ID 读条目。
    public func item(forArticle cv: Int64) async throws -> DynamicItem {
        try await repository.item(id: try await repository.dynamicID(forArticle: cv))
    }
}
