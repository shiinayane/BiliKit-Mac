import BiliApplication
import BiliModels
import BiliNetworking
import Foundation
import Testing

@testable import BiliAPI

/// 固定动态流读取的契约：列表与新动态数都是不签 WBI 的账户读取、本地无凭据时不发请求；还有更多却没给游标时整页
/// 失败；折叠项与映射不出的条目不展示但计入原始条数；主体按 major 类型分派、认不出的给浏览器卡片；转发只嵌一层、原动态
/// 失效时带说明、可用时带自己的评论区；只有普通作者有 MID，大会员状态取作者的 `vip.status`；富文本按节点映射为评论
/// 正文（显示文字取 `text`，表情、@、视频与外链按评论的同一分类）。
///
/// 空间动态是同一套映射，按这个人的 MID 读 `feed/space`，同样只按账户读取；置顶条目带「置顶」标记。
struct BiliAPIClientDynamicTests {
    @Test(arguments: [(DynamicFeedFilter.all, "all"), (.video, "video"), (.article, "article")])
    func feedPageIsUnsignedAccountReadWithTypeAndOffset(
        filter: DynamicFeedFilter,
        type: String
    ) async throws {
        let transport = StubTransport(responses: [jsonResponse(Self.page(items: []))])
        let client = BiliAPIClient(transport: transport, requestAuthorizer: StubAuthorizer())

        let offset = DynamicFeedOffset(rawValue: "1100000000000000001")
        _ = try await client.dynamicFeedPage(DynamicFeedCursor(filter: filter, offset: offset))

        let request = try #require(transport.capturedRequests().first)
        #expect(transport.capturedRequests().count == 1)
        #expect(request.url.path == "/x/polymer/web-dynamic/v1/feed/all")
        let fields = queryFields(request)
        #expect(fields["type"] == type)
        #expect(fields["offset"] == "1100000000000000001")
        #expect(fields["features"]?.contains("itemOpusStyle") == true)
        #expect(fields["w_rid"] == nil)
        #expect(request.headers["Cookie"] == StubAuthorizer.cookie)
    }

    @Test
    func spacePageIsUnsignedAccountReadOfThatMember() async throws {
        let transport = StubTransport(responses: [jsonResponse(Self.page(items: []))])
        let client = BiliAPIClient(transport: transport, requestAuthorizer: StubAuthorizer())

        let offset = DynamicFeedOffset(rawValue: "1100000000000000001")
        _ = try await client.dynamicFeedPage(
            DynamicFeedCursor(source: .space(memberID: 36_081_646), offset: offset)
        )

        let request = try #require(transport.capturedRequests().first)
        #expect(request.url.path == "/x/polymer/web-dynamic/v1/feed/space")
        let fields = queryFields(request)
        #expect(fields["host_mid"] == "36081646")
        #expect(fields["offset"] == "1100000000000000001")
        #expect(fields["type"] == nil)
        #expect(fields["w_rid"] == nil)
        #expect(fields["features"]?.contains("itemOpusStyle") == true)
        #expect(request.headers["Referer"] == "https://space.bilibili.com/36081646/dynamic")
        #expect(request.headers["Cookie"] == StubAuthorizer.cookie)
    }

    @Test
    func pinnedItemIsMarked() async throws {
        let items = try await Self.items([
            Self.item(id: "1", major: Self.opus(pictures: 0), tag: "置顶"),
            Self.item(id: "2", major: Self.opus(pictures: 0))
        ])

        #expect(items.map(\.isPinned) == [true, false])
    }

    @Test
    func unreadCountReadsTheUpdateNumberWithoutABaseline() async throws {
        let transport = StubTransport(
            responses: [jsonResponse(#"{"code":0,"data":{"update_num":12}}"#)]
        )
        let client = BiliAPIClient(transport: transport, requestAuthorizer: StubAuthorizer())

        #expect(try await client.dynamicUnreadCount() == 12)
        let request = try #require(transport.capturedRequests().first)
        #expect(request.url.path == "/x/polymer/web-dynamic/v1/feed/all/update")
        #expect(queryFields(request)["update_baseline"] == "0")
    }

    @Test
    func missingCredentialFailsBeforeAnyRequest() async {
        let transport = StubTransport(responses: [])
        let client = BiliAPIClient(
            transport: transport,
            requestAuthorizer: StubAuthorizer(.fail(.missingCredential))
        )

        await #expect(throws: BiliAPIError.authorizationRequired) {
            try await client.dynamicFeedPage(DynamicFeedCursor(filter: .all))
        }
        // 空间动态未登录时接口返回空列表而不是错误，所以同样不匿名请求。
        await #expect(throws: BiliAPIError.authorizationRequired) {
            try await client.dynamicFeedPage(DynamicFeedCursor(source: .space(memberID: 42)))
        }
        await #expect(throws: BiliAPIError.authorizationRequired) {
            try await client.dynamicUnreadCount()
        }
        #expect(transport.capturedRequests().isEmpty)
    }

    @Test
    func pageKeepsVisibleItemsAndCountsEveryRow() async throws {
        let body = Self.page(
            items: [
                Self.item(id: "1", major: Self.opus(pictures: 0)),
                Self.item(id: "2", visible: false, major: Self.opus(pictures: 0)),
                #"{"id_str":"3"}"#,
                Self.item(id: "4", major: #"{"type":"MAJOR_TYPE_NONE","none":{"tips":"失效"}}"#)
            ],
            hasMore: true,
            offset: "1099999999999999999"
        )
        let page = try await Self.client(body).dynamicFeedPage(DynamicFeedCursor(filter: .all))

        #expect(page.items.map(\.id.rawValue) == ["1"])
        #expect(page.rowCount == 4)
        #expect(page.nextOffset?.rawValue == "1099999999999999999")
    }

    /// 分页游标的用例：has_more、offset 字段与期望（nil 表示到底，"throws" 表示整页失败）。
    private static let offsetCases: [(Bool, String, String?)] = [
        (false, #""offset":"""#, nil),
        (true, #""offset":"""#, "throws"),
        (true, #""offset":"abc""#, "throws"),
        (true, #""offset":null"#, "throws")
    ]

    /// 还有更多却没给合规游标时整页失败，免得把“还有”当成到底；没有更多时不读游标。
    @Test(arguments: offsetCases)
    func nextOffsetFollowsHasMore(hasMore: Bool, offsetField: String, expected: String?) async {
        let body = #"{"code":0,"data":{"has_more":\#(hasMore),\#(offsetField),"items":[]}}"#
        let result = await Result {
            try await Self.client(body).dynamicFeedPage(DynamicFeedCursor(filter: .all))
        }

        switch result {
        case .success(let page):
            #expect(expected == nil)
            #expect(page.nextOffset == nil)
        case .failure(let error):
            #expect(expected == "throws")
            #expect(error as? BiliAPIError == .decodingFailed)
        }
    }

    @Test
    func opusArticleAndVideoMajorsMapToTheirBodies() async throws {
        let video = #"""
            {"type":"MAJOR_TYPE_ARCHIVE","archive":{"bvid":"BV1xx411c7mD","aid":"2","title":"视频",
             "cover":"http://i0.hdslb.com/bfs/archive/c.jpg","duration_text":"01:02",
             "stat":{"play":"1.8万","danmaku":"--"}}}
            """#
        let collection = #"{"type":"MAJOR_TYPE_UGC_SEASON","ugc_season":{"aid":2,"title":"合集"}}"#
        let items = try await Self.items([
            Self.item(id: "1", major: Self.opus(pictures: 2)),
            Self.item(
                id: "2",
                type: "DYNAMIC_TYPE_ARTICLE",
                basic: Self.basic(type: 12, oid: "77"),
                major: Self.opus(pictures: 1, title: "专栏标题")
            ),
            Self.item(id: "3", type: "DYNAMIC_TYPE_AV", major: video),
            Self.item(id: "4", major: collection)
        ])

        guard case .pictures(let pictures) = items[0].content.body else {
            Issue.record("Expected pictures")
            return
        }
        #expect(pictures.map(\.pixelWidth) == [100, 100])
        #expect(items[0].content.text?.message == "摘要")
        guard case .article(let covers) = items[1].content.body else {
            Issue.record("Expected article")
            return
        }
        #expect(covers.count == 1)
        #expect(items[1].content.title == "专栏标题")
        #expect(items[1].commentSubject == CommentSubjectIdentity(type: 12, oid: 77))
        #expect(
            items[2].content.body
                == .video(
                    DynamicVideo(
                        bvid: "BV1xx411c7mD",
                        title: "视频",
                        coverURL: URL(string: "https://i0.hdslb.com/bfs/archive/c.jpg"),
                        durationSeconds: 62,
                        viewCount: 18_000,
                        danmakuCount: nil
                    )
                )
        )
        // 合集更新只给 av 号，在本地换算成 BV 号。
        guard case .video(let collectionVideo) = items[3].content.body else {
            Issue.record("Expected collection video")
            return
        }
        #expect(collectionVideo.bvid == BiliVideoAID.bvid(fromAID: 2))
    }

    @Test
    func unsupportedMajorsBecomeBrowserCards() async throws {
        let items = try await Self.items([
            Self.item(id: "1", major: #"{"type":"MAJOR_TYPE_LIVE","live":{"title":"直播间"}}"#),
            Self.item(id: "2", major: #"{"type":"MAJOR_TYPE_DRAW","draw":{"items":[]}}"#),
            Self.item(id: "3", major: #"{"type":"MAJOR_TYPE_SOMETHING_NEW"}"#)
        ])

        let expected: [DynamicBody] = [
            .browserOnly(.live, title: "直播间"),
            .browserOnly(.other, title: nil),
            .browserOnly(.other, title: nil)
        ]
        #expect(items.map(\.content.body) == expected)
    }

    @Test
    func forwardEmbedsOneLevelAndMarksDeletedOriginals() async throws {
        let original = #"""
            {"id_str":"9","type":"DYNAMIC_TYPE_DRAW","basic":\#(Self.basic(type: 11, oid: "600")),
             "modules":{
             "module_author":{"mid":5,"name":"原作者","type":"AUTHOR_TYPE_NORMAL"},
             "module_dynamic":{"major":\#(Self.opus(pictures: 0))}},
             "orig":{"id_str":"8","modules":{"module_author":{"name":"更早"}}}}
            """#
        let deleted = #"""
            {"type":"DYNAMIC_TYPE_NONE","modules":{"module_author":{"name":""},
             "module_dynamic":{"major":{"type":"MAJOR_TYPE_NONE","none":{"tips":"源动态已被作者删除"}}}}}
            """#
        let items = try await Self.items([
            Self.item(
                id: "1",
                type: "DYNAMIC_TYPE_FORWARD",
                description: Self.richText([Self.textNode("转发语")]),
                original: original
            ),
            Self.item(id: "2", type: "DYNAMIC_TYPE_FORWARD", original: deleted)
        ])

        #expect(items[0].content.text?.message == "转发语")
        #expect(items[0].content.body == .pictures([]))
        guard case .available(let id, let content, let commentSubject) = items[0].forward else {
            Issue.record("Expected available original")
            return
        }
        #expect(id?.rawValue == "9")
        #expect(content.author.memberID == 5)
        #expect(commentSubject == CommentSubjectIdentity(type: 11, oid: 600))
        #expect(items[1].forward == .unavailable(message: "源动态已被作者删除"))
    }

    @Test
    func onlyNormalAuthorsHaveAMemberIDVIPStatusAndStatsMapCounts() async throws {
        let items = try await Self.items([
            Self.item(id: "1", authorType: "AUTHOR_TYPE_PGC", major: Self.opus(pictures: 0)),
            Self.item(id: "2", authorVIPStatus: 1, major: Self.opus(pictures: 0))
        ])

        #expect(items[0].content.author.memberID == nil)
        #expect(items[1].content.author.memberID == 42)
        // 动态作者的大会员字段叫 `status`（评论与名片叫 `vipStatus`），1 才是有效的大会员。
        #expect(!items[0].content.author.isVIP)
        #expect(items[1].content.author.isVIP)
        #expect(items[1].content.author.publishedAt == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(
            items[1].stats
                == DynamicStats(forwardCount: 1, commentCount: 2, likeCount: 3, viewerLiked: true)
        )
    }

    @Test(arguments: [(11, true), (17, true), (1, true), (14, false), (19, false)])
    func commentSubjectOnlyForReadableTypes(type: Int, readable: Bool) async throws {
        let items = try await Self.items([
            Self.item(
                id: "1",
                basic: Self.basic(type: type, oid: "123"),
                major: Self.opus(pictures: 0)
            )
        ])

        #expect(
            items[0].commentSubject
                == (readable ? CommentSubjectIdentity(type: type, oid: 123) : nil)
        )
    }

    @Test
    func richTextNodesMapToCommentContent() async throws {
        let nodes = [
            Self.textNode("看"),
            #"{"type":"RICH_TEXT_NODE_TYPE_EMOJI","text":"[笑]","orig_text":"[笑]","emoji":{"icon_url":"https://i0.hdslb.com/bfs/emote/a.png","size":1}}"#,
            #"{"type":"RICH_TEXT_NODE_TYPE_AT","text":"@甲 ","orig_text":"@甲 ","rid":"301"}"#,
            #"{"type":"RICH_TEXT_NODE_TYPE_WEB","text":"网页链接","orig_text":"https://example.invalid/x","jump_url":"//www.bilibili.com/video/BV1xx411c7mD"}"#,
            ##"{"type":"RICH_TEXT_NODE_TYPE_TOPIC","text":"#话题#","orig_text":"#话题#","jump_url":"//search.bilibili.com/all?keyword=x"}"##,
            #"{"type":"RICH_TEXT_NODE_TYPE_LOTTERY","text":"互动抽奖","orig_text":"互动抽奖","rid":"1"}"#,
            Self.textNode("\n\n")
        ]
        let items = try await Self.items([
            Self.item(id: "1", description: Self.richText(nodes), major: Self.opus(pictures: 0))
        ])
        let content = try #require(items[0].content.text)

        #expect(content.message == "看[笑]@甲 网页链接#话题#互动抽奖")
        #expect(content.emotes.map(\.range) == [CommentTextRange(location: 1, length: 3)])
        #expect(content.emotes.first?.size == .standard)
        let linkRanges = [
            CommentTextRange(location: 4, length: 2),
            CommentTextRange(location: 7, length: 4),
            CommentTextRange(location: 11, length: 4)
        ]
        #expect(content.links.map(\.range) == linkRanges)
        #expect(
            content.links[0].target
                == .member(CommentAuthor(id: CommentAuthorID(rawValue: "301"), name: "甲"))
        )
        let video = CommentLinkTarget.video(bvid: "BV1xx411c7mD", page: nil, startSeconds: nil)
        #expect(content.links[1].target == video)
        guard case .external = content.links[2].target else {
            Issue.record("Expected the topic to open in the browser")
            return
        }
    }

    /// 按 ID 读单条动态：不签 WBI 的账户读取，条目映射与动态流相同；回来的条目不是请求的那条、或被隐藏时按失败处理
    /// （链接据此回到浏览器打开）。
    @Test
    func itemByIDIsUnsignedAccountReadAndOnlyTheRequestedVisibleItemCounts() async throws {
        func detail(_ item: String) -> String { #"{"code":0,"data":{"item":\#(item)}}"# }
        let id = try #require(DynamicID(rawValue: "900000000000000002"))
        let major = Self.opus(pictures: 1)
        let transport = StubTransport(
            responses: [jsonResponse(detail(Self.item(id: id.rawValue, major: major)))]
        )
        let client = BiliAPIClient(transport: transport, requestAuthorizer: StubAuthorizer())

        let item = try await client.dynamicItem(id: id)

        #expect(item.id == id)
        let request = try #require(transport.capturedRequests().first)
        #expect(request.url.path == "/x/polymer/web-dynamic/v1/detail")
        let fields = queryFields(request)
        #expect(fields["id"] == id.rawValue)
        #expect(fields["features"]?.contains("itemOpusStyle") == true)
        #expect(fields["w_rid"] == nil)
        #expect(request.headers["Cookie"] == StubAuthorizer.cookie)
        for other in [
            Self.item(id: "900000000000000003", major: major),
            Self.item(id: id.rawValue, visible: false, major: major)
        ] {
            await #expect(throws: BiliAPIError.decodingFailed) {
                try await Self.client(detail(other)).dynamicItem(id: id)
            }
        }
    }

    /// 按 cv 号查专栏的动态 ID：不签 WBI 的账户读取，只认合规的 `dyn_id_str`，没有时失败（链接回到浏览器）。
    @Test
    func articleLookupIsUnsignedAccountReadAndNeedsADynamicID() async throws {
        let transport = StubTransport(
            responses: [
                jsonResponse(#"{"code":0,"data":{"type":4,"dyn_id_str":"900000000000000004"}}"#)
            ]
        )
        let client = BiliAPIClient(transport: transport, requestAuthorizer: StubAuthorizer())

        #expect(try await client.dynamicID(forArticle: 12_345_678).rawValue == "900000000000000004")
        let request = try #require(transport.capturedRequests().first)
        #expect(request.url.path == "/x/article/view")
        #expect(queryFields(request)["id"] == "12345678")
        #expect(queryFields(request)["w_rid"] == nil)
        #expect(request.headers["Cookie"] == StubAuthorizer.cookie)
        for body in [#"{"code":0,"data":{"type":0}}"#, #"{"code":0,"data":{"dyn_id_str":"0"}}"#] {
            await #expect(throws: BiliAPIError.decodingFailed) {
                try await Self.client(body).dynamicID(forArticle: 1)
            }
        }
    }

    private static func client(_ body: String) -> BiliAPIClient {
        BiliAPIClient(
            transport: StubTransport(responses: [jsonResponse(body)]),
            requestAuthorizer: StubAuthorizer()
        )
    }

    private static func items(_ items: [String]) async throws -> [DynamicItem] {
        try await client(page(items: items)).dynamicFeedPage(DynamicFeedCursor(filter: .all)).items
    }

    private static func page(
        items: [String],
        hasMore: Bool = false,
        offset: String = ""
    ) -> String {
        let items = items.joined(separator: ",")
        let fields = #""has_more":\#(hasMore),"offset":"\#(offset)","items":[\#(items)]"#
        return #"{"code":0,"data":{\#(fields)}}"#
    }

    private static func item(
        id: String,
        type: String = "DYNAMIC_TYPE_DRAW",
        visible: Bool = true,
        basic: String? = nil,
        authorType: String = "AUTHOR_TYPE_NORMAL",
        authorVIPStatus: Int = 0,
        description: String = "null",
        major: String = "null",
        original: String? = nil,
        tag: String? = nil
    ) -> String {
        let basic = basic ?? Self.basic(type: 11, oid: "500")
        let original = original.map { #","orig":\#($0)"# } ?? ""
        let tag = tag.map { #","module_tag":{"text":"\#($0)"}"# } ?? ""
        return #"""
            {"id_str":"\#(id)","type":"\#(type)","visible":\#(visible),"basic":\#(basic),"modules":{
             "module_author":{"mid":42,"name":"作者","face":"https://i0.hdslb.com/bfs/face/a.jpg",
              "pub_action":"","pub_ts":1700000000,"type":"\#(authorType)",
              "vip":{"status":\#(authorVIPStatus),"type":2,"nickname_color":"#FB7299"}},
             "module_dynamic":{"desc":\#(description),"major":\#(major),"additional":null},
             "module_stat":{"forward":{"count":1},"comment":{"count":2},"like":{"count":3,"status":true}}\#(tag)}\#(original)}
            """#
    }

    private static func basic(type: Int, oid: String) -> String {
        #"{"comment_type":\#(type),"comment_id_str":"\#(oid)"}"#
    }

    private static func opus(pictures: Int, title: String? = nil) -> String {
        let pics = (0..<pictures).map {
            #"{"url":"http://i0.hdslb.com/bfs/new_dyn/\#($0).jpg","width":100,"height":80}"#
        }
        let title = title.map { #""\#($0)""# } ?? "null"
        return #"""
            {"type":"MAJOR_TYPE_OPUS","opus":{"title":\#(title),"summary":\#(richText([textNode("摘要")])),
             "pics":[\#(pics.joined(separator: ","))]}}
            """#
    }

    private static func richText(_ nodes: [String]) -> String {
        #"{"rich_text_nodes":[\#(nodes.joined(separator: ","))],"text":""}"#
    }

    private static func textNode(_ text: String) -> String {
        let escaped = text.replacingOccurrences(of: "\n", with: "\\n")
        return #"{"type":"RICH_TEXT_NODE_TYPE_TEXT","text":"\#(escaped)","orig_text":"x"}"#
    }
}
