import Foundation

/// 一条动态的 `id_str`：只由 ASCII 十进制数字组成的正整数文本，BiliAPI 映射时校验形状。
///
/// 按文本保存而不换成整数：网页点赞接口按字符串收它（`dyn_id_str`），分页游标也是同一形状的文本。
public struct DynamicID: Sendable, Hashable {
    public let rawValue: String

    /// 形状不符（空、含非数字、超过 20 位或为零）时为 nil。
    public init?(rawValue: String) {
        guard DynamicID.isDecimalIdentifier(rawValue) else { return nil }
        self.rawValue = rawValue
    }

    /// 动态的网页地址 `https://t.bilibili.com/<id>`：在本地只用校验过的十进制数字拼出，主机固定，不取接口给的跳转地址；
    /// 卡片的「在浏览器中打开」「拷贝链接」、没有评论区的动态与动态链接在应用内打不开时的回退都经这里（见 SECURITY-MODEL §4）。
    public var webPageURL: URL? {
        URL(string: "https://t.bilibili.com/" + rawValue)
    }

    /// 动态 ID 与分页游标共用的形状判定：1–20 位 ASCII 数字、不全是 0。
    ///
    /// 20 位是 `UInt64` 的十进制位数；现有 ID 是 19 位。
    package static func isDecimalIdentifier(_ text: String) -> Bool {
        (1...20).contains(text.utf8.count)
            && text.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
            && text.utf8.contains { $0 != 48 }
    }
}

/// 动态流的三种列表：全部关注的动态、只看视频投稿与只看专栏；BiliAPI 分别映射为接口 `type` 的 `all`、`video` 与
/// `article`。
public enum DynamicFeedFilter: Sendable, Hashable, CaseIterable, Identifiable {
    case all
    case video
    case article

    public var id: Self { self }
}

/// 动态流下一页的游标：接口给出的 `offset`，形状与 `DynamicID` 相同。
public struct DynamicFeedOffset: Sendable, Hashable {
    public let rawValue: String

    public init?(rawValue: String) {
        guard DynamicID.isDecimalIdentifier(rawValue) else { return nil }
        self.rawValue = rawValue
    }
}

/// 动态的作者与发布信息，由 BiliAPI 的动态映射产生。
///
/// 剧集、合集更新等作者不是用户时（接口此时的 `mid` 是剧集或合集 ID）`memberID` 为 nil，不能进入空间。
public struct DynamicAuthor: Sendable, Equatable {
    public let memberID: Int64?
    public let name: String
    public let avatar: CommentAssetReference?
    /// 接口给的动作文字（「投稿了视频」「投稿了文章」），原样显示；没有时为 nil。
    public let action: String?
    public let publishedAt: Date?
    /// 有效的大会员：名字按大会员配色，与评论作者相同。
    public let isVIP: Bool

    public init(
        memberID: Int64?,
        name: String,
        avatar: CommentAssetReference? = nil,
        action: String? = nil,
        publishedAt: Date? = nil,
        isVIP: Bool = false
    ) {
        self.memberID = memberID
        self.name = name
        self.avatar = avatar
        self.action = action
        self.publishedAt = publishedAt
        self.isVIP = isVIP
    }
}

/// 动态里内嵌的一个视频：投稿视频、合集更新与附加的视频卡都映射为它，点开在应用内播放。
///
/// 播放与弹幕数由接口的「1.8万」式文字解析回近似整数，认不出时为 nil。
public struct DynamicVideo: Sendable, Equatable {
    public let bvid: String
    public let title: String
    public let coverURL: URL?
    public let durationSeconds: Int?
    public let viewCount: Int64?
    public let danmakuCount: Int64?

    public init(
        bvid: String,
        title: String,
        coverURL: URL? = nil,
        durationSeconds: Int? = nil,
        viewCount: Int64? = nil,
        danmakuCount: Int64? = nil
    ) {
        self.bvid = bvid
        self.title = title
        self.coverURL = coverURL
        self.durationSeconds = durationSeconds
        self.viewCount = viewCount
        self.danmakuCount = danmakuCount
    }
}

/// 应用内不展示、只给一张「在浏览器中打开」卡片的内容种类。
///
/// 动态主体与附加卡片共用；认不出的类型一律为 `other`，不让整条动态失败。
public enum DynamicBrowserOnlyKind: Sendable, Equatable, Hashable {
    case live
    case episode
    case course
    case music
    case reservation
    case goods
    case vote
    case game
    case match
    case paidContent
    case other
}

/// 一条动态或被转发的原动态的主体。
public enum DynamicBody: Sendable, Equatable {
    /// 图文与纯文字动态（没有图时为空数组）；图片按接口顺序。
    case pictures([CommentImage])
    /// 专栏：`covers` 是接口给的封面图；正文按动态 ID 另行读取，评论区在动态的 `commentSubject`。
    case article(covers: [CommentImage])
    case video(DynamicVideo)
    /// 只能在浏览器里看的内容；`title` 是接口给的标题（直播间标题、剧集名、游戏名），没有时为 nil。
    case browserOnly(DynamicBrowserOnlyKind, title: String?)
}

/// 动态正文下方的附加卡片：视频卡在应用内播放，其余只在浏览器中打开。
public enum DynamicAttachment: Sendable, Equatable {
    case video(DynamicVideo)
    case browserOnly(DynamicBrowserOnlyKind, title: String?)
}

/// 作者、标题、正文与主体：动态本身与被转发的原动态共用这一形状。
///
/// `text` 先取动态的 `desc`，没有时取图文与专栏的摘要；表情、@、视频与外链按评论正文的同一模型表示。
public struct DynamicContent: Sendable, Equatable {
    public let author: DynamicAuthor
    public let title: String?
    public let text: CommentContent?
    public let body: DynamicBody
    public let attachment: DynamicAttachment?

    public init(
        author: DynamicAuthor,
        title: String? = nil,
        text: CommentContent? = nil,
        body: DynamicBody,
        attachment: DynamicAttachment? = nil
    ) {
        self.author = author
        self.title = title
        self.text = text
        self.body = body
        self.attachment = attachment
    }
}

/// 被转发的原动态；只嵌一层，原动态本身不再带转发。
public enum DynamicForward: Sendable, Equatable {
    /// 原动态的 ID（接口没给或不合规时为 nil）、内容与评论区（规则同 `DynamicItem.commentSubject`）。
    case available(id: DynamicID?, content: DynamicContent, commentSubject: CommentSubjectIdentity?)
    /// 原动态已失效（被作者删除等）或映射不出来；`message` 是接口给的说明文字。
    case unavailable(message: String?)
}

/// 转发、评论与点赞的计数，以及当前账户是否已赞；映射时计数只接受非负值，缺失为 0。
///
/// 赞数与是否已赞只由动态的 ViewModel 在乐观点赞与回滚时本地改写。
public struct DynamicStats: Sendable, Equatable {
    public let forwardCount: Int64
    public let commentCount: Int64
    public var likeCount: Int64
    public var viewerLiked: Bool

    public init(forwardCount: Int64, commentCount: Int64, likeCount: Int64, viewerLiked: Bool) {
        self.forwardCount = forwardCount
        self.commentCount = commentCount
        self.likeCount = likeCount
        self.viewerLiked = viewerLiked
    }
}

/// 动态流里的一条动态，由 BiliAPI 的动态映射产生。
///
/// `commentSubject` 是这条动态评论区的 `type` 与 `oid`（图文 11、纯文字与转发 17、专栏 12、视频 1），接口没给或
/// 不是评论读取支持的类型时为 nil。
public struct DynamicItem: Sendable, Equatable, Identifiable {
    public let id: DynamicID
    public let content: DynamicContent
    public let forward: DynamicForward?
    public var stats: DynamicStats
    public let commentSubject: CommentSubjectIdentity?
    /// 作者把它置顶在自己的空间里：只在空间动态里出现，排在第一条，时间可能早于后面的；关注动态流里恒为 false。
    public let isPinned: Bool

    public init(
        id: DynamicID,
        content: DynamicContent,
        forward: DynamicForward? = nil,
        stats: DynamicStats,
        commentSubject: CommentSubjectIdentity? = nil,
        isPinned: Bool = false
    ) {
        self.id = id
        self.content = content
        self.forward = forward
        self.stats = stats
        self.commentSubject = commentSubject
        self.isPinned = isPinned
    }
}
