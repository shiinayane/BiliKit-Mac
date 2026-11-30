import BiliNetworking
import Foundation
import Testing

@testable import BiliAuth

/// 固定账户写授权器 JSON 正文 path（动态点赞）的契约。
///
/// 只放行与 `HTTPJSONBody` 编码逐字节相同、字段与类型精确的正文和动态页的固定 header；csrf 作为唯一的 query 加上、正文不动、
/// 只带 `SESSDATA`。请求自带 query、自带 csrf、多字段、类型不对、非规范编码、表单 Content-Type 或 www 的 Origin 都拒绝；表单
/// path 也不收 JSON 正文。
@Suite(.timeLimit(.minutes(1)))
struct BiliAccountWriteJSONAuthorizationTests {
    private static let path = "/x/dynamic/feed/dyn/thumb"
    private static let dynamicID = "900000000000000001"

    @Test(arguments: [Int64(1), 2])
    func exactLikeGetsCSRFAsTheOnlyQueryAndOnlySession(up: Int64) async throws {
        let body = try HTTPJSONBody.data(["dyn_id_str": .string(Self.dynamicID), "up": .integer(up)]
        )

        let authorized = try await Self.authorizer().authorize(
            try Self.request(body: body),
            boundTo: "42"
        )

        #expect(
            authorized.url.absoluteString
                == "https://api.bilibili.com\(Self.path)?csrf=FIXTURE_bili_jct_VALUE"
        )
        #expect(authorized.body == body)
        #expect(authorized.headers["Cookie"] == "SESSDATA=FIXTURE_SESSDATA_VALUE")
    }

    @Test(
        arguments: [
            // 请求自带 query（含自带 csrf）。
            ("query", #"{"dyn_id_str":"900000000000000001","up":1}"#, "?csrf=x", nil),
            // 正文自带 csrf、多出网页的统计字段。
            ("csrf", #"{"csrf":"x","dyn_id_str":"900000000000000001","up":1}"#, "", nil),
            ("spmid", #"{"dyn_id_str":"900000000000000001","spmid":"333","up":1}"#, "", nil),
            // 类型不对：up 是字符串、布尔、小数，动态 ID 是数字。
            ("up string", #"{"dyn_id_str":"900000000000000001","up":"1"}"#, "", nil),
            ("up bool", #"{"dyn_id_str":"900000000000000001","up":true}"#, "", nil),
            ("up float", #"{"dyn_id_str":"900000000000000001","up":1.0}"#, "", nil),
            ("id number", #"{"dyn_id_str":900000000000000001,"up":1}"#, "", nil),
            // 取值不对：切换（0）、动态 ID 形状不合法。
            ("toggle", #"{"dyn_id_str":"900000000000000001","up":0}"#, "", nil),
            ("bad id", #"{"dyn_id_str":"0","up":1}"#, "", nil),
            // 非规范编码：键序不同、多余空白、重复键。
            ("order", #"{"up":1,"dyn_id_str":"900000000000000001"}"#, "", nil),
            ("space", #"{"dyn_id_str": "900000000000000001","up":1}"#, "", nil),
            ("duplicate", #"{"dyn_id_str":"900000000000000001","up":2,"up":1}"#, "", nil),
            // header 不对：表单 Content-Type、www 的 Origin。
            (
                "form type", #"{"dyn_id_str":"900000000000000001","up":1}"#, "",
                ["Content-Type": "application/x-www-form-urlencoded"]
            ),
            (
                "www origin", #"{"dyn_id_str":"900000000000000001","up":1}"#, "",
                ["Origin": "https://www.bilibili.com"]
            )
        ] as [(String, String, String, [String: String]?)]
    )
    func anyOtherShapeIsRejected(
        label: String,
        body: String,
        query: String,
        headerOverrides: [String: String]?
    ) async throws {
        let request = try Self.request(
            body: Data(body.utf8),
            query: query,
            headerOverrides: headerOverrides ?? [:]
        )

        await #expect(throws: BiliRequestAuthorizationError.requestNotAllowed, "\(label)") {
            try await Self.authorizer().authorize(request, boundTo: "42")
        }
    }

    /// 表单 path 不因多了 JSON 格式而收 JSON 正文。
    @Test
    func formPathsStillRejectJSONBodies() async throws {
        let request = HTTPRequest(
            url: try #require(URL(string: "https://api.bilibili.com/x/v2/history/toview/add")),
            method: .post,
            headers: Self.headers().merging(
                ["Origin": "https://www.bilibili.com", "Referer": "https://www.bilibili.com/"]
            ) { $1 },
            body: try HTTPJSONBody.data(["aid": .integer(170_001)])
        )

        await #expect(throws: BiliRequestAuthorizationError.requestNotAllowed) {
            try await Self.authorizer().authorize(request, boundTo: "42")
        }
    }

    private static func authorizer() throws -> BiliAccountWriteRequestAuthorizer {
        BiliAccountWriteRequestAuthorizer(
            store: MemoryAccountCredentialStore(
                credential: try makeFixtureCredential(userID: "42")
            ),
            allowedPaths: Set(BiliAccountWriteRequestAuthorizer.schemas.keys)
        )
    }

    private static func headers() -> [String: String] {
        [
            "Accept": "application/json",
            "Content-Type": "application/json",
            "Origin": "https://t.bilibili.com",
            "Referer": "https://t.bilibili.com/",
            "User-Agent": HTTPUserAgent.browserCompatible
        ]
    }

    private static func request(
        body: Data,
        query: String = "",
        headerOverrides: [String: String] = [:]
    ) throws -> HTTPRequest {
        HTTPRequest(
            url: try #require(URL(string: "https://api.bilibili.com\(path)\(query)")),
            method: .post,
            headers: headers().merging(headerOverrides) { $1 },
            body: body
        )
    }
}
