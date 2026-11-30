import BiliApplication
import BiliModels
import BiliNetworking
import Foundation
import Testing

@testable import BiliAPI

/// 固定动态点赞的请求形状：网页新版 `dyn/thumb`，URL 不带 query，JSON 正文按 `HTTPJSONBody` 编码（授权器按同一编码核对），
/// Origin 与 Referer 是动态页；赞与取消分别发 `up` 1 与 2，不发切换。
struct BiliDynamicLikeRepositoryTests {
    @Test(arguments: [(true, Int64(1)), (false, 2)])
    func likeSendsTheWantedStateAsACanonicalJSONWrite(liked: Bool, up: Int64) async throws {
        let authorizer = StubSubjectBoundAuthorizer()
        let repository = BiliDynamicLikeRepository(
            client: BiliAPIClient(
                transport: StubTransport(responses: [statusResponse(code: 0)]),
                accountWriteAuthorizer: authorizer
            )
        )
        let id = try #require(DynamicID(rawValue: "900000000000000001"))

        try await repository.setLiked(liked, id: id, accountID: 42)

        let request = try #require(await authorizer.capturedRequests().last)
        #expect(request.url.absoluteString == "https://api.bilibili.com/x/dynamic/feed/dyn/thumb")
        #expect(request.method == .post)
        #expect(
            request.body
                == (try HTTPJSONBody.data(["dyn_id_str": .string(id.rawValue), "up": .integer(up)]))
        )
        #expect(request.headers["Content-Type"] == "application/json")
        #expect(request.headers["Origin"] == "https://t.bilibili.com")
        #expect(request.headers["Referer"] == "https://t.bilibili.com/")
    }
}
