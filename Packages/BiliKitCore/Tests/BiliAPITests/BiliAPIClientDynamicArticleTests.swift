import BiliApplication
import BiliModels
import BiliNetworking
import Foundation
import Testing

@testable import BiliAPI

/// 固定专栏正文的读取与映射。
///
/// 按动态 ID 不签 WBI 地按账户读取、带 `htmlNewStyle`；段落按 `para_type` 映射成块，文字节点
/// 拼成评论正文模型并带样式片段（字号档位、粗体、颜色），富文本节点与动态正文同一映射；认不出的段落是占位、形状不对的
/// 段落只丢掉它自己；只回 `fallback` 的旧版专栏是“旧格式”而不是失败。样本是手写的假数据。
struct BiliAPIClientDynamicArticleTests {
    @Test
    func articleIsUnsignedAccountReadByDynamicID() async throws {
        let transport = StubTransport(responses: [jsonResponse(Self.document(paragraphs: []))])
        let client = BiliAPIClient(transport: transport, requestAuthorizer: StubAuthorizer())

        _ = try await client.dynamicArticle(id: try Self.id)

        let request = try #require(transport.capturedRequests().first)
        #expect(request.url.path == "/x/polymer/web-dynamic/v1/opus/detail")
        let fields = queryFields(request)
        #expect(fields["id"] == "900000000000000001")
        #expect(fields["features"]?.contains("htmlNewStyle") == true)
        #expect(fields["w_rid"] == nil)
        #expect(request.headers["Cookie"] == StubAuthorizer.cookie)
    }

    @Test
    func paragraphsMapToBlocksAndWordsCarryStyles() async throws {
        let paragraphs = [
            #"""
            {"para_type":1,"format":{"align":1},"text":{"nodes":[
             \#(Self.word("小标题", extra: #","font_level":"large","style":{"bold":true}"#)),
             \#(Self.word("红字", extra: ##","color":"var(--Ga9, #FB7299)","dark_color":"#FF8FB0""##)),
             {"type":"TEXT_NODE_TYPE_RICH","rich":{"type":"RICH_TEXT_NODE_TYPE_BV","text":"视频","rid":"BV1xx411c7mD",
              "jump_url":"//www.bilibili.com/video/BV1xx411c7mD"}},
             \#(Self.word("\n"))]}}
            """#,
            #"{"para_type":8,"heading":{"nodes":[\#(Self.word("章节", fontSize: 22))]}}"#,
            #"{"para_type":2,"pic":{"pics":[{"url":"https://i0.hdslb.com/bfs/new_dyn/a.jpg","width":1200,"height":800}]}}"#,
            #"{"para_type":3,"line":{"pic":{"url":"https://i0.hdslb.com/bfs/x.png","height":20}}}"#,
            #"{"para_type":4,"text":{"nodes":[\#(Self.word("引用"))]}}"#,
            #"""
            {"para_type":5,"list":{"style":1,"items":[
             {"level":1,"order":1,"nodes":[\#(Self.word("第一"))]},
             {"level":2,"order":2,"nodes":[\#(Self.word("第二"))]}]}}
            """#,
            #"{"para_type":7,"code":{"lang":"swift","content":"let a = 1"}}"#,
            #"{"para_type":6,"link_card":{"card":{"type":"LINK_CARD_TYPE_VOTE","vote":{"title":"投票标题"}}}}"#,
            #"{"para_type":99,"unknown":{}}"#,
            #"{"para_type":1,"text":"不是对象"}"#
        ]

        let reading = try await Self.client(Self.document(paragraphs: paragraphs))
            .dynamicArticle(id: try Self.id)

        guard case .article(let article) = reading else {
            Issue.record("应是新版正文：\(reading)")
            return
        }
        #expect(article.title == "专栏标题")
        let blocks = article.blocks
        #expect(blocks.count == 9, "\(blocks)")
        guard case .text(let text, let alignment) = blocks.first else {
            Issue.record("第一块应是文字：\(blocks)")
            return
        }
        #expect(alignment == .center)
        #expect(text.content.message == "小标题红字视频")
        #expect(text.content.links.map(\.range) == [CommentTextRange(location: 5, length: 2)])
        #expect(
            text.styles == [
                DynamicArticleStyleSpan(
                    range: CommentTextRange(location: 0, length: 3),
                    style: DynamicArticleTextStyle(size: .large, isBold: true)
                ),
                DynamicArticleStyleSpan(
                    range: CommentTextRange(location: 3, length: 2),
                    style: DynamicArticleTextStyle(
                        color: DynamicArticleColor(light: 0xFB7299, dark: 0xFF8FB0)
                    )
                )
            ]
        )
        guard case .heading(let heading) = blocks[1] else {
            Issue.record("第二块应是标题：\(blocks[1])")
            return
        }
        // 只用字号表达的标题：22 推断为最大一档。
        #expect(heading.styles.map(\.style.size) == [.extraLarge])
        guard case .pictures(let pictures) = blocks[2] else {
            Issue.record("第三块应是图片：\(blocks[2])")
            return
        }
        #expect(pictures.map(\.pixelWidth) == [1200])
        #expect(pictures.map(\.pixelHeight) == [800])
        #expect(blocks[3] == .divider)
        guard case .quote(let quote) = blocks[4], case .list(let ordered, let items) = blocks[5]
        else {
            Issue.record("第五、六块应是引用与列表：\(blocks)")
            return
        }
        #expect(quote.content.message == "引用")
        #expect(ordered)
        #expect(items.map(\.level) == [1, 2])
        #expect(items.map(\.order) == [1, 2])
        #expect(blocks[6] == .code("let a = 1"))
        #expect(blocks[7] == .browserOnly(title: "投票标题"))
        #expect(blocks[8] == .unsupported)
    }

    @Test
    func onlyAFallbackIsTheLegacyFormatAndNothingIsADecodingFailure() async throws {
        let legacy = try await Self.client(#"{"code":0,"data":{"fallback":{"id":123,"type":2}}}"#)
            .dynamicArticle(id: try Self.id)
        #expect(legacy == .legacyFormat)

        await #expect(throws: BiliAPIError.self) {
            _ = try await Self.client(#"{"code":0,"data":{"item":{"modules":[]}}}"#)
                .dynamicArticle(id: try Self.id)
        }
    }

    private static var id: DynamicID {
        get throws { try #require(DynamicID(rawValue: "900000000000000001")) }
    }

    private static func client(_ body: String) -> BiliAPIClient {
        BiliAPIClient(
            transport: StubTransport(responses: [jsonResponse(body)]),
            requestAuthorizer: StubAuthorizer()
        )
    }

    private static func document(paragraphs: [String]) -> String {
        #"""
        {"code":0,"data":{"item":{"id_str":"900000000000000001","modules":[
         {"module_type":"MODULE_TYPE_TITLE","module_title":{"text":"专栏标题"}},
         {"module_type":"MODULE_TYPE_AUTHOR","module_author":{"name":"作者"}},
         {"module_type":"MODULE_TYPE_CONTENT","module_content":{"paragraphs":[\#(paragraphs.joined(separator: ","))]}}
        ]}}}
        """#
    }

    private static func word(_ words: String, fontSize: Int = 17, extra: String = "") -> String {
        let escaped = words.replacingOccurrences(of: "\n", with: "\\n")
        let fields = #""words":"\#(escaped)","font_size":\#(fontSize)\#(extra)"#
        return #"{"type":"TEXT_NODE_TYPE_WORD","word":{\#(fields)}}"#
    }
}
