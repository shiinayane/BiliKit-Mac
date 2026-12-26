import BiliApplication
import BiliModels
import BiliNetworking
import Foundation

/// 观看历史（`/x/web-interface/history/cursor`）的 `data`，由 `BiliAPIClient.watchHistory` 映射为
/// `WatchHistoryPage`。
///
/// 只按账户读取（见 SECURITY-MODEL §3）；行逐条宽松解码（「全部」里混着番剧、直播等字段不同的行，一行认不出不让整页
/// 失败），按 `id` 去重交给分页列表 `PagedVideoList`。
struct WatchHistoryPayload: Decodable, Sendable {
    let cursor: WatchHistoryCursorPayload?
    let list: [LossyDecodable<WatchHistoryItemPayload>]

    private enum CodingKeys: String, CodingKey {
        case cursor, list
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cursor = try container.decodeIfPresent(WatchHistoryCursorPayload.self, forKey: .cursor)
        list =
            try container.decodeIfPresent(
                [LossyDecodable<WatchHistoryItemPayload>].self,
                forKey: .list
            ) ?? []
    }

    /// 不足请求条数时仍沿游标翻页。
    ///
    /// 只有原始列表为空或没有游标才结束，映射后为空的页交给用例有界跳过。
    func model() throws -> WatchHistoryPage {
        let items = list.compactMap { $0.value?.model() }
        let continuation: WatchHistoryContinuation?
        if !list.isEmpty, let cursor {
            continuation = try cursor.continuation()
        } else {
            continuation = nil
        }
        return WatchHistoryPage(items: items, continuation: continuation)
    }
}

/// 观看历史搜索（`/x/web-interface/history/search`）的 `data`：按页码翻页，`has_more` 决定有没有下一页。
///
/// 实测没有结果的页 `list` 是 null，按空页处理；行与列表同形，同样逐条宽松解码。服务端一页的条数固定，不收每页条数，
/// 所以不按行数判断到底。
struct WatchHistorySearchPayload: Decodable, Sendable {
    let hasMore: Bool
    let list: [LossyDecodable<WatchHistoryItemPayload>]

    private enum CodingKeys: String, CodingKey {
        case hasMore = "has_more"
        case list
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hasMore = container.decodeLossyBool(forKey: .hasMore) ?? false
        list =
            try container.decodeIfPresent(
                [LossyDecodable<WatchHistoryItemPayload>].self,
                forKey: .list
            ) ?? []
    }

    func model(page: Int) throws -> WatchHistoryPage {
        let items = list.compactMap { $0.value?.model() }
        let continuation =
            hasMore && !list.isEmpty
            ? try WatchHistorySearchPosition(page: page + 1).continuation() : nil
        return WatchHistoryPage(items: items, continuation: continuation)
    }
}

/// 历史搜索的页码（`pn`），与不透明的 `WatchHistoryContinuation` 互转；编码规则与列表游标相同（按键排序的 JSON 再
/// base64），键不同，所以两种读取的 continuation 不会互相混用：拿另一种的令牌解码失败，按无效请求拒绝。
struct WatchHistorySearchPosition: Codable, Sendable {
    let page: Int

    /// 页码上限：远超实际可翻的页数，只用来拒绝损坏的令牌。
    private static let maximumPage = 10_000

    private enum CodingKeys: String, CodingKey {
        case page = "pn"
    }

    init(page: Int) {
        self.page = page
    }

    init(_ continuation: WatchHistoryContinuation) throws {
        guard let data = Data(base64Encoded: continuation.rawValue),
            let position = try? JSONDecoder().decode(Self.self, from: data),
            (2...Self.maximumPage).contains(position.page)
        else {
            throw BiliAPIError.invalidRequest
        }
        self = position
    }

    func continuation() throws -> WatchHistoryContinuation {
        guard (2...Self.maximumPage).contains(page) else { throw BiliAPIError.decodingFailed }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(self) else {
            throw BiliAPIError.decodingFailed
        }
        return WatchHistoryContinuation(rawValue: data.base64EncodedString())
    }
}

/// 历史游标（`max`、`view_at`、`business`），与不透明的 `WatchHistoryContinuation` 互转。
///
/// continuation 是游标按键排序编码的 JSON 再 base64；解析与生成时都校验非负与 `business` ≤ 64
/// 字符：调用方传回的 continuation 不合规按无效请求失败，接口给的游标不合规按解码失败。
struct WatchHistoryCursorPayload: Codable, Sendable {
    let maximum: Int64
    let viewedAt: Int64
    let business: String

    static let initial = WatchHistoryCursorPayload(
        maximum: 0,
        viewedAt: 0,
        business: ""
    )

    private enum CodingKeys: String, CodingKey {
        case maximum = "max"
        case viewedAt = "view_at"
        case business
    }

    init(maximum: Int64, viewedAt: Int64, business: String) {
        self.maximum = maximum
        self.viewedAt = viewedAt
        self.business = business
    }

    init(_ continuation: WatchHistoryContinuation) throws {
        guard let data = Data(base64Encoded: continuation.rawValue),
            let cursor = try? JSONDecoder().decode(Self.self, from: data)
        else {
            throw BiliAPIError.invalidRequest
        }
        self = cursor
        try validate(as: .invalidRequest)
    }

    func continuation() throws -> WatchHistoryContinuation {
        try validate(as: .decodingFailed)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(self) else {
            throw BiliAPIError.decodingFailed
        }
        return WatchHistoryContinuation(rawValue: data.base64EncodedString())
    }

    private func validate(as error: BiliAPIError) throws {
        guard maximum >= 0, viewedAt >= 0, business.count <= 64 else {
            throw error
        }
    }
}

/// 历史的一条，按 `history.business` 映射为 `WatchHistoryItem`。
///
/// - `archive`（稿件）：BVID 形状、标题、作者、观看时间或时长不合规时跳过这一行（与其他类型一致：「全部」是默认分类，
///   一行坏数据整页失败的话，之后的历史都翻不到）；进度为负（接口用 -1 表示已看完）按看完处理，并截到时长以内。
/// - `article`（专栏）：`oid` 是 cv 号，封面在 `covers`（`cover` 为空）；`article-list`（文集）的 `cid` 是上次读到的那一篇
///   的 cv 号，按那一篇专栏打开，ID 按文集（`article-list:` 加文集 ID）取，不与单独读过的同一篇相撞。cv 号或标题缺失时
///   跳过这一行。
/// - `pgc`（番剧、影视，`badge` 是分类原文）、`cheese`（课程）、`live` 与其他：不可用条目，标题或观看时间缺失时跳过。
struct WatchHistoryItemPayload: Decodable, Sendable {
    let title: String?
    let cover: String?
    let covers: [String]
    let badge: String?
    let authorName: String?
    let authorFace: String?
    let authorID: Int64?
    let viewedAt: Int64?
    let progress: Int?
    let duration: Int?
    let history: WatchHistoryIdentityPayload

    private enum CodingKeys: String, CodingKey {
        case title
        case cover
        case covers
        case badge
        case authorName = "author_name"
        case authorFace = "author_face"
        case authorID = "author_mid"
        case viewedAt = "view_at"
        case progress
        case duration
        case history
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = container.decodeLossyIfPresent(String.self, forKey: .title)
        cover = container.decodeLossyIfPresent(String.self, forKey: .cover)
        covers =
            container.decodeLossyIfPresent([LossyDecodable<String>].self, forKey: .covers)?
            .compactMap(\.value) ?? []
        badge = container.decodeLossyIfPresent(String.self, forKey: .badge)
        authorName = container.decodeLossyIfPresent(String.self, forKey: .authorName)
        authorFace = container.decodeLossyIfPresent(String.self, forKey: .authorFace)
        authorID = container.decodeLossyIfPresent(FlexibleInt64.self, forKey: .authorID)?.value
        viewedAt = container.decodeLossyIfPresent(FlexibleInt64.self, forKey: .viewedAt)?.value
        progress = container.decodeLossyIfPresent(Int.self, forKey: .progress)
        duration = container.decodeLossyIfPresent(Int.self, forKey: .duration)
        history = try container.decode(WatchHistoryIdentityPayload.self, forKey: .history)
    }

    func model() -> WatchHistoryItem? {
        switch history.business {
        case "archive":
            return video()
        case "article":
            return history.oid.flatMap(article(cv:))
        case "article-list":
            guard let cv = history.lastPageID else { return nil }
            return item(id: "article-list:\(history.oid ?? cv)", content: .article(cv: cv))
        case "pgc":
            let label = badge.flatMap { $0.isEmpty ? nil : $0 }
            return unavailable(.pgc(label: label))
        case "cheese":
            return unavailable(.course)
        default:
            return unavailable(.unsupported)
        }
    }

    private func video() -> WatchHistoryItem? {
        guard let bvid = history.bvid,
            bvid.hasPrefix("BV"),
            bvid.count <= 24,
            bvid.dropFirst(2).allSatisfy({
                $0.isASCII && ($0.isLetter || $0.isNumber)
            }),
            let title, !title.isEmpty,
            let authorName, !authorName.isEmpty,
            let authorID, authorID >= 0,
            let viewedAt, viewedAt > 0,
            let duration, duration >= 0,
            let progress
        else {
            return nil
        }
        let normalizedProgress =
            progress < 0
            ? duration
            : min(progress, duration)
        return WatchHistoryItem(
            id: bvid,
            title: RemoteHTMLText.plainText(title),
            coverURL: cover.flatMap(WebImageURL.parse),
            owner: VideoOwner(
                id: authorID,
                name: authorName,
                avatarURL: authorFace.flatMap(WebImageURL.parse)
            ),
            viewedAt: Date(timeIntervalSince1970: TimeInterval(viewedAt)),
            device: history.device,
            content: .video(
                bvid: bvid,
                progressSeconds: normalizedProgress,
                durationSeconds: duration,
                firstPageCID: history.firstPageCID
            )
        )
    }

    private func article(cv: Int64) -> WatchHistoryItem? {
        item(id: "cv\(cv)", content: .article(cv: cv))
    }

    private func unavailable(_ reason: LibraryItemUnavailability) -> WatchHistoryItem? {
        let key = history.oid ?? viewedAt ?? 0
        return item(id: "\(history.business):\(key)", content: .unavailable(reason))
    }

    /// 专栏与不可用条目共用：标题与观看时间缺失时跳过；作者名为空时没有作者。
    private func item(id: String, content: WatchHistoryContent) -> WatchHistoryItem? {
        guard let title, !title.isEmpty, let viewedAt, viewedAt > 0 else { return nil }
        let coverText = cover.flatMap { $0.isEmpty ? nil : $0 } ?? covers.first
        let owner = authorName.flatMap { name in
            name.isEmpty
                ? nil
                : VideoOwner(
                    id: max(0, authorID ?? 0),
                    name: name,
                    avatarURL: authorFace.flatMap(WebImageURL.parse)
                )
        }
        return WatchHistoryItem(
            id: id,
            title: RemoteHTMLText.plainText(title),
            coverURL: coverText.flatMap(WebImageURL.parse),
            owner: owner,
            viewedAt: Date(timeIntervalSince1970: TimeInterval(viewedAt)),
            device: history.device,
            content: content
        )
    }
}

/// 历史条目的 `history`：BVID、业务类型、条目 ID 与观看设备。
struct WatchHistoryIdentityPayload: Decodable, Sendable {
    let bvid: String?
    let business: String
    /// 观看设备 `dt`；缺失或形状不对时为 nil，不影响整条历史。
    let deviceType: LossyDecodable<FlexibleInt64>?
    /// 稿件是上次看到的那一 P 的 CID，文集是上次读到的那一篇的 cv 号。
    let cid: LossyDecodable<FlexibleInt64>?
    /// 稿件上次看到的分 P 序号（从 1 开始）。
    let page: LossyDecodable<FlexibleInt64>?
    /// 条目 ID：专栏是 cv 号，番剧是剧集 ID。
    let objectID: LossyDecodable<FlexibleInt64>?

    private enum CodingKeys: String, CodingKey {
        case bvid, business, cid, page
        case objectID = "oid"
        case deviceType = "dt"
    }

    /// 正的条目 ID；缺失、为 0 或形状不对时为 nil。
    var oid: Int64? {
        objectID?.value?.value.flatMap { $0 > 0 ? $0 : nil }
    }

    /// 文集上次读到的那一篇的 cv 号；缺失或不是正数时为 nil。
    var lastPageID: Int64? {
        cid?.value?.value.flatMap { $0 > 0 ? $0 : nil }
    }

    /// 上次看到的正是第一个分 P 时，它的 CID 就是第一个分 P 的 CID；否则不作提示。
    var firstPageCID: Int64? {
        guard page?.value?.value == 1 else { return nil }
        return firstPageCIDHint(cid?.value?.value)
    }

    /// `dt`：1/3/5/7 手机端，2 网页端，4/6 平板端，33 电视端；其他取值不显示设备。
    var device: WatchHistoryDevice? {
        switch deviceType?.value?.value {
        case 1, 3, 5, 7: .phone
        case 2: .web
        case 4, 6: .pad
        case 33: .tv
        default: nil
        }
    }
}
