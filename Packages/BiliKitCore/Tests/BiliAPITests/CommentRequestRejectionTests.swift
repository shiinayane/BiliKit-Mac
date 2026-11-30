import BiliApplication
import BiliModels
import BiliNetworking
import Foundation
import Testing

@testable import BiliAPI

/// 参数不合规、客户端无法发出的评论请求是 `invalidRequest`，不是接口数据错误，也不发出业务请求；
/// 授权器 allowlist 拒绝的同类结果在 `CommentAPIClientTests` 固定。
///
/// 评论读取只发 `readableTypes` 里的评论区：
/// 视频与三种动态评论区照常发出，其他 `type` 在客户端拒绝。
@Suite(.timeLimit(.minutes(1)))
struct CommentRequestRejectionTests {
    @Test
    func malformedReplyPageRequestIsAnInvalidRequest() async {
        let transport = StubTransport(responses: [])
        let repository = BiliCommentRepository(client: BiliAPIClient(transport: transport))

        await #expect(throws: CommentReadError.invalidRequest) {
            try await repository.replies(
                for: .video(aid: 700_001),
                rootID: CommentID(rawValue: 102),
                page: 1,
                pageSize: 20
            )
        }
        #expect(transport.capturedRequests().isEmpty)
    }

    /// 图文、专栏与纯文字／转发动态的评论区与视频走同一个根评论接口，只换 `type` 与 `oid`。
    @Test(arguments: [11, 12, 17])
    func dynamicCommentSubjectsAreRequestedWithTheirType(type: Int) async throws {
        let transport = StubTransport(
            responses: [
                try fixtureResponse("nav"),
                jsonResponse(#"{"code":0,"data":{"cursor":{"is_end":true},"replies":[]}}"#)
            ]
        )
        let repository = BiliCommentRepository(
            client: BiliAPIClient(transport: transport, requestAuthorizer: StubAuthorizer())
        )

        let page = try await repository.rootComments(
            for: CommentSubjectIdentity(type: type, oid: 1_100_000_000_000_000_001),
            sort: .hot,
            after: nil
        )

        #expect(page.threads.isEmpty)
        let request = try #require(transport.capturedRequests().last)
        #expect(request.url.path == "/x/v2/reply/wbi/main")
        #expect(queryFields(request)["type"] == String(type))
        #expect(queryFields(request)["oid"] == "1100000000000000001")
    }

    /// 没有实测过的评论区（音频 14、收藏夹 19）不发请求。
    @Test(arguments: [0, 14, 19])
    func untestedCommentSubjectsAreRejectedBeforeAnyRequest(type: Int) async {
        let transport = StubTransport(responses: [])
        let repository = BiliCommentRepository(client: BiliAPIClient(transport: transport))

        await #expect(throws: CommentReadError.invalidRequest) {
            try await repository.rootComments(
                for: CommentSubjectIdentity(type: type, oid: 1),
                sort: .hot,
                after: nil
            )
        }
        #expect(transport.capturedRequests().isEmpty)
    }
}
