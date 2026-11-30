import BiliApplication
import BiliModels
import Foundation

/// 专栏正文：按动态 ID 读 `opus/detail`，与动态流一样只按账户读取、本地无凭据时直接失败。
///
/// 不签 WBI：签与不签响应逐字节相同（实测）。接口要求 Cookie 里有 `buvid3`，网页端读取在授权之后由请求管线附加
/// （SECURITY-MODEL §3）。
extension BiliAPIClient {
    /// `features` 照抄网页端：不带 `htmlNewStyle` 时部分专栏只回旧格式的 `fallback`。
    ///
    /// 改它要先实测各类专栏的形状。
    private static let dynamicArticleFeatures =
        "onlyfansVote,onlyfansAssetsV2,decorationCard,htmlNewStyle,ugcDelete,editable,opusPrivateVisible,"
        + "tribeeEdit,avatarAutoTheme,avatarTypeOpus"

    func dynamicArticle(id: DynamicID) async throws -> DynamicArticleReading {
        let payload: DynamicArticlePayload = try await get(
            url: try endpoint(
                path: BiliAccountReadPath.dynamicArticle,
                queryItems: [
                    URLQueryItem(name: "id", value: id.rawValue),
                    URLQueryItem(name: "timezone_offset", value: "-480"),
                    URLQueryItem(name: "features", value: Self.dynamicArticleFeatures)
                ]
            ),
            referer: "https://www.bilibili.com/",
            access: .accountRead(missingCredential: .fail)
        )
        return try payload.reading(id: id)
    }
}
