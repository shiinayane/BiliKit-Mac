import BiliModels
import BiliNetworking
import Foundation

/// 专栏与用户搜索（`search/type`）的 `data`，由 `BiliAPIClient.search(request:)` 映射为 `SearchResultPage`。
///
/// 页码信息必填、不合规时整页失败（风控页没有这些字段，不会被当成“没有结果”）；没有结果时专栏 `result` 是空数组，用户
/// 没有 `result` 字段（实测），两者都按空页处理。条目逐条宽松解码，映射失败的条目丢弃。
struct SearchTypePayload<Item: Decodable & Sendable>: Decodable, Sendable {
    let page: Int
    let pageSize: Int
    let totalResults: Int
    let totalPages: Int
    let result: [LossyDecodable<Item>]?

    private enum CodingKeys: String, CodingKey {
        case page
        case pageSize = "pagesize"
        case totalResults = "numResults"
        case totalPages = "numPages"
        case result
    }

    func model(
        _ results: ([Item]) -> SearchResultPage.Results
    ) throws -> SearchResultPage {
        guard page > 0, pageSize > 0, totalResults >= 0, totalPages >= 0 else {
            throw BiliAPIError.decodingFailed
        }
        return SearchResultPage(
            results: results((result ?? []).compactMap(\.value)),
            pageNumber: page,
            pageSize: pageSize,
            totalResults: totalResults,
            totalPages: totalPages
        )
    }
}

/// 综合搜索（`search/all/v2`）的 `data`：`result` 是按类型分的模块，只取视频与用户两个，其余（番剧、影视、游戏、活动等）丢弃。
///
/// 用户模块只在第一页采用：接口之后各页重复同一批（实测）。页码信息的校验与 `SearchTypePayload` 相同。
struct AllSearchPayload: Decodable, Sendable {
    let page: Int
    let pageSize: Int
    let totalResults: Int
    let totalPages: Int
    let result: [LossyDecodable<Module>]?

    private enum CodingKeys: String, CodingKey {
        case page
        case pageSize = "pagesize"
        case totalResults = "numResults"
        case totalPages = "numPages"
        case result
    }

    /// 一个模块；不认识的类型不解码条目。
    struct Module: Decodable, Sendable {
        let videos: [LossyDecodable<SearchVideoPayload>]
        let users: [LossyDecodable<SearchUserPayload>]

        private enum CodingKeys: String, CodingKey {
            case resultType = "result_type"
            case data
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            switch try container.decode(String.self, forKey: .resultType) {
            case "video":
                videos =
                    try container.decodeIfPresent(
                        [LossyDecodable<SearchVideoPayload>].self,
                        forKey: .data
                    ) ?? []
                users = []
            case "bili_user":
                users =
                    try container.decodeIfPresent(
                        [LossyDecodable<SearchUserPayload>].self,
                        forKey: .data
                    ) ?? []
                videos = []
            default:
                videos = []
                users = []
            }
        }
    }

    func model() throws -> SearchResultPage {
        guard page > 0, pageSize > 0, totalResults >= 0, totalPages >= 0 else {
            throw BiliAPIError.decodingFailed
        }
        let modules = (result ?? []).compactMap(\.value)
        let videos = modules.flatMap(\.videos).compactMap(\.value)
            .filter(\.hasUsableBVID)
            .compactMap { try? $0.model() }
        let users =
            page == 1
            ? modules.flatMap(\.users).compactMap(\.value).compactMap { $0.model() }
            : []
        return SearchResultPage(
            results: .videos(videos, topUsers: users),
            pageNumber: page,
            pageSize: pageSize,
            totalResults: totalResults,
            totalPages: totalPages
        )
    }
}

/// 专栏搜索的一条，映射为 `SearchArticle`：`id` 是 cv 号，`author` 是作者名（接口文档没写，实测有），标题带高亮标签，
/// 经 `RemoteHTMLText.searchResult` 去标签并解码实体。
struct SearchArticlePayload: Decodable, Sendable {
    let id: Int64
    let title: String
    let author: String?
    let imageURLs: [String]?
    let view: Int64?
    let like: Int64?
    let pubTime: Int64?

    private enum CodingKeys: String, CodingKey {
        case id, title, author, view, like
        case imageURLs = "image_urls"
        case pubTime = "pub_time"
    }

    /// cv 号不是正数或标题为空时为 nil。
    func model() -> SearchArticle? {
        let title = RemoteHTMLText.searchResult(title)
        guard id > 0, !title.isEmpty else { return nil }
        return SearchArticle(
            cv: id,
            title: title,
            coverURL: imageURLs?.first.flatMap(WebImageURL.parse),
            authorName: author ?? "",
            viewCount: max(0, view ?? 0),
            likeCount: max(0, like ?? 0),
            publishedAt: Date(timeIntervalSince1970: TimeInterval(max(0, pubTime ?? 0)))
        )
    }
}

/// 用户搜索的一条，综合搜索的用户模块也是这个形状；映射为 `SearchUser`。
///
/// `official_verify.type` 0／1 是个人／机构认证，127 是没有认证。`res` 是随带的几个投稿，`play` 与 `dm` 有时是字符串。
struct SearchUserPayload: Decodable, Sendable {
    struct OfficialVerify: Decodable, Sendable {
        let type: Int?
        let desc: String?
    }

    /// 随用户给的一个投稿。
    struct RecentVideo: Decodable, Sendable {
        let bvid: String
        let title: String
        let pic: String?
        let play: FlexibleInt64?
        let dm: FlexibleInt64?
        let duration: String?
        let pubdate: Int64?

        private enum CodingKeys: String, CodingKey {
            case bvid, title, pic, play, dm, duration, pubdate
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            bvid = try container.decode(String.self, forKey: .bvid)
            title = try container.decode(String.self, forKey: .title)
            pic = container.decodeLossyIfPresent(String.self, forKey: .pic)
            play = container.decodeLossyIfPresent(FlexibleInt64.self, forKey: .play)
            dm = container.decodeLossyIfPresent(FlexibleInt64.self, forKey: .dm)
            duration = container.decodeLossyIfPresent(String.self, forKey: .duration)
            pubdate = container.decodeLossyIfPresent(Int64.self, forKey: .pubdate)
        }

        /// BVID 形状不合规或标题为空时为 nil。
        func model(owner: VideoOwner) -> SearchVideo? {
            let title = RemoteHTMLText.searchResult(title)
            guard BVID.isValid(bvid), !title.isEmpty else { return nil }
            return SearchVideo(
                bvid: bvid,
                title: title,
                coverURL: pic.flatMap(WebImageURL.parse),
                owner: owner,
                statistics: VideoStatistics(
                    viewCount: max(0, play?.value ?? 0),
                    danmakuCount: max(0, dm?.value ?? 0),
                    likeCount: 0
                ),
                durationSeconds: duration.flatMap(RemoteClockDuration.seconds),
                publishedAt: Date(timeIntervalSince1970: TimeInterval(max(0, pubdate ?? 0)))
            )
        }
    }

    let mid: Int64
    let uname: String
    let usign: String?
    let upic: String?
    let fans: Int64?
    let videos: Int64?
    let officialVerify: OfficialVerify?
    let res: [LossyDecodable<RecentVideo>]?

    private enum CodingKeys: String, CodingKey {
        case mid, uname, usign, upic, fans, videos, res
        case officialVerify = "official_verify"
    }

    /// MID 不是正数或昵称为空时为 nil。
    func model() -> SearchUser? {
        let name = RemoteHTMLText.searchResult(uname)
        guard mid > 0, !name.isEmpty else { return nil }
        let owner = VideoOwner(
            id: mid,
            name: name,
            avatarURL: upic.flatMap(WebImageURL.parse)
        )
        let official: String? =
            if let verify = officialVerify, verify.type == 0 || verify.type == 1,
                let description = verify.desc, !description.isEmpty
            {
                description
            } else {
                nil
            }
        return SearchUser(
            owner: owner,
            signature: usign ?? "",
            fanCount: max(0, fans ?? 0),
            videoCount: max(0, videos ?? 0),
            officialDescription: official,
            recentVideos: (res ?? []).compactMap(\.value).compactMap { $0.model(owner: owner) }
        )
    }
}
