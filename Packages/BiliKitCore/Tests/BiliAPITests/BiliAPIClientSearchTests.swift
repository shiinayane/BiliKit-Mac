import BiliApplication
import BiliModels
import BiliNetworking
import Foundation
import Testing

@testable import BiliAPI

/// 固定搜索各分类的请求与映射契约：综合只发查询词与页码、置顶用户只取第一页、只留视频与用户模块；专栏与用户按分类带
/// `search_type` 与排序参数；没有结果时缺 `result` 字段也是空页，映射失败的条目丢弃而不让整页失败。
struct BiliAPIClientSearchTests {
    @Test(arguments: [1, 2])
    func allSearchSendsOnlyKeywordAndPageAndTakesTopUsersFromFirstPage(page: Int) async throws {
        let source = try fixtureText("search-all")
            .replacingOccurrences(of: #""page": 1,"#, with: #""page": \#(page),"#)
        let transport = StubTransport(responses: [jsonResponse(source)], answersWBINavOnce: true)
        let client = BiliAPIClient(transport: transport, timestampProvider: { 1_700_000_000 })

        let result = try await client.search(
            request: SearchRequest(criteria: .all(query: "测试"), page: page)
        )

        let request = try #require(transport.businessRequests().first)
        #expect(request.url.path == "/x/web-interface/wbi/search/all/v2")
        #expect(
            Set(queryItems(request).keys) == ["keyword", "page", "wts", "w_rid"]
        )
        guard case .videos(let videos, let topUsers) = result.results else {
            Issue.record("综合应映射为视频")
            return
        }
        #expect(videos.map(\.bvid) == ["BV1SearchA01"])
        #expect(videos.first?.title == "综合里的视频")
        if page == 1 {
            let user = try #require(topUsers.first)
            #expect(topUsers.count == 1)
            #expect(user.owner.avatarURL?.scheme == "https")
            #expect(user.officialDescription == "手写的认证说明")
            #expect(user.recentVideos.map(\.bvid) == ["BV1UserVidA1"])
            #expect(user.recentVideos.first?.statistics.viewCount == 4_321)
            #expect(user.recentVideos.first?.owner.id == 30001)
        } else {
            #expect(topUsers.isEmpty)
        }
    }

    @Test(
        arguments: [
            (SearchCriteria.article(query: "测试", order: .relevance), "article", "totalrank", nil),
            (.article(query: "测试", order: .mostLiked), "article", "attention", nil),
            (.user(query: "测试", order: .relevance), "bili_user", nil, nil),
            (.user(query: "测试", order: .mostFans), "bili_user", "fans", "0"),
            (.user(query: "测试", order: .highestLevel), "bili_user", "level", "0")
        ] as [(SearchCriteria, String, String?, String?)]
    )
    func categorySearchSendsItsTypeAndOrder(
        criteria: SearchCriteria,
        searchType: String,
        order: String?,
        orderSort: String?
    ) async throws {
        let fixture = searchType == "article" ? "search-article" : "search-user-empty"
        let transport = StubTransport(
            responses: [try fixtureResponse(fixture)],
            answersWBINavOnce: true
        )
        let client = BiliAPIClient(transport: transport, timestampProvider: { 1_700_000_000 })

        _ = try await client.search(request: SearchRequest(criteria: criteria, page: 1))

        let request = try #require(transport.businessRequests().first)
        let items = queryItems(request)
        #expect(request.url.path == "/x/web-interface/wbi/search/type")
        #expect(items["search_type"] == searchType)
        #expect(items["keyword"] == "测试")
        #expect(items["page_size"] == "20")
        #expect(items["order"] == order)
        #expect(items["order_sort"] == orderSort)
    }

    @Test
    func articleResultsMapAndUserPageWithoutResultIsEmpty() async throws {
        let transport = StubTransport(
            responses: [
                try fixtureResponse("search-article"),
                try fixtureResponse("search-user-empty")
            ],
            answersWBINavOnce: true
        )
        let client = BiliAPIClient(transport: transport, timestampProvider: { 1_700_000_000 })

        let articles = try await client.search(
            request: SearchRequest(criteria: .article(query: "测试", order: .relevance), page: 1)
        )
        let users = try await client.search(
            request: SearchRequest(criteria: .user(query: "测试", order: .relevance), page: 1)
        )

        guard case .articles(let items) = articles.results else {
            Issue.record("专栏应映射为专栏")
            return
        }
        let article = try #require(items.first)
        #expect(items.count == 1)
        #expect(article.cv == 40001)
        #expect(article.title == "手写的专栏 '样本'")
        #expect(article.authorName == "测试作者丙")
        #expect(article.coverURL?.scheme == "https")
        #expect(users.results == .users([]))
        #expect(users.totalPages == 0)
    }

    @Test
    func pageWithoutPagingFieldsFailsInsteadOfLookingEmpty() async throws {
        let transport = StubTransport(
            responses: [jsonResponse(#"{"code":0,"message":"0","data":{"result":[]}}"#)],
            answersWBINavOnce: true
        )
        let client = BiliAPIClient(transport: transport, timestampProvider: { 1_700_000_000 })

        await #expect(throws: BiliAPIError.decodingFailed) {
            try await client.search(
                request: SearchRequest(criteria: .user(query: "测试", order: .relevance), page: 1)
            )
        }
    }

    private func fixtureText(_ name: String) throws -> String {
        try #require(String(data: try fixtureResponse(name).body, encoding: .utf8))
    }

    private func queryItems(_ request: HTTPRequest) -> [String: String] {
        let components = URLComponents(url: request.url, resolvingAgainstBaseURL: false)
        let items = components?.queryItems ?? []
        return Dictionary(
            items.map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { first, _ in first }
        )
    }
}
