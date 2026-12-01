import BiliApplication
import BiliModels
import Foundation

/// 动态流一页（`feed/all` 的 data）：条目、是否还有更多与下一页游标。
///
/// 单条动态解码失败或映射不出来只丢这一条，原始条数照常计入 `rowCount`；接口说还有更多却没给合规游标时整页失败。
struct DynamicFeedPagePayload: Decodable, Sendable {
    let items: [LossyDecodable<DynamicItemPayload>]
    let hasMore: Bool
    let offset: String?

    private enum CodingKeys: String, CodingKey {
        case items
        case hasMore = "has_more"
        case offset
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items =
            try container.decodeIfPresent(
                [LossyDecodable<DynamicItemPayload>].self,
                forKey: .items
            ) ?? []
        hasMore = container.decodeLossyBool(forKey: .hasMore) ?? false
        offset = try? container.decodeIntegerText(forKey: .offset)
    }

    func page() throws -> DynamicFeedRemotePage {
        let next: DynamicFeedOffset?
        if hasMore {
            guard let offset = offset.flatMap(DynamicFeedOffset.init(rawValue:)) else {
                throw BiliAPIError.decodingFailed
            }
            next = offset
        } else {
            next = nil
        }
        return DynamicFeedRemotePage(
            items: items.compactMap { $0.value?.model() },
            rowCount: items.count,
            nextOffset: next
        )
    }
}

/// 新动态数（`feed/all/update` 的 data）。
struct DynamicFeedUpdatePayload: Decodable, Sendable {
    let updateNumber: Int

    private enum CodingKeys: String, CodingKey {
        case updateNumber = "update_num"
    }
}

/// 专栏 `article/view` 的 data 里只读动态 ID；其余字段（含正文）不解。
struct ArticleViewIdentityPayload: Decodable, Sendable {
    let dynamicID: String?

    private enum CodingKeys: String, CodingKey {
        case dynamicID = "dyn_id_str"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dynamicID = container.decodeLossyIfPresent(String.self, forKey: .dynamicID)
    }
}

/// 单条动态（`detail` 的 data）：条目与动态流里的同形。
struct DynamicDetailPayload: Decodable, Sendable {
    let item: DynamicItemPayload
}

/// 动态流里的一条动态：类型、评论区、模块与转发的原动态。
///
/// 折叠项（`visible=false`，多是联合投稿的重复条目）、ID 不合规与主体已失效的动态不展示。
struct DynamicItemPayload: Decodable, Sendable {
    let id: String?
    let type: String
    let isVisible: Bool
    let basic: DynamicBasicPayload?
    let modules: DynamicModulesPayload
    let original: LossyDecodable<DynamicOriginalPayload>?

    private enum CodingKeys: String, CodingKey {
        case id = "id_str"
        case type
        case isVisible = "visible"
        case basic
        case modules
        case original = "orig"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.decodeLossyIfPresent(String.self, forKey: .id)
        type = container.decodeLossyIfPresent(String.self, forKey: .type) ?? ""
        isVisible = container.decodeLossyBool(forKey: .isVisible) ?? true
        basic = container.decodeLossyIfPresent(DynamicBasicPayload.self, forKey: .basic)
        modules = try container.decode(DynamicModulesPayload.self, forKey: .modules)
        original = try container.decodeIfPresent(
            LossyDecodable<DynamicOriginalPayload>.self,
            forKey: .original
        )
    }

    func model() -> DynamicItem? {
        guard isVisible, let id = id.flatMap(DynamicID.init(rawValue:)),
            let content = modules.content(type: type)
        else { return nil }
        let forward: DynamicForward?
        if let original {
            forward = original.value?.forward() ?? .unavailable(message: nil)
        } else {
            forward = nil
        }
        let stats =
            modules.stat?.model()
            ?? DynamicStats(forwardCount: 0, commentCount: 0, likeCount: 0, viewerLiked: false)
        return DynamicItem(
            id: id,
            content: content,
            forward: forward,
            stats: stats,
            commentSubject: basic?.commentSubject,
            isPinned: modules.isPinned
        )
    }
}

/// 被转发的原动态：与动态条目同形，但只读取展示需要的部分，不再读它的转发（只嵌一层）。
struct DynamicOriginalPayload: Decodable, Sendable {
    let id: String?
    let type: String
    let basic: DynamicBasicPayload?
    let modules: DynamicModulesPayload

    private enum CodingKeys: String, CodingKey {
        case id = "id_str"
        case type
        case basic
        case modules
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.decodeLossyIfPresent(String.self, forKey: .id)
        type = container.decodeLossyIfPresent(String.self, forKey: .type) ?? ""
        basic = container.decodeLossyIfPresent(DynamicBasicPayload.self, forKey: .basic)
        modules = try container.decode(DynamicModulesPayload.self, forKey: .modules)
    }

    /// 原动态被删除时接口给 `MAJOR_TYPE_NONE` 与说明文字，映射为不可用。
    func forward() -> DynamicForward {
        if let major = modules.dynamic?.major, major.isUnavailable {
            return .unavailable(message: major.none?.tips)
        }
        guard let content = modules.content(type: type) else {
            return .unavailable(message: nil)
        }
        return .available(
            id: id.flatMap(DynamicID.init(rawValue:)),
            content: content,
            commentSubject: basic?.commentSubject
        )
    }
}

/// 动态的评论区（`comment_type` 与 `comment_id_str`）。
struct DynamicBasicPayload: Decodable, Sendable {
    let commentType: Int?
    let commentID: String?

    private enum CodingKeys: String, CodingKey {
        case commentType = "comment_type"
        case commentID = "comment_id_str"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        commentType = container.decodeLossyIfPresent(Int.self, forKey: .commentType)
        commentID = try? container.decodeIntegerText(forKey: .commentID)
    }

    /// 评论读取支持的评论区；类型不在 `readableTypes` 里或 `oid` 不是正整数时为 nil。
    var commentSubject: CommentSubjectIdentity? {
        guard let commentType, CommentSubjectIdentity.readableTypes.contains(commentType),
            let oid = commentID.flatMap({ Int64(positiveDecimal: $0) })
        else { return nil }
        return CommentSubjectIdentity(type: commentType, oid: oid)
    }
}

/// 作者、内容与计数三个模块；作者模块缺失时整条不展示。
struct DynamicModulesPayload: Decodable, Sendable {
    let author: DynamicAuthorPayload
    let dynamic: DynamicContentModulePayload?
    let stat: DynamicStatPayload?
    /// 空间动态里作者置顶的那条带 `module_tag.text == "置顶"`（实测）；其余条目没有这个模块。
    let isPinned: Bool

    private struct TagPayload: Decodable, Sendable {
        let text: String?
    }

    private enum CodingKeys: String, CodingKey {
        case author = "module_author"
        case dynamic = "module_dynamic"
        case stat = "module_stat"
        case tag = "module_tag"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        author = try container.decode(DynamicAuthorPayload.self, forKey: .author)
        dynamic = container.decodeLossyIfPresent(DynamicContentModulePayload.self, forKey: .dynamic)
        stat = container.decodeLossyIfPresent(DynamicStatPayload.self, forKey: .stat)
        isPinned = container.decodeLossyIfPresent(TagPayload.self, forKey: .tag)?.text == "置顶"
    }

    /// 作者、标题、正文与主体；主体已失效（`MAJOR_TYPE_NONE`）时为 nil。
    ///
    /// 正文先取 `desc`，没有时取图文与专栏的摘要（带 `itemOpusStyle` 时图文正文就在摘要里）。
    func content(type: String) -> DynamicContent? {
        let major = dynamic?.major
        guard major?.isUnavailable != true else { return nil }
        let body = major?.body(itemType: type) ?? .pictures([])
        return DynamicContent(
            author: author.model(),
            title: major?.opus?.title.flatMap(Self.nonEmpty),
            text: dynamic?.description?.content() ?? major?.opus?.summary?.content(),
            body: body,
            attachment: dynamic?.additional?.model()
        )
    }

    private static func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// 作者模块：MID、名字、头像、动作文字、发布时间与作者类型。
///
/// 只有普通作者（`AUTHOR_TYPE_NORMAL`）的 `mid` 是用户 MID；剧集与合集更新的 `mid` 是剧集或合集 ID，类型缺失时同样不当作用户。
struct DynamicAuthorPayload: Decodable, Sendable {
    let mid: String?
    let name: String
    let face: String?
    let action: String?
    let publishedTimestamp: Int64?
    let type: String?
    let vip: MemberVIPPayload?

    private enum CodingKeys: String, CodingKey {
        case mid
        case name
        case face
        case action = "pub_action"
        case publishedTimestamp = "pub_ts"
        case type
        case vip
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mid = try? container.decodeIntegerText(forKey: .mid)
        name = container.decodeLossyIfPresent(String.self, forKey: .name) ?? ""
        face = container.decodeLossyIfPresent(String.self, forKey: .face)
        action = container.decodeLossyIfPresent(String.self, forKey: .action)
        publishedTimestamp =
            container.decodeLossyIfPresent(FlexibleInt64.self, forKey: .publishedTimestamp)?.value
        type = container.decodeLossyIfPresent(String.self, forKey: .type)
        vip = container.decodeLossyIfPresent(MemberVIPPayload.self, forKey: .vip)
    }

    func model() -> DynamicAuthor {
        let action = action?.trimmingCharacters(in: .whitespacesAndNewlines)
        let memberID = mid.flatMap { Int64(positiveDecimal: $0) }
        return DynamicAuthor(
            memberID: type == "AUTHOR_TYPE_NORMAL" ? memberID : nil,
            name: name,
            avatar: commentAvatarReference(face),
            action: action?.isEmpty == false ? action : nil,
            publishedAt: publishedTimestamp.flatMap {
                $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil
            },
            isVIP: vip?.isActive == true
        )
    }
}

/// 转发、评论与点赞计数；点赞的 `status` 是当前账户是否已赞。
struct DynamicStatPayload: Decodable, Sendable {
    let forward: DynamicCountPayload?
    let comment: DynamicCountPayload?
    let like: DynamicCountPayload?

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        forward = container.decodeLossyIfPresent(DynamicCountPayload.self, forKey: .forward)
        comment = container.decodeLossyIfPresent(DynamicCountPayload.self, forKey: .comment)
        like = container.decodeLossyIfPresent(DynamicCountPayload.self, forKey: .like)
    }

    private enum CodingKeys: String, CodingKey {
        case forward
        case comment
        case like
    }

    func model() -> DynamicStats {
        DynamicStats(
            forwardCount: forward?.count ?? 0,
            commentCount: comment?.count ?? 0,
            likeCount: like?.count ?? 0,
            viewerLiked: like?.status ?? false
        )
    }
}

/// 一项计数；负数与认不出的值按缺失处理。
struct DynamicCountPayload: Decodable, Sendable {
    let count: Int64?
    let status: Bool?

    private enum CodingKeys: String, CodingKey {
        case count
        case status
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        count = container.decodeLossyIfPresent(FlexibleInt64.self, forKey: .count)?.value
            .flatMap { $0 >= 0 ? $0 : nil }
        status = container.decodeLossyBool(forKey: .status)
    }
}

/// 内容模块：正文（`desc`）、主体（`major`）与附加卡片（`additional`）。
struct DynamicContentModulePayload: Decodable, Sendable {
    let description: DynamicRichTextPayload?
    let major: DynamicMajorPayload?
    let additional: DynamicAdditionalPayload?

    private enum CodingKeys: String, CodingKey {
        case description = "desc"
        case major
        case additional
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        description = container.decodeLossyIfPresent(
            DynamicRichTextPayload.self,
            forKey: .description
        )
        major = container.decodeLossyIfPresent(DynamicMajorPayload.self, forKey: .major)
        additional = container.decodeLossyIfPresent(
            DynamicAdditionalPayload.self,
            forKey: .additional
        )
    }
}
