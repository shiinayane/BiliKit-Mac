import Foundation

/// 搜索页工具栏的分类；番剧、影视、直播等不做。
public enum SearchCategory: Sendable, Hashable, CaseIterable, Identifiable {
    case all
    case video
    case article
    case user

    public var id: Self { self }
}

/// 专栏搜索的排序；BiliAPI 把它映射为接口的 `order` 参数。
public enum ArticleSearchOrder: Sendable, Hashable, CaseIterable, Identifiable {
    case relevance
    case newest
    case mostRead
    case mostLiked
    case mostCommented

    public var id: Self { self }
}

/// 用户搜索的排序（都从高到低）；BiliAPI 把它映射为接口的 `order` 与 `order_sort` 参数。
public enum UserSearchOrder: Sendable, Hashable, CaseIterable, Identifiable {
    case relevance
    case mostFans
    case highestLevel

    public var id: Self { self }
}

/// 一次搜索的完整条件，按分类区分；identity 只含这个分类的请求真正发出的参数。
///
/// 综合只带查询词：综合接口不认排序与发布日期（实测），带了排序或筛选的综合由会话改按 `.video` 提交。查询词由调用方
/// 按 `SearchText` 规范化后放进来（`.video` 由 `VideoSearchCriteria` 自己规范化），`isValid` 拒绝空词与超长的词。
public enum SearchCriteria: Sendable, Hashable {
    case all(query: String)
    case video(VideoSearchCriteria)
    case article(query: String, order: ArticleSearchOrder)
    case user(query: String, order: UserSearchOrder)

    /// 搜索每页条数，四个分类相同；API 客户端按它请求，Browse 按它校验响应。
    public static var pageSize: Int { VideoSearchCriteria.pageSize }

    public var query: String {
        switch self {
        case .all(let query), .article(let query, _), .user(let query, _): query
        case .video(let criteria): criteria.query
        }
    }

    /// 查询词非空、已规范化且不超过长度上限；视频另按 `VideoSearchCriteria.isValid`。
    public var isValid: Bool {
        switch self {
        case .all(let query), .article(let query, _), .user(let query, _):
            !query.isEmpty && query == SearchText.normalized(query)
                && SearchText.isWithinLimit(query)
        case .video(let criteria):
            criteria.isValid
        }
    }
}

/// 单次搜索请求：条件加页码；分页只改变 `page`。
public struct SearchRequest: Sendable, Hashable {
    public let criteria: SearchCriteria
    public let page: Int

    public init(criteria: SearchCriteria, page: Int) {
        self.criteria = criteria
        self.page = page
    }
}
