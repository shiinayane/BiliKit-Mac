import BiliApplication
import BiliCommentsUI
import BiliModels
import Observation

/// 动态详情页的内容模型：显示哪一条动态，以及把这一页专用的评论 ViewModel 对到它的评论区。
///
/// 每个窗口一份，由导航协调器的历史页槽位持有并调用 `open` 与 `close`（压一层、原地换一条、离开历史）。拥有“显示哪一条”；
/// 评论数据、请求与它们的取消归注入的 `comments`。`comments` 是这一页专用的，不与播放页共用：详情页可以盖在被暂停的播放页
/// 上，共用时返回播放页评论已换成这条动态的，阅读位置也对不上。图文与转发打开时不另请求：列表条目已是全文，与详情接口
/// 逐字相同（只差摘要尾部的换行），评论区也取自条目。专栏的正文不在条目里，打开时按动态 ID 读一次（`article`）：读取归
/// `articleTask`（只保留最新一次，换一条、关闭时取消，迟到的结果按 `isCurrent` 与动态 ID 丢弃）。正文读到后把专栏的 cv 号
/// 交给 `reportArticleRead` 记入观看历史，每次读到只交一次；写入与它的账户、取消归 App。
@MainActor
@Observable
public final class DynamicDetailModel {
    /// 显示的动态；没有打开或已关闭时为 nil。
    public private(set) var item: DynamicItem?
    @ObservationIgnored public let comments: PlaybackCommentsViewModel
    /// 专栏正文；显示的不是专栏时是 `.idle`。
    public private(set) var article: DynamicArticleState = .idle
    /// 卡片的窗口级渲染资源，与动态列表同一份（`DynamicFeedSession` 的那一个），测高缓存与取图共用。
    @ObservationIgnored let rendering: DynamicCardRendering
    @ObservationIgnored private let articleUseCase: DynamicArticleUseCase
    @ObservationIgnored private let articleTask = LatestTask()
    @ObservationIgnored private let reportArticleRead: @MainActor (Int64) -> Void

    /// `reportArticleRead` 收到读到正文的专栏的 cv 号（评论区 type 12 的 oid）；旧版专栏与读取失败不交。
    public init(
        comments: PlaybackCommentsViewModel,
        rendering: DynamicCardRendering,
        articleUseCase: DynamicArticleUseCase,
        reportArticleRead: @escaping @MainActor (Int64) -> Void
    ) {
        self.comments = comments
        self.rendering = rendering
        self.articleUseCase = articleUseCase
        self.reportArticleRead = reportArticleRead
    }

    /// 显示这一条并把评论对到它的评论区；同一评论区已加载时不重新请求。
    ///
    /// 专栏另读正文，同一篇已读到时不重读。
    public func open(_ item: DynamicItem) {
        let previousID = self.item?.id
        self.item = item
        if let subject = item.commentSubject {
            comments.activate(subject: subject)
        } else {
            comments.reset()
        }
        guard item.isArticle else {
            articleTask.cancel()
            article = .idle
            return
        }
        if previousID == item.id, article.isSettledSuccessfully { return }
        loadArticle()
    }

    /// 专栏正文读取失败后重试。
    public func retryArticle() {
        guard item?.isArticle == true, case .failed = article else { return }
        loadArticle()
    }

    /// 离开历史、登出与关窗：丢掉动态、正文与评论（取消在途的正文与评论请求）。
    public func close() {
        articleTask.cancel()
        article = .idle
        item = nil
        comments.reset()
    }

    private func loadArticle() {
        guard let id = item?.id else { return }
        article = .loading
        let useCase = articleUseCase
        articleTask.replace { [weak self] isCurrent in
            let result: DynamicArticleState
            do {
                switch try await useCase.article(id: id) {
                case .article(let article): result = .loaded(article)
                case .legacyFormat: result = .legacyFormat
                }
            } catch is CancellationError {
                return
            } catch {
                result = .failed(error as? ContentApplicationError ?? .unavailable)
            }
            guard let self, isCurrent(), self.item?.id == id else { return }
            self.article = result
            if case .loaded = result, let cv = self.item?.commentSubject?.articleCV {
                self.reportArticleRead(cv)
            }
        }
    }

    /// 显示的是专栏：主区是阅读栏，「显示」菜单的字号项可用。
    public var isShowingArticle: Bool {
        item?.isArticle == true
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

/// 专栏正文的读取状态。
public enum DynamicArticleState: Equatable {
    case idle
    case loading
    case loaded(DynamicArticle)
    /// 旧版专栏，只能在浏览器里读。
    case legacyFormat
    case failed(ContentApplicationError)

    /// 读到了结果（正文或旧格式）；重新打开同一篇时不重读。
    var isSettledSuccessfully: Bool {
        switch self {
        case .loaded, .legacyFormat: true
        case .idle, .loading, .failed: false
        }
    }
}

extension DynamicItem {
    /// 点开这条动态时进应用内的详情页：要有评论区（专栏的正文另读，见 `DynamicDetailModel`）。
    ///
    /// 卡片网格与 App 的动态链接（`CommentLinkOpener`）都按它决定进详情页还是在浏览器中打开。
    public var opensDetailPage: Bool {
        commentSubject != nil
    }

    /// 专栏：主体只按条目类型认（`DYNAMIC_TYPE_ARTICLE`），详情页主区显示阅读栏而不是卡片。
    var isArticle: Bool {
        if case .article = content.body { return true }
        return false
    }
}
