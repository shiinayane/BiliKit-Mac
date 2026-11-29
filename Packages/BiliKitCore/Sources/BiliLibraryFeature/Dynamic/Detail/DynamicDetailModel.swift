import BiliCommentsUI
import BiliModels
import Observation

/// 动态详情页的内容模型：显示哪一条动态，以及把这一页专用的评论 ViewModel 对到它的评论区。
///
/// 每个窗口一份，由导航协调器的历史页槽位持有并调用 `open` 与 `close`（压一层、原地换一条、离开历史）。拥有“显示哪一条”；
/// 评论数据、请求与它们的取消归注入的 `comments`。`comments` 是这一页专用的，不与播放页共用：详情页可以盖在被暂停的播放页
/// 上，共用时返回播放页评论已换成这条动态的，阅读位置也对不上。打开时不另请求：列表条目已是全文，与详情接口逐字相同（只差
/// 摘要尾部的换行），评论区也取自条目。
@MainActor
@Observable
public final class DynamicDetailModel {
    /// 显示的动态；没有打开或已关闭时为 nil。
    public private(set) var item: DynamicItem?
    @ObservationIgnored public let comments: PlaybackCommentsViewModel
    /// 卡片的窗口级渲染资源，与动态列表同一份（`DynamicFeedSession` 的那一个），测高缓存与取图共用。
    @ObservationIgnored let rendering: DynamicCardRendering

    public init(comments: PlaybackCommentsViewModel, rendering: DynamicCardRendering) {
        self.comments = comments
        self.rendering = rendering
    }

    /// 显示这一条并把评论对到它的评论区；同一评论区已加载时不重新请求。
    public func open(_ item: DynamicItem) {
        self.item = item
        if let subject = item.commentSubject {
            comments.activate(subject: subject)
        } else {
            comments.reset()
        }
    }

    /// 离开历史、登出与关窗：丢掉动态与评论（取消在途的评论请求）。
    public func close() {
        item = nil
        comments.reset()
    }

    /// 显示的动态的 ID（`id_str`）；App 用它标识侧栏内容与图片预览属于哪一条。
    public var itemID: String? {
        item?.id.rawValue
    }

    /// 显示的动态的作者是不是有效的大会员；侧栏作者行据此给名字配色。
    public var authorIsVIP: Bool {
        item?.content.author.isVIP ?? false
    }

    /// 显示的动态的评论区；没有评论区时为 nil。
    public var commentSubject: CommentSubjectIdentity? {
        item?.commentSubject
    }

    /// 侧栏作者行的作者；非普通用户的作者（剧集、合集更新）`id` 为 0，作者行不可点。
    ///
    /// 头像取图床原地址（与评论头像同一个资源解析器，沿用它的来源限制），作者行按自己的尺寸追加缩略参数。
    public var author: VideoOwner? {
        guard let author = item?.content.author else { return nil }
        return VideoOwner(
            id: author.memberID ?? 0,
            name: author.name,
            avatarURL: author.avatar.flatMap(rendering.originalAvatarURL(for:))
        )
    }
}

extension DynamicItem {
    /// 点开这条动态时进应用内的详情页：要有评论区，且不是专栏。
    ///
    /// 专栏的正文不在列表条目里（只有摘要），详情页显示不了，仍在浏览器里打开。
    var opensDetailPage: Bool {
        guard commentSubject != nil else { return false }
        if case .article = content.body { return false }
        return true
    }
}
