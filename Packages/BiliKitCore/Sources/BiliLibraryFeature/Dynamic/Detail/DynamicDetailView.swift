import BiliCommentsUI
import BiliModels
import BiliUI
import BiliVideoCollectionUI
import SwiftUI

/// 动态详情页的主区：这条动态的整张卡片，正文与转发的原动态都显示全文；专栏是阅读栏（`DynamicArticleDetailContent`）。
///
/// 评论在侧栏（`ContentCommentsSidebarView`，由 App 与主区配对）。
///
/// 与列表同一种卡片、同一个测高单列网格和同一份窗口级渲染资源，只多一条：卡片不能激活（它就是打开的这条），所以没有按下
/// 高亮，点正文与评论数都不动作。卡片里其余可点内容的去向与列表相同，由 App 注入；右键菜单与列表相同。只读 `model`，打开
/// 哪一条由导航协调器决定。
public struct DynamicDetailView: View {
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    private let model: DynamicDetailModel
    private let likes: DynamicLikeStore
    private let gridHost: NativeVideoGridHostContext
    private let actions: DynamicCardActions
    private let articleBodyFontSize: CGFloat

    /// 回调的含义同 `DynamicFeedView`；`likes` 是与列表共用的本地点赞状态（`DynamicFeedSession.likes`），`articleBodyFontSize`
    /// 是专栏正文字号（用户偏好，App 给出）。
    public init(
        model: DynamicDetailModel,
        likes: DynamicLikeStore,
        gridHost: NativeVideoGridHostContext,
        articleBodyFontSize: CGFloat,
        onSelectVideo: @escaping (String) -> Void,
        onOpenSpace: @escaping DynamicFeedView.OpenSpace,
        onOpenLink: @escaping DynamicFeedView.OpenLink,
        onOpenPictures: @escaping DynamicFeedView.OpenPictures,
        onSetLiked: @escaping DynamicFeedView.SetLiked
    ) {
        self.model = model
        self.likes = likes
        self.gridHost = gridHost
        self.articleBodyFontSize = articleBodyFontSize
        actions = DynamicCardActions(
            openSpace: onOpenSpace,
            openPlayback: onSelectVideo,
            openLink: onOpenLink,
            openPictures: onOpenPictures,
            setLiked: onSetLiked
        )
    }

    public var body: some View {
        if let item = model.item, item.isArticle {
            DynamicArticleDetailContent(
                model: model,
                item: item,
                bodyFontSize: articleBodyFontSize,
                onOpenLink: actions.openLink,
                onOpenPictures: actions.openPictures
            )
        } else if let item = model.item {
            NativeGridView<DynamicCardKind>(
                items: [
                    DynamicCardPresentation(
                        item: likes.displayed(item),
                        isDetail: true,
                        locale: locale
                    )
                ],
                context: DynamicCardContext(rendering: model.rendering, actions: actions),
                accessibilityLabel: LibraryFeatureStrings.localized("动态详情", locale: locale),
                tailState: .end,
                host: gridHost,
                onNearEnd: {},
                onSelect: { _ in },
                cardMenu: { DynamicCardGrid.webLinksMenu(for: $0.dynamicID, openURL: openURL) }
            )
            .ignoresSafeArea(.container, edges: .top)
        }
    }
}
