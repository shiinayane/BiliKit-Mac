import BiliApplication
import BiliCommentsUI
import BiliModels
import BiliUI
import BiliVideoCollectionUI
import SwiftUI

/// 动态来源的根视图：按会话选中的列表种类显示「全部」的居中单列卡片（`DynamicCardGrid`）或「视频」的视频网格
/// （`DynamicVideoCard`，卡片菜单与观看历史相同：加入稍后再看）。
///
/// 登录门槛、工具栏（正中是 App 给的「全部／视频／专栏」分段，右侧是刷新）、加载、刷新、显式继续与空态、失败的语义都在资料库共用的视图
/// （「视频」经 `LibraryVideoListView`，「全部」经 `LibrarySourceShell` 与 `LibraryListContentView`）。`.task` 在内容出现时
/// 调用 `loadIfNeeded()`；换种类由会话直接从空列表重新加载。两种网格的卡片种类不同，网格保活按种类区分（App 把种类作为
/// 内容身份），换种类时网格整块重建。
public struct DynamicFeedView: View {
    /// 点作者：作者的空间。
    public typealias OpenSpace = (VideoOwner) -> Void
    /// 点正文里的链接：评论的链接路由。
    public typealias OpenLink = (CommentLinkTarget) -> Void
    /// 点图片：评论图片预览。
    public typealias OpenPictures = (NativePlaybackCommentPictureGallery) -> Void
    /// 点开一条动态（卡片、「全文」与评论数）：压一层详情页。
    public typealias OpenDetail = (DynamicItem) -> Void
    /// 点底栏的赞：目标与要的结果（卡片此刻显示的反面）。
    public typealias SetLiked = (DynamicLikeTarget, Bool) -> Void

    @Environment(\.locale) private var locale
    private let session: DynamicFeedSession
    private let accountState: AccountPresentationState
    private let gridHost: NativeVideoGridHostContext
    private let actions: DynamicCardActions
    private let onOpenDetail: OpenDetail
    private let onPresentAuthentication: () -> Void
    /// 工具栏正中的「全部／视频／专栏」分段（App 宿主）。
    private let categoryControl: AnyView

    /// `onSelectVideo` 是选中视频（「视频」网格的卡片与「全部」卡片里的内嵌视频）的 BVID；`onOpenSpace` 只给有正整数 mid
    /// 的作者；`onOpenLink` 与 `onOpenPictures` 与评论区同一条链接路由与同一个图片预览；`onOpenDetail` 只收到能在应用内
    /// 显示的动态（`DynamicItem.opensDetailPage`），其余在浏览器中打开；`onSetLiked` 是点底栏的赞（目标与要的结果）。
    public init(
        session: DynamicFeedSession,
        accountState: AccountPresentationState,
        gridHost: NativeVideoGridHostContext,
        onSelectVideo: @escaping (String) -> Void,
        onOpenSpace: @escaping OpenSpace,
        onOpenLink: @escaping OpenLink,
        onOpenPictures: @escaping OpenPictures,
        onOpenDetail: @escaping OpenDetail,
        onSetLiked: @escaping SetLiked,
        onPresentAuthentication: @escaping () -> Void,
        categoryControl: AnyView
    ) {
        self.session = session
        self.accountState = accountState
        self.gridHost = gridHost
        actions = DynamicCardActions(
            openSpace: onOpenSpace,
            openPlayback: onSelectVideo,
            openLink: onOpenLink,
            openPictures: onOpenPictures,
            setLiked: onSetLiked
        )
        self.onOpenDetail = onOpenDetail
        self.onPresentAuthentication = onPresentAuthentication
        self.categoryControl = categoryControl
    }

    public var body: some View {
        switch session.filter {
        case .video:
            LibraryVideoListView(
                model: session.model,
                text: videoText,
                card: { DynamicVideoCard.presentation($0) },
                watchLaterAction: .add,
                accountState: accountState,
                gridHost: gridHost,
                onSelect: actions.openPlayback,
                onPresentAuthentication: onPresentAuthentication,
                categoryControl: categoryControl
            )
        case .all, .article:
            // 专栏与「全部」同一种卡片列表：专栏卡片点开进详情页的阅读栏。
            allDynamics
        }
    }

    private var allDynamics: some View {
        let model = session.model
        let text = allText
        return LibrarySourceShell(
            accountState: accountState,
            signInTitle: text.signInTitle,
            signInDescription: text.signInDescription,
            onPresentAuthentication: onPresentAuthentication,
            toolbarControls: nil,
            categoryControl: categoryControl,
            isBusy: { model.isBusy },
            refresh: model.reload,
            content: {
                LibraryListContentView(
                    model: model,
                    text: text,
                    loading: {
                        // 卡片高矮不一，骨架画不出真实的样子（见 ARCHITECTURE「加载呈现」），与关注页一样直接转圈。
                        ProgressView()
                            .controlSize(.large)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityLabel(text.loading)
                            .revealsAfterLoadingDelay()
                    },
                    grid: { items, tailState in
                        DynamicCardGrid(
                            items: items,
                            tailState: tailState,
                            accessibilityLabel: text.gridAccessibilityLabel,
                            gridHost: gridHost,
                            rendering: session.cardRendering,
                            likes: session.likes,
                            actions: actions,
                            onOpenDetail: onOpenDetail,
                            onNearEnd: model.loadMore
                        )
                    }
                )
                .task {
                    model.loadIfNeeded()
                    await model.waitForCurrentTask()
                }
            }
        )
    }

    private var signInTitle: String {
        LibraryFeatureStrings.localized("登录后查看动态", locale: locale)
    }

    private var signInDescription: String {
        LibraryFeatureStrings.localized("动态只在登录期间加载，不会保存到本机。", locale: locale)
    }

    /// 「全部」与「专栏」共用卡片列表，空页与读屏说法按列表种类区分。
    private var allText: LibraryVideoListText {
        let isArticle = session.filter == .article
        return LibraryVideoListText(
            signInTitle: signInTitle,
            signInDescription: signInDescription,
            loading: LibraryFeatureStrings.localized("正在加载动态", locale: locale),
            emptyTitle: isArticle
                ? LibraryFeatureStrings.localized("还没有专栏", locale: locale)
                : LibraryFeatureStrings.localized("还没有动态", locale: locale),
            emptySymbol: "dot.radiowaves.left.and.right",
            emptyDescription: isArticle
                ? LibraryFeatureStrings.localized("你关注的人发的专栏会显示在这里。", locale: locale)
                : LibraryFeatureStrings.localized("你关注的人发的动态会显示在这里。", locale: locale),
            failureTitle: LibraryFeatureStrings.localized("无法加载动态", locale: locale),
            refreshing: LibraryFeatureStrings.localized("正在刷新动态", locale: locale),
            loadingMore: LibraryFeatureStrings.localized("正在加载更多…", locale: locale),
            gridAccessibilityLabel: isArticle
                ? LibraryFeatureStrings.localized("专栏动态", locale: locale)
                : LibraryFeatureStrings.localized("动态", locale: locale),
            manualContinue: LibraryVideoListText.ManualContinue(
                emptyDescription: isArticle
                    ? LibraryFeatureStrings.localized(
                        "当前页没有可显示的专栏，可以继续查看更早的动态。",
                        locale: locale
                    )
                    : LibraryFeatureStrings.localized(
                        "当前页没有可显示的动态，可以继续查看更早的动态。",
                        locale: locale
                    ),
                actionTitle: LibraryFeatureStrings.localized("加载更早的动态", locale: locale)
            )
        )
    }

    private var videoText: LibraryVideoListText {
        LibraryVideoListText(
            signInTitle: signInTitle,
            signInDescription: signInDescription,
            loading: LibraryFeatureStrings.localized("正在加载动态", locale: locale),
            emptyTitle: LibraryFeatureStrings.localized("还没有视频动态", locale: locale),
            emptySymbol: "dot.radiowaves.left.and.right",
            emptyDescription: LibraryFeatureStrings.localized(
                "你关注的 UP 主投稿的视频会显示在这里。",
                locale: locale
            ),
            failureTitle: LibraryFeatureStrings.localized("无法加载动态", locale: locale),
            refreshing: LibraryFeatureStrings.localized("正在刷新动态", locale: locale),
            loadingMore: LibraryFeatureStrings.localized("正在加载更多…", locale: locale),
            gridAccessibilityLabel: LibraryFeatureStrings.localized("动态视频", locale: locale),
            manualContinue: LibraryVideoListText.ManualContinue(
                emptyDescription: LibraryFeatureStrings.localized(
                    "当前页没有可显示的视频动态，可以继续查看更早的动态。",
                    locale: locale
                ),
                actionTitle: LibraryFeatureStrings.localized("加载更早的动态", locale: locale)
            )
        )
    }
}
