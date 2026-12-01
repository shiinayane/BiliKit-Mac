import BiliApplication
import BiliModels
import Observation

/// 动态来源的会话：工具栏「全部／视频／专栏」选中的列表种类，卡片的窗口级渲染资源，列表、整页空间页的「动态」与详情页
/// 共用的点赞显示状态，以及整页空间页的「动态」列表（`space`）。
///
/// 每个窗口一份，由 App 的窗口组装构造。拥有列表种类（只在窗口内存里）与渲染资源（`DynamicCardRendering`）；不拥有请求、
/// 分页、generation 与复核（`DynamicFeedViewModel`）。构造时把第一页游标的求值交给列表（`firstPageCursor`），每次开始新的
/// 分页会话都按当前种类请求第一页，翻页沿用游标里的种类。换种类从空列表重新加载（`reloadReplacingContent()`）：旧种类的
/// 条目立即撤下，在途结果由列表的 `LatestTask` 丢弃，旧种类的下一页游标也与新列表的不等而被拒收。账户变化不改种类：它只是
/// 看法，不含账户数据；但渲染资源里的排版缓存有上一账户的动态内容，账户变化、登出与关窗时随列表一起清空。
@MainActor
@Observable
public final class DynamicFeedSession {
    /// 当前列表的种类；默认「全部」。
    public private(set) var filter = DynamicFeedFilter.all
    public let model: DynamicFeedViewModel
    @ObservationIgnored let cardRendering: DynamicCardRendering
    /// 列表与详情页共用的本地点赞状态；与渲染缓存一样含账户数据，换号、登出与关窗时清空。
    ///
    /// 窗口组装先构造它交给写入协调者与效果路由，再交给会话。
    public let likes: DynamicLikeStore
    /// 整页空间页的「动态」列表；与列表共用渲染资源与点赞状态，随会话一起在登出与关窗时清空。
    public let space: DynamicSpaceFeed

    /// `useCase` 是动态的读取用例，空间动态的列表用它。
    public init(
        model: DynamicFeedViewModel,
        cardRendering: DynamicCardRendering,
        likes: DynamicLikeStore,
        useCase: DynamicFeedUseCase
    ) {
        self.model = model
        self.cardRendering = cardRendering
        self.likes = likes
        space = DynamicSpaceFeed(useCase: useCase, likes: likes)
        model.firstPageCursor = { [weak self] in
            DynamicFeedCursor(filter: self?.filter ?? .all)
        }
    }

    /// 工具栏选中另一种列表；与当前相同时不动作。
    public func selectFilter(_ filter: DynamicFeedFilter) {
        guard filter != self.filter else { return }
        self.filter = filter
        model.reloadReplacingContent()
    }

    /// 关窗、登出与换号：丢弃列表内容与卡片的渲染缓存（不发请求）。
    public func reset() {
        cardRendering.reset()
        likes.reset()
        model.reset()
        space.reset()
    }

    /// 窗口账户范围变化：先丢掉上一账户的渲染缓存，再交给列表丢弃内容并按需重新加载。
    public func synchronizeAuthenticationSession(
        scope: AccountSessionScope,
        isCurrentRoute: Bool
    ) {
        cardRendering.reset()
        likes.reset()
        space.reset()
        model.synchronizeAuthenticationSession(scope: scope, isCurrentRoute: isCurrentRoute)
    }
}
