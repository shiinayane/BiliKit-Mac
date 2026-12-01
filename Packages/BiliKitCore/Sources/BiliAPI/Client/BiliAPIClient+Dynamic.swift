import BiliApplication
import BiliModels
import Foundation

/// 关注动态流、空间动态、新动态数与按 ID 读单条动态：都只按账户读取，本地无凭据时直接失败（动态流匿名请求一律
/// -101，空间动态匿名请求返回空列表，见 SECURITY-MODEL §3）。
///
/// 都不签 WBI：网页端如此，实测不签也能读。
extension BiliAPIClient {
    /// 列表的 `features`：照抄网页端新版。
    ///
    /// 带 `itemOpusStyle` 时图文与专栏都是 `MAJOR_TYPE_OPUS`（标题、摘要与图），
    /// 不带时是旧的 `MAJOR_TYPE_DRAW`／`MAJOR_TYPE_ARTICLE`，映射只认前一种；改它要先实测各类型的主体形状。
    private static let dynamicFeedFeatures =
        "itemOpusStyle,listOnlyfans,opusBigCover,onlyfansVote,decorationCard,onlyfansAssetsV2,forwardListHidden,ugcDelete"
    /// 网页端动态页的 `web_location`，列表与新动态数都带。
    private static let dynamicWebLocation = "333.1365"
    private static let dynamicReferer = "https://t.bilibili.com/"
    /// 网页端空间动态页的 `web_location`。
    private static let spaceDynamicWebLocation = "333.1387"

    /// 读取动态的一页（关注动态流或空间动态）；接口说还有更多却没给游标时整页失败，免得把“还有”误当成到底。
    ///
    /// 空间动态与动态流同一套 `features` 与映射（实测原样能解），每页 12 条；它的 `web_location` 与 Referer 照抄网页端空间页。
    func dynamicFeedPage(_ cursor: DynamicFeedCursor) async throws -> DynamicFeedRemotePage {
        let path: String
        let referer: String
        var queryItems: [URLQueryItem]
        switch cursor.source {
        case .following(let filter):
            path = BiliAccountReadPath.dynamicFeed
            referer = Self.dynamicReferer
            queryItems = [
                URLQueryItem(name: "type", value: Self.dynamicFeedType(filter)),
                URLQueryItem(name: "web_location", value: Self.dynamicWebLocation)
            ]
        case .space(let memberID):
            guard memberID > 0 else { throw BiliAPIError.invalidRequest }
            path = BiliAccountReadPath.spaceDynamicFeed
            referer = "https://space.bilibili.com/\(memberID)/dynamic"
            queryItems = [
                URLQueryItem(name: "host_mid", value: String(memberID)),
                URLQueryItem(name: "web_location", value: Self.spaceDynamicWebLocation)
            ]
        }
        queryItems += [
            URLQueryItem(name: "timezone_offset", value: "-480"),
            URLQueryItem(name: "platform", value: "web"),
            URLQueryItem(name: "features", value: Self.dynamicFeedFeatures)
        ]
        if let offset = cursor.offset {
            queryItems.append(URLQueryItem(name: "offset", value: offset.rawValue))
        }
        let payload: DynamicFeedPagePayload = try await get(
            url: try endpoint(path: path, queryItems: queryItems),
            referer: referer,
            access: .accountRead(missingCredential: .fail)
        )
        return try payload.page()
    }

    /// 上次读取全部动态之后的新动态数。
    ///
    /// `update_baseline=0` 只取计数、不需要先读列表；读取全部动态后它归零（实测）。负数按解码失败。
    func dynamicUnreadCount() async throws -> Int {
        let payload: DynamicFeedUpdatePayload = try await get(
            url: try endpoint(
                path: BiliAccountReadPath.dynamicFeedUpdate,
                queryItems: [
                    URLQueryItem(name: "type", value: "all"),
                    URLQueryItem(name: "update_baseline", value: "0"),
                    URLQueryItem(name: "web_location", value: Self.dynamicWebLocation)
                ]
            ),
            referer: Self.dynamicReferer,
            access: .accountRead(missingCredential: .fail)
        )
        guard payload.updateNumber >= 0 else { throw BiliAPIError.decodingFailed }
        return payload.updateNumber
    }

    /// 按动态 ID 读一条动态，映射与动态流的条目相同；条目被隐藏或认不出内容时按解码失败。
    ///
    /// `features` 用动态流的那一份：映射只认带 `itemOpusStyle` 的形状，详情与列表条目的内容实测一致。
    func dynamicItem(id: DynamicID) async throws -> DynamicItem {
        let payload: DynamicDetailPayload = try await get(
            url: try endpoint(
                path: BiliAccountReadPath.dynamicDetail,
                queryItems: [
                    URLQueryItem(name: "id", value: id.rawValue),
                    URLQueryItem(name: "timezone_offset", value: "-480"),
                    URLQueryItem(name: "platform", value: "web"),
                    URLQueryItem(name: "features", value: Self.dynamicFeedFeatures)
                ]
            ),
            referer: Self.dynamicReferer,
            access: .accountRead(missingCredential: .fail)
        )
        guard let item = payload.item.model(), item.id == id else {
            throw BiliAPIError.decodingFailed
        }
        return item
    }

    /// 按专栏 cv 号查它的动态 ID：只取 `dyn_id_str`，没有或形状不合规时按解码失败（调用方回到浏览器打开）。
    ///
    /// 不签 WBI：实测不签也能读，与关注动态里那篇专栏的动态 ID 逐字相同。响应带正文，只解这一个字段。
    func dynamicID(forArticle cv: Int64) async throws -> DynamicID {
        guard cv > 0 else { throw BiliAPIError.invalidRequest }
        let payload: ArticleViewIdentityPayload = try await get(
            url: try endpoint(
                path: BiliAccountReadPath.articleView,
                queryItems: [
                    URLQueryItem(name: "id", value: String(cv)),
                    URLQueryItem(name: "gaia_source", value: "main_web")
                ]
            ),
            referer: "https://www.bilibili.com/",
            access: .accountRead(missingCredential: .fail)
        )
        guard let id = payload.dynamicID.flatMap(DynamicID.init(rawValue:)) else {
            throw BiliAPIError.decodingFailed
        }
        return id
    }

    private static func dynamicFeedType(_ filter: DynamicFeedFilter) -> String {
        switch filter {
        case .all: "all"
        case .video: "video"
        case .article: "article"
        }
    }
}
