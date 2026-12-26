import BiliApplication
import BiliModels
import BiliNetworking
import Foundation
import Testing

@testable import BiliAPI

/// 固定观看历史契约：按分类请求（全部、视频、专栏），行按业务类型映射为稿件、专栏或不可用条目（认不出的行跳过、不让
/// 整页失败），沿游标翻页；关键词不为空时在分类里搜索、按页码翻页；设备按 `dt` 区分，上次看到第一个分 P 时带出它的 CID；
/// 页大小越界、游标损坏、拿另一种读取的游标或没有授权器时在发请求前失败。
struct BiliAPIClientHistoryTests {
    @Test
    func historyMapsRowsByBusinessAndFollowsCursor() async throws {
        let transport = StubTransport(
            responses: [
                try fixtureResponse("history"),
                try fixtureResponse("history")
            ]
        )
        let client = BiliAPIClient(
            transport: transport,
            requestAuthorizer: StubAuthorizer()
        )

        let videos = WatchHistoryQuery(filter: .video)
        let page = try await client.watchHistory(videos, pageSize: 2)

        #expect(page.items.map(\.id) == ["BV1HistoryA1", "pgc:1700000100", "BV1HistoryB2"])
        #expect(page.items[0].title == "手写历史视频 '甲' <测试>")
        #expect(
            page.items[0].content
                == .video(
                    bvid: "BV1HistoryA1",
                    progressSeconds: 125,
                    durationSeconds: 600,
                    firstPageCID: 900_201
                )
        )
        // 番剧是不可用条目；接口用 -1 表示已看完，按整段时长；历史的 CID 是上次看到的那一 P，不是第一个分 P 时不作提示。
        #expect(page.items[1].content == .unavailable(.pgc(label: nil)))
        #expect(
            page.items[2].content
                == .video(
                    bvid: "BV1HistoryB2",
                    progressSeconds: 300,
                    durationSeconds: 300,
                    firstPageCID: nil
                )
        )
        #expect(page.items[0].coverURL?.scheme == "https")
        #expect(page.items[0].owner?.avatarURL?.scheme == "https")
        #expect(page.items[2].owner?.avatarURL == nil)
        #expect(page.items.map(\.device) == [.phone, nil, .web])
        let continuation = try #require(page.continuation)
        _ = try await client.watchHistory(
            videos,
            after: continuation,
            pageSize: 2
        )

        let requests = transport.capturedRequests()
        let request = try #require(requests.first)
        #expect(request.url.path == "/x/web-interface/history/cursor")
        #expect(request.headers["Referer"] == "https://www.bilibili.com/account/history")
        let query = URLComponents(
            url: request.url,
            resolvingAgainstBaseURL: false
        )?.queryItems
        #expect(query?.contains(URLQueryItem(name: "max", value: "0")) == true)
        #expect(query?.contains(URLQueryItem(name: "ps", value: "2")) == true)
        #expect(query?.contains(URLQueryItem(name: "type", value: "archive")) == true)
        let continuationQuery = URLComponents(
            url: requests[1].url,
            resolvingAgainstBaseURL: false
        )?.queryItems
        #expect(
            continuationQuery?.contains(
                URLQueryItem(name: "max", value: "1700000001")
            ) == true
        )
        #expect(
            continuationQuery?.contains(
                URLQueryItem(name: "business", value: "archive")
            ) == true
        )
    }

    /// 三个分类各请求网页历史对应的 `type`。
    @Test(arguments: [
        (WatchHistoryFilter.all, "all"), (.video, "archive"), (.article, "article")
    ])
    func historyRequestsTheFiltersCategory(filter: WatchHistoryFilter, type: String) async throws {
        let transport = StubTransport(responses: [try fixtureResponse("history")])
        let client = BiliAPIClient(transport: transport, requestAuthorizer: StubAuthorizer())

        _ = try await client.watchHistory(WatchHistoryQuery(filter: filter), pageSize: 20)

        let request = try #require(transport.capturedRequests().first)
        let query = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(query?.contains(URLQueryItem(name: "type", value: type)) == true)
    }

    /// 专栏的 `oid` 是 cv 号、封面在 `covers`；文集按上次读到的那一篇（`cid`）打开、ID 与单篇专栏不同；直播等字段不全
    /// 的行是不可用条目；缺 `history` 或标题的行（含稿件）跳过，不让整页失败。
    @Test
    func historyMapsArticlesAndSkipsUnreadableRows() async throws {
        let transport = StubTransport(
            responses: [
                jsonResponse(
                    #"""
                    {"code":0,"data":{"cursor":{"max":1,"view_at":1,"business":"article"},"list":[
                      {"title":"专栏甲","cover":"","covers":["https://i0.hdslb.com/bfs/article/FIXTURE_A.png"],
                       "author_name":"作者甲","author_mid":10001,"view_at":1700000300,"badge":"专栏",
                       "history":{"oid":54000001,"business":"article","dt":2}},
                      {"title":"文集乙","covers":[],"author_name":"作者乙","author_mid":10002,"view_at":1700000200,
                       "history":{"oid":900,"cid":54000002,"business":"article-list"}},
                      {"title":"直播间","cover":"https://i0.hdslb.com/bfs/live/FIXTURE.jpg","author_name":"主播",
                       "view_at":1700000100,"history":{"oid":3001,"business":"live"}},
                      {"title":"缺身份的行","view_at":1700000050},
                      {"title":"","author_name":"作者","author_mid":1,"view_at":1700000045,"progress":1,"duration":10,
                       "history":{"bvid":"BV1HistoryBad","business":"archive"}},
                      {"title":"","view_at":1700000040,"history":{"oid":54000003,"business":"article"}}
                    ]}}
                    """#
                ),
                jsonResponse(
                    #"{"code":0,"data":{"cursor":{"max":1,"view_at":1,"business":"article"},"list":[]}}"#
                )
            ]
        )
        let client = BiliAPIClient(transport: transport, requestAuthorizer: StubAuthorizer())

        let query = WatchHistoryQuery(filter: .all)
        let page = try await client.watchHistory(query, pageSize: 20)

        #expect(page.items.map(\.id) == ["cv54000001", "article-list:900", "live:3001"])
        #expect(
            page.items.map(\.content) == [
                .article(cv: 54_000_001), .article(cv: 54_000_002), .unavailable(.unsupported)
            ]
        )
        #expect(
            page.items[0].coverURL?.absoluteString
                == "https://i0.hdslb.com/bfs/article/FIXTURE_A.png"
        )
        #expect(page.items[0].owner?.name == "作者甲")
        #expect(page.items[0].device == .web)
        // 短页仍可能有更早的记录；下一页原始列表为空时，即使回显游标也应结束。
        let continuation = try #require(page.continuation)
        let last = try await client.watchHistory(query, after: continuation, pageSize: 20)
        #expect(last.continuation == nil)
    }

    /// 有关键词时在分类里搜索：`business` 跟随分类，`has_more` 时下一页是 `pn` 加一；没有结果的页 `list` 为 null；列表
    /// 的游标不能拿来翻搜索结果，反之亦然。
    @Test
    func historySearchPagesByPageNumberAndRejectsTheOtherModesToken() async throws {
        let row =
            #"{"title":"视频甲","author_name":"作者","author_mid":1,"view_at":1700000000,"progress":1,"duration":10,"history":{"bvid":"BV1HistoryA1","business":"archive"}}"#
        let transport = StubTransport(
            responses: [
                jsonResponse(
                    #"{"code":0,"data":{"has_more":true,"page":{"pn":1,"total":21},"list":[\#(row)]}}"#
                ),
                jsonResponse(
                    #"{"code":0,"data":{"has_more":false,"page":{"pn":2,"total":21},"list":null}}"#
                ),
                try fixtureResponse("history")
            ]
        )
        let client = BiliAPIClient(transport: transport, requestAuthorizer: StubAuthorizer())
        let search = WatchHistoryQuery(filter: .article, keyword: "关键词")

        let first = try await client.watchHistory(search, pageSize: 20)
        let continuation = try #require(first.continuation)
        let second = try await client.watchHistory(search, after: continuation, pageSize: 20)
        let listPage = try await client.watchHistory(
            WatchHistoryQuery(filter: .article),
            pageSize: 2
        )

        #expect(first.items.map(\.id) == ["BV1HistoryA1"])
        #expect(second.items.isEmpty)
        #expect(second.continuation == nil)
        let requests = transport.capturedRequests()
        #expect(requests[0].url.path == "/x/web-interface/history/search")
        let queries = requests.prefix(2).map {
            URLComponents(url: $0.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        }
        #expect(queries[0].contains(URLQueryItem(name: "pn", value: "1")))
        #expect(queries[0].contains(URLQueryItem(name: "keyword", value: "关键词")))
        #expect(queries[0].contains(URLQueryItem(name: "business", value: "article")))
        #expect(queries[1].contains(URLQueryItem(name: "pn", value: "2")))

        let cursorToken = try #require(listPage.continuation)
        await #expect(throws: BiliAPIError.invalidRequest) {
            try await client.watchHistory(search, after: cursorToken, pageSize: 20)
        }
        await #expect(throws: BiliAPIError.invalidRequest) {
            try await client.watchHistory(
                WatchHistoryQuery(filter: .article),
                after: continuation,
                pageSize: 20
            )
        }
        #expect(transport.capturedRequests().count == 3)
    }

    /// 搜索词按 unreserved 编码：`+` 不能原样留在 query 里，服务端会把它当成空格。
    @Test
    func historySearchKeywordKeepsPlusSigns() async throws {
        let transport = StubTransport(
            responses: [jsonResponse(#"{"code":0,"data":{"has_more":false,"list":null}}"#)]
        )
        let client = BiliAPIClient(transport: transport, requestAuthorizer: StubAuthorizer())

        _ = try await client.watchHistory(WatchHistoryQuery(keyword: "C++ 入门"), pageSize: 20)

        let query = try #require(
            transport.capturedRequests().first?.url.query(percentEncoded: true)
        )
        #expect(query.contains("keyword=C%2B%2B%20%E5%85%A5%E9%97%A8"))
    }

    /// 历史的观看设备按 `dt` 区分；缺失、未知取值或形状不对时没有设备，不影响整条历史。
    @Test(arguments: [
        (#","dt":3"#, WatchHistoryDevice?.some(.phone)),
        (#","dt":6"#, .pad),
        (#","dt":"2""#, .web),
        (#","dt":33"#, .tv),
        (#","dt":0"#, nil),
        (#","dt":true"#, nil),
        ("", nil)
    ])
    func historyDeviceComesFromTheDeviceType(field: String, expected: WatchHistoryDevice?) throws {
        let payload = try JSONDecoder().decode(
            WatchHistoryIdentityPayload.self,
            from: Data(#"{"bvid":"BV1HistoryA1","business":"archive"\#(field)}"#.utf8)
        )

        #expect(payload.device == expected)
    }

    @Test
    func historyAcceptsMinimumAndMaximumPageSizeAndRejectsOutOfRangeBeforeTransport()
        async throws
    {
        let transport = StubTransport(
            responses: [
                try fixtureResponse("history"),
                try fixtureResponse("history")
            ]
        )
        let client = BiliAPIClient(
            transport: transport,
            requestAuthorizer: StubAuthorizer()
        )

        _ = try await client.watchHistory(pageSize: 1)
        _ = try await client.watchHistory(pageSize: 30)

        let validRequests = transport.capturedRequests()
        #expect(validRequests.count == 2)
        let minimumQuery = URLComponents(
            url: validRequests[0].url,
            resolvingAgainstBaseURL: false
        )?.queryItems
        let maximumQuery = URLComponents(
            url: validRequests[1].url,
            resolvingAgainstBaseURL: false
        )?.queryItems
        #expect(minimumQuery?.contains(URLQueryItem(name: "ps", value: "1")) == true)
        #expect(maximumQuery?.contains(URLQueryItem(name: "ps", value: "30")) == true)

        for pageSize in [31, 0, -1] {
            await #expect(throws: BiliAPIError.invalidRequest) {
                try await client.watchHistory(pageSize: pageSize)
            }
        }
        #expect(transport.capturedRequests().count == 2)
    }

    @Test
    func historyFailsClosedBeforeTransportWithoutAuthorizer() async {
        let transport = StubTransport(responses: [])
        let client = BiliAPIClient(transport: transport)

        await #expect(throws: BiliAPIError.authorizationRequired) {
            try await client.watchHistory(pageSize: 20)
        }
        #expect(transport.capturedRequests().isEmpty)
    }

    @Test
    func historyRejectsMalformedContinuationBeforeTransport() async {
        let transport = StubTransport(responses: [])
        let client = BiliAPIClient(
            transport: transport,
            requestAuthorizer: StubAuthorizer()
        )

        await #expect(throws: BiliAPIError.invalidRequest) {
            try await client.watchHistory(
                after: WatchHistoryContinuation(rawValue: "not-a-valid-token"),
                pageSize: 20
            )
        }
        #expect(transport.capturedRequests().isEmpty)
    }
}
