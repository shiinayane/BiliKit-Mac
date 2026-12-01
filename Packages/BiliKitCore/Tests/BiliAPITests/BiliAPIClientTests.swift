import BiliApplication
import BiliModels
import BiliNetworking
import Foundation
import Testing

@testable import BiliAPI

/// 固定请求授权与 WBI 签名契约：账户读取 endpoint 只授权自己的请求、取 key 的 nav 不带凭据，
/// 网页端读取在授权器的 Cookie 之后带设备 Cookie，本地凭据失败时失败关闭，签名被拒只刷新一次 key、
/// HTTP 403 不刷新，-101 只对实际带凭据的请求算凭据失效。
struct BiliAPIClientTests {
    @Test(arguments: AccountReadCase.all)
    func accountReadEndpointsAuthorizeOnlyTheirOwnRequest(
        _ testCase: AccountReadCase
    ) async throws {
        let transport = StubTransport(responses: try testCase.responses())
        let authorizer = StubAuthorizer()
        let client = BiliAPIClient(
            transport: transport,
            requestAuthorizer: authorizer,
            deviceCookies: StubDeviceCookies(),
            timestampProvider: { 1_700_000_000 }
        )

        try await testCase.call(client)

        let requests = transport.capturedRequests()
        #expect(await authorizer.capturedPaths() == [testCase.path])
        #expect(requests.last?.url.path == testCase.path)
        // 设备 Cookie 排在授权器给出的 Cookie 之后，不经授权器。
        #expect(
            requests.last?.headers["Cookie"]
                == "\(StubAuthorizer.cookie); \(StubDeviceCookies.cookie)"
        )
        // WBI key 的 nav 请求不带凭据，只带设备 Cookie。
        #expect(
            requests.dropLast().allSatisfy { $0.headers["Cookie"] == StubDeviceCookies.cookie }
        )
    }

    @Test
    func searchUsesWBIAndNormalizesEndpointQuirks() async throws {
        let transport = StubTransport(
            responses: [
                try fixtureResponse("search")
            ],
            answersWBINavOnce: true
        )
        let client = BiliAPIClient(
            transport: transport,
            timestampProvider: { 1_700_000_000 }
        )

        let page = try await search(client, " macOS !'()* 测试 ")

        #expect(page.totalResults == 3)
        #expect(page.videos.count == 2)
        #expect(page.videos[0].title == "学习macOS 'A' <测试>")
        #expect(page.videos[0].durationSeconds == 3_723)
        #expect(page.videos[0].coverURL?.scheme == "https")
        #expect(page.videos[1].durationSeconds == 754)

        let requests = transport.businessRequests()
        #expect(requests.map(\.url.path) == ["/x/web-interface/wbi/search/type"])
        let request = try #require(requests.first)
        let searchQuery = URLComponents(
            url: request.url,
            resolvingAgainstBaseURL: false
        )?.queryItems
        #expect(searchQuery?.first(where: { $0.name == "keyword" })?.value == "macOS  测试")
        #expect(searchQuery?.first(where: { $0.name == "wts" })?.value == "1700000000")
        #expect(searchQuery?.first(where: { $0.name == "w_rid" })?.value?.count == 32)
    }

    @Test
    func webReadsCarryTheDeviceCookieOnAnonymousAndAuthorizedPaths() async throws {
        let transport = StubTransport(
            responses: [
                try fixtureResponse("nav"),
                try fixtureResponse("search"),
                try fixtureResponse("search")
            ]
        )
        let client = BiliAPIClient(
            transport: transport,
            requestAuthorizer: StubAuthorizer(.fail(.missingCredential), .authorize),
            deviceCookies: StubDeviceCookies(),
            timestampProvider: { 1_700_000_000 }
        )

        _ = try await search(client, "macOS")
        _ = try await search(client, "Swift")

        let requests = transport.capturedRequests()
        #expect(requests.count == 3)
        // 无凭据时（nav 与匿名回退）只有设备 Cookie；登录后排在授权器给出的 Cookie 之后。
        #expect(requests[0].headers["Cookie"] == StubDeviceCookies.cookie)
        #expect(requests[1].headers["Cookie"] == StubDeviceCookies.cookie)
        #expect(
            requests[2].headers["Cookie"]
                == "\(StubAuthorizer.cookie); \(StubDeviceCookies.cookie)"
        )
    }

    /// 热搜、联想与「正在看」人数不与账户请求共用设备标识，注入了设备 Cookie 也什么都不带。
    @Test
    func unlinkedReadsCarryNoCookieEvenWithADeviceIdentity() async throws {
        let transport = StubTransport(
            responses: [
                jsonResponse(#"{"code":0,"data":{"trending":{"list":[]}}}"#),
                jsonResponse(#"{"code":0,"data":{"tag":[]}}"#),
                jsonResponse(#"{"code":0,"data":{"total":"1","count":"1"}}"#)
            ]
        )
        let client = BiliAPIClient(
            transport: transport,
            requestAuthorizer: StubAuthorizer(),
            deviceCookies: StubDeviceCookies()
        )

        _ = try? await client.trendingSearchKeywords(limit: 10)
        _ = try? await client.searchSuggestions(for: "macOS")
        _ = try? await client.onlineViewerText(
            for: PlaybackItemIdentity(bvid: "BV1FixtureA1", cid: 900_001)
        )

        let requests = transport.capturedRequests()
        #expect(requests.count == 3)
        #expect(requests.allSatisfy { $0.headers["Cookie"] == nil })
    }

    @Test(arguments: [
        (HTTPRequestAuthorizationFailureKind.invalidCredential, BiliAPIError.authenticationInvalid),
        (.unavailable, .authorizationUnavailable),
        (.denied, .invalidRequest)
    ])
    func searchFailsClosedForCredentialFailure(
        kind: HTTPRequestAuthorizationFailureKind,
        expected: BiliAPIError
    ) async throws {
        let transport = StubTransport(responses: [], answersWBINavOnce: true)
        let client = BiliAPIClient(
            transport: transport,
            requestAuthorizer: StubAuthorizer(.fail(kind)),
            timestampProvider: { 1_700_000_000 }
        )

        await #expect(throws: expected) {
            try await search(client)
        }
        #expect(transport.businessRequests().isEmpty)
    }

    @Test
    func searchRejectsNegativeDuration() async throws {
        let response = try fixtureResponse("search")
        let source = try #require(
            String(data: response.body, encoding: .utf8)
        )
        let body = try #require(
            source.replacingOccurrences(
                of: "\"duration\": \"01:02:03\"",
                with: "\"duration\": \"-01:02:03\""
            ).data(using: .utf8)
        )
        let transport = StubTransport(
            responses: [
                HTTPResponse(
                    statusCode: response.statusCode,
                    headers: response.headers,
                    body: body
                )
            ],
            answersWBINavOnce: true
        )
        let client = BiliAPIClient(
            transport: transport,
            timestampProvider: { 1_700_000_000 }
        )

        let page = try await search(client, "macOS")

        #expect(page.videos[0].durationSeconds == nil)
    }

    /// 弹幕数缺 `danmaku` 时取旧字段 `video_review`，两者都缺按 0；一条结果缺字段不让整页失败。
    @Test
    func searchDanmakuFallsBackWithoutFailingThePage() async throws {
        let response = try fixtureResponse("search")
        let source = try #require(String(data: response.body, encoding: .utf8))
        let body = try #require(
            source
                .replacingOccurrences(of: "\"danmaku\": 56", with: "\"video_review\": 56")
                .replacingOccurrences(of: "\"danmaku\": 90", with: "\"unrelated\": 90")
                .data(using: .utf8)
        )
        let transport = StubTransport(
            responses: [
                HTTPResponse(
                    statusCode: response.statusCode,
                    headers: response.headers,
                    body: body
                )
            ],
            answersWBINavOnce: true
        )
        let client = BiliAPIClient(transport: transport, timestampProvider: { 1_700_000_000 })

        let page = try await search(client, "macOS")

        #expect(page.videos.map(\.statistics.danmakuCount).prefix(2) == [56, 0])
    }

    /// HTTP 403 是风控而不是 key 过期：按受限失败关闭，不换 key 再请求。
    @Test
    func httpForbiddenFailsClosedWithoutRefreshingWBIKey() async throws {
        let transport = StubTransport(
            responses: [
                try fixtureResponse("nav"),
                HTTPResponse(statusCode: 403, body: Data())
            ]
        )
        let client = BiliAPIClient(
            transport: transport,
            timestampProvider: { 1_700_000_000 }
        )

        await #expect(throws: BiliAPIError.httpStatus(403)) {
            try await search(client)
        }
        #expect(
            transport.capturedRequests().map(\.url.path) == [
                StubTransport.wbiNavPath,
                "/x/web-interface/wbi/search/type"
            ]
        )
    }

    @Test(arguments: [
        jsonResponse(#"{"code":-403,"message":"访问权限不足","data":{"unexpected":true}}"#),
        jsonResponse(#"{"code":0,"message":"0","ttl":1,"data":{"v_voucher":"voucher_fixture"}}"#)
    ])
    func signatureRejectionRefreshesWBIKeyOnce(rejection: HTTPResponse) async throws {
        let transport = StubTransport(
            responses: [
                try fixtureResponse("nav"),
                rejection,
                try fixtureResponse("nav-refreshed"),
                try fixtureResponse("search")
            ]
        )
        let client = BiliAPIClient(
            transport: transport,
            requestAuthorizer: StubAuthorizer(),
            deviceCookies: StubDeviceCookies(),
            timestampProvider: { 1_700_000_000 }
        )

        let page = try await search(client)

        #expect(page.videos.count == 2)
        let requests = transport.capturedRequests()
        #expect(
            requests.map(\.url.path) == [
                StubTransport.wbiNavPath,
                "/x/web-interface/wbi/search/type",
                StubTransport.wbiNavPath,
                "/x/web-interface/wbi/search/type"
            ]
        )
        let searches = [requests[1], requests[3]]
        #expect(
            searches.allSatisfy {
                $0.headers["Cookie"]
                    == "\(StubAuthorizer.cookie); \(StubDeviceCookies.cookie)"
            }
        )
        let signatures = searches.map {
            URLComponents(url: $0.url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "w_rid" })?.value
        }
        #expect(signatures[0] != nil)
        #expect(signatures[0] != signatures[1])
    }

    /// -101 只在请求实际带凭据发出时才是凭据失效；没有授权器或本地无凭据而匿名回退的请求收到 -101
    /// 只说明接口要求登录，按“需要登录”处理，不触发账户复核。
    @Test(
        arguments: [
            (nil, BiliAPIError.authorizationRequired),
            (.fail(.missingCredential), .authorizationRequired),
            (.authorize, .authenticationInvalid)
        ] as [(StubAuthorizer.Outcome?, BiliAPIError)]
    )
    func notLoggedInMeansInvalidCredentialOnlyForAuthenticatedRequests(
        outcome: StubAuthorizer.Outcome?,
        expected: BiliAPIError
    ) async {
        let client = BiliAPIClient(
            transport: StubTransport(
                responses: [jsonResponse(#"{"code":-101,"message":"fixture"}"#)],
                answersWBINavOnce: true
            ),
            requestAuthorizer: outcome.map { StubAuthorizer($0) }
        )

        await #expect(throws: expected) {
            try await client.videoDetail(for: "BV1FixtureA1")
        }
    }

    /// 本套件各文件共用的搜索调用。
    func search(
        _ client: BiliAPIClient,
        _ query: String = "macOS"
    ) async throws -> SearchResultPage {
        try await client.search(
            request: SearchRequest(criteria: .video(VideoSearchCriteria(query: query)), page: 1)
        )
    }
}

/// 每个账户读取 endpoint 只授权自己的请求；WBI endpoint 前置的 nav 请求保持匿名。
struct AccountReadCase: Sendable, CustomTestStringConvertible {
    static let all: [AccountReadCase] = [
        AccountReadCase(
            path: "/x/web-interface/wbi/search/type",
            responses: { [try fixtureResponse("nav"), try fixtureResponse("search")] },
            call: {
                _ = try await $0.search(
                    request: SearchRequest(
                        criteria: .video(VideoSearchCriteria(query: "macOS")),
                        page: 1
                    )
                )
            }
        ),
        AccountReadCase(
            path: "/x/web-interface/wbi/search/all/v2",
            responses: { [try fixtureResponse("nav"), try fixtureResponse("search-all")] },
            call: {
                _ = try await $0.search(
                    request: SearchRequest(criteria: .all(query: "macOS"), page: 1)
                )
            }
        ),
        AccountReadCase(
            path: "/x/v2/dm/wbi/web/seg.so",
            responses: {
                [try fixtureResponse("nav"), try hexFixtureResponse("danmaku-segment-minimal")]
            },
            call: {
                _ = try await $0.danmakuSegmentData(
                    index: 1,
                    for: PlaybackItemIdentity(bvid: "BV1FixtureA1", cid: 900_001)
                )
            }
        ),
        AccountReadCase(
            path: "/x/web-interface/popular",
            responses: { [try fixtureResponse("popular")] },
            call: { _ = try await $0.popular(page: 1, pageSize: 20) }
        ),
        AccountReadCase(
            path: "/x/web-interface/wbi/view",
            responses: { [try fixtureResponse("nav"), try fixtureResponse("view")] },
            call: { _ = try await $0.videoDetail(for: "BV1FixtureA1") }
        ),
        AccountReadCase(
            path: "/x/web-interface/archive/related",
            responses: { [try fixtureResponse("related")] },
            call: { _ = try await $0.relatedVideos(to: "BV1FixtureA1") }
        ),
        AccountReadCase(
            path: "/x/web-interface/card",
            responses: { [try fixtureResponse("uploader-card")] },
            call: { _ = try await $0.uploaderCard(for: 10_001) }
        ),
        AccountReadCase(
            path: "/x/player/wbi/playurl",
            responses: { [try fixtureResponse("nav"), try fixtureResponse("playurl")] },
            call: { _ = try await $0.playback(for: "BV1FixtureA1", cid: 900_001) }
        ),
        AccountReadCase(
            path: "/x/web-interface/history/cursor",
            responses: { [try fixtureResponse("history")] },
            call: { _ = try await $0.watchHistory(pageSize: 20) }
        ),
        AccountReadCase(
            path: "/x/web-interface/history/search",
            responses: { [jsonResponse(#"{"code":0,"data":{"has_more":false,"list":null}}"#)] },
            call: { _ = try await $0.watchHistory(WatchHistoryQuery(keyword: "猫"), pageSize: 20) }
        ),
        AccountReadCase(
            path: "/x/v2/history/toview/web",
            responses: { [try fixtureResponse("nav"), try fixtureResponse("watchlater")] },
            call: { _ = try await $0.watchLater(request: WatchLaterRequest()) }
        ),
        AccountReadCase(
            path: "/x/v3/fav/folder/created/list-all",
            responses: { [try fixtureResponse("favorite-folders")] },
            call: { _ = try await $0.favoriteFolders(ownerID: 10_001) }
        ),
        AccountReadCase(
            path: "/x/v3/fav/resource/list",
            responses: { [try fixtureResponse("favorite-resources")] },
            call: {
                _ = try await $0.favoriteFolderPage(request: FavoriteFolderRequest(folderID: 3001))
            }
        )
    ]

    let path: String
    let responses: @Sendable () throws -> [HTTPResponse]
    let call: @Sendable (BiliAPIClient) async throws -> Void

    var testDescription: String { path }
}

extension SearchResultPage {
    /// 视频搜索页的条目；其他分类为空。
    var videos: [SearchVideo] {
        if case .videos(let videos, _) = results { videos } else { [] }
    }
}
