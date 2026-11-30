import BiliModels
import BiliNetworking
import Foundation

/// 动态点赞：网页新版 `dyn/thumb`，JSON 正文，经账户写授权器绑定窗口账户（见 `BiliAccountWritePath.dynamicLike`）。
extension BiliAPIClient {
    /// 动态页的地址：点赞请求的 Origin 与 Referer 都用它，与实测时的网页请求一致。
    private static let dynamicPageOrigin = "https://t.bilibili.com"
    private static let dynamicPageReferer = "https://t.bilibili.com/"

    /// 让 `accountID` 赞上（`liked` 为 true）或取消赞这条动态；按要的结果发 `up=1` 或 `up=2`，不发切换。
    public func setDynamicLiked(_ liked: Bool, id: DynamicID, accountID: Int64) async throws {
        guard hasAccountWriteAuthorizer else {
            throw BiliAPIError.authorizationRequired
        }
        guard accountID > 0 else {
            throw BiliAPIError.invalidRequest
        }
        try await postJSON(
            url: try endpoint(path: BiliAccountWritePath.dynamicLike),
            fields: ["dyn_id_str": .string(id.rawValue), "up": .integer(liked ? 1 : 2)],
            referer: Self.dynamicPageReferer,
            origin: Self.dynamicPageOrigin,
            access: .accountWrite(expectedAccountID: accountID)
        )
    }
}
