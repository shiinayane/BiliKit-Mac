import Foundation

/// 专栏搜索（`search/type` 的 `article`）里的一篇，由 BiliAPI 的 `SearchArticlePayload` 映射产生。
///
/// 接口只给作者名与 MID、不给头像；标题去掉高亮标签并解码 HTML 实体。`id` 是 `cv` 加 cv 号，在一份列表里唯一。
public struct SearchArticle: Identifiable, Sendable, Equatable {
    public var id: String { "cv\(cv)" }

    public let cv: Int64
    public let title: String
    /// 第一张封面图；没有时为 nil。
    public let coverURL: URL?
    /// 作者名；接口没给时为空串。
    public let authorName: String
    public let viewCount: Int64
    public let likeCount: Int64
    public let publishedAt: Date

    public init(
        cv: Int64,
        title: String,
        coverURL: URL?,
        authorName: String,
        viewCount: Int64,
        likeCount: Int64,
        publishedAt: Date
    ) {
        self.cv = cv
        self.title = title
        self.coverURL = coverURL
        self.authorName = authorName
        self.viewCount = viewCount
        self.likeCount = likeCount
        self.publishedAt = publishedAt
    }
}

/// 用户搜索（`search/type` 的 `bili_user`）里的一个人，也是综合搜索置顶的用户；由 BiliAPI 的 `SearchUserPayload` 映射产生。
///
/// 接口不给关注关系与大会员状态。`id` 是 MID 的十进制。
public struct SearchUser: Identifiable, Sendable, Equatable {
    public var id: String { String(owner.id) }

    public let owner: VideoOwner
    /// 签名；没有时为空串。
    public let signature: String
    public let fanCount: Int64
    public let videoCount: Int64
    /// 个人或机构认证的说明；没有认证时为 nil。
    public let officialDescription: String?
    /// 接口随这个人给的几个投稿（实测固定 3 个），作者都是他；综合置顶时显示在他下面。
    public let recentVideos: [SearchVideo]

    public init(
        owner: VideoOwner,
        signature: String,
        fanCount: Int64,
        videoCount: Int64,
        officialDescription: String?,
        recentVideos: [SearchVideo]
    ) {
        self.owner = owner
        self.signature = signature
        self.fanCount = fanCount
        self.videoCount = videoCount
        self.officialDescription = officialDescription
        self.recentVideos = recentVideos
    }
}

/// 搜索的一页：四个分类共用页码信息，条目按分类区分；页码、页大小与总数都来自接口，映射时拒绝非正页码与页大小、负总数。
public struct SearchResultPage: Sendable, Equatable {
    /// 一页的条目。
    public enum Results: Sendable, Equatable {
        /// 综合与视频；`topUsers` 只在综合的第一页非空（接口之后各页重复同一批，映射时丢弃）。
        case videos([SearchVideo], topUsers: [SearchUser])
        case articles([SearchArticle])
        case users([SearchUser])

        /// 这一页什么也没有（综合的置顶用户也算内容）。
        public var isEmpty: Bool {
            switch self {
            case .videos(let videos, let topUsers): videos.isEmpty && topUsers.isEmpty
            case .articles(let articles): articles.isEmpty
            case .users(let users): users.isEmpty
            }
        }
    }

    public let results: Results
    public let pageNumber: Int
    public let pageSize: Int
    public let totalResults: Int
    public let totalPages: Int

    public init(
        results: Results,
        pageNumber: Int,
        pageSize: Int,
        totalResults: Int,
        totalPages: Int
    ) {
        self.results = results
        self.pageNumber = pageNumber
        self.pageSize = pageSize
        self.totalResults = totalResults
        self.totalPages = totalPages
    }
}
