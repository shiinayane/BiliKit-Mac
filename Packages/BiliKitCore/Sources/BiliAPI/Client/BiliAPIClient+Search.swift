import BiliApplication
import BiliModels
import Foundation

extension BiliAPIClient {
    /// 搜索的一页，四个分类都经这里：综合走 `search/all/v2`，视频、专栏与用户走 `search/type`。
    ///
    /// 都签 WBI、按账户读取，本地无凭据时匿名请求同一 endpoint（实测四个分类匿名都可用）；缺 `buvid3` 会触发风控，网页端
    /// 读取的设备 Cookie 由请求管线在授权后附加。综合只发查询词与页码：它不认排序与发布日期（见 `SearchCriteria`）。
    public func search(request: SearchRequest) async throws -> SearchResultPage {
        guard request.criteria.isValid, request.page > 0 else {
            throw BiliAPIError.invalidRequest
        }
        let page = String(request.page)
        let pageSize = String(SearchCriteria.pageSize)
        switch request.criteria {
        case .video(let criteria):
            var parameters = [
                "search_type": "video",
                "keyword": criteria.query,
                "page": page,
                "page_size": pageSize,
                "order": criteria.order.apiValue,
                "duration": criteria.duration.apiValue
            ]
            if let range = criteria.publicationRange {
                parameters["pubtime_begin_s"] = String(range.beginTimestamp)
                parameters["pubtime_end_s"] = String(range.endTimestamp)
            }
            let payload: SearchPayload = try await signedSearch(
                path: BiliAccountReadPath.typeSearch,
                parameters: parameters
            )
            return try payload.model()
        case .all(let query):
            let payload: AllSearchPayload = try await signedSearch(
                path: BiliAccountReadPath.allSearch,
                parameters: ["keyword": query, "page": page]
            )
            return try payload.model()
        case .article(let query, let order):
            let payload: SearchTypePayload<SearchArticlePayload> = try await signedSearch(
                path: BiliAccountReadPath.typeSearch,
                parameters: [
                    "search_type": "article",
                    "keyword": query,
                    "page": page,
                    "page_size": pageSize,
                    "order": order.apiValue
                ]
            )
            return try payload.model { .articles($0.compactMap { $0.model() }) }
        case .user(let query, let order):
            var parameters = [
                "search_type": "bili_user",
                "keyword": query,
                "page": page,
                "page_size": pageSize
            ]
            if let value = order.apiValue {
                parameters["order"] = value
                parameters["order_sort"] = "0"
            }
            let payload: SearchTypePayload<SearchUserPayload> = try await signedSearch(
                path: BiliAccountReadPath.typeSearch,
                parameters: parameters
            )
            return try payload.model { .users($0.compactMap { $0.model() }) }
        }
    }

    /// 搜索 endpoint 共用的签名读取：账户读取、本地无凭据时匿名，Referer 为 www。
    func signedSearch<Payload: Decodable & Sendable>(
        path: String,
        parameters: [String: String]
    ) async throws -> Payload {
        try await signedRequest(
            path: path,
            parameters: { parameters },
            send: { url in
                try await getWithAuthorizationProvenance(
                    url: url,
                    referer: "https://www.bilibili.com/",
                    access: .accountRead(missingCredential: .useAnonymousRequest)
                ).payload
            }
        )
    }
}

extension ArticleSearchOrder {
    /// 专栏搜索排序在接口 `order` 参数里的取值。
    fileprivate var apiValue: String {
        switch self {
        case .relevance: "totalrank"
        case .newest: "pubdate"
        case .mostRead: "click"
        case .mostLiked: "attention"
        case .mostCommented: "scores"
        }
    }
}

extension UserSearchOrder {
    /// 用户搜索排序在接口 `order` 参数里的取值（配 `order_sort=0`，从高到低）；nil 是默认排序，不带这两个参数。
    fileprivate var apiValue: String? {
        switch self {
        case .relevance: nil
        case .mostFans: "fans"
        case .highestLevel: "level"
        }
    }
}
