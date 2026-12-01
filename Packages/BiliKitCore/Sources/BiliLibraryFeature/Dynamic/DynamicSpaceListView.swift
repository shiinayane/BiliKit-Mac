import BiliApplication
import BiliCommentsUI
import BiliModels
import BiliUI
import BiliVideoCollectionUI
import SwiftUI

/// 整页空间页的「动态」：这个人空间里的动态，与动态来源「全部」同样的居中单列卡片（`DynamicCardGrid`）。
///
/// 空间头部由调用方给出（VideoDetail 的头部视图，App 拼上），是网格的顶部附加视图；网格在各状态下都在，头部始终是同一个
/// 宿主（与投稿页签一致，不丢头部里的焦点），加载、空页、失败、显式继续与分页胶囊由资料库共用的列表视图画在头部下方
/// （`LibraryListContentView` 的 `headerHeight`）。只按账户读取：登录门槛也画在头部下方，且不放登录按钮（登录会清空浏览
/// 历史、离开空间页），未登录时不发请求（接口未登录返回空列表）。列表与这个人由 `DynamicSpaceFeed` 持有，页面只在已登录时
/// `loadIfNeeded`。
public struct DynamicSpaceListView: View {
    @Environment(\.locale) private var locale
    private let session: DynamicFeedSession
    private let accountState: AccountPresentationState
    private let header: AnyView
    private let headerHeight: CGFloat
    private let gridHost: NativeVideoGridHostContext
    private let actions: DynamicCardActions
    private let onOpenDetail: DynamicFeedView.OpenDetail
    private let onPresentAuthentication: () -> Void

    /// `header` 是空间头部，`headerHeight` 是它在网格顶部占的高度；其余去向与动态来源相同（见 `DynamicFeedView`）。
    ///
    /// `onPresentAuthentication` 只用于暂时无法确认登录状态时的「查看账号状态」：查看账号页不改变登录状态、不清空历史。
    /// 确定未登录时不放登录按钮，所以这里不会被用来登录。
    public init(
        session: DynamicFeedSession,
        accountState: AccountPresentationState,
        header: AnyView,
        headerHeight: CGFloat,
        gridHost: NativeVideoGridHostContext,
        onSelectVideo: @escaping (String) -> Void,
        onOpenSpace: @escaping DynamicFeedView.OpenSpace,
        onOpenLink: @escaping DynamicFeedView.OpenLink,
        onOpenPictures: @escaping DynamicFeedView.OpenPictures,
        onOpenDetail: @escaping DynamicFeedView.OpenDetail,
        onSetLiked: @escaping DynamicFeedView.SetLiked,
        onPresentAuthentication: @escaping () -> Void
    ) {
        self.session = session
        self.accountState = accountState
        self.header = header
        self.headerHeight = headerHeight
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
    }

    private var isSignedIn: Bool {
        if case .signedIn = accountState { true } else { false }
    }

    public var body: some View {
        let model = session.space.model
        ZStack(alignment: .top) {
            DynamicCardGrid(
                items: isSignedIn ? model.state.loadedItems : [],
                tailState: model.gridTailState,
                accessibilityLabel: LibraryFeatureStrings.localized("空间动态", locale: locale),
                gridHost: gridHost,
                rendering: session.cardRendering,
                likes: session.likes,
                actions: actions,
                onOpenDetail: onOpenDetail,
                onNearEnd: model.loadMore,
                decorations: NativeVideoGridDecorations(
                    topAccessory: NativeVideoGridTopAccessory(
                        height: headerHeight,
                        content: header
                    ),
                    scrollToTopLabel: LibraryFeatureStrings.localized("返回顶部", locale: locale)
                )
            )
            .ignoresSafeArea(.container, edges: .top)
            AccountGateView(
                state: accountState,
                signInTitle: LibraryFeatureStrings.localized("登录后可以看到动态", locale: locale),
                signInDescription: LibraryFeatureStrings.localized(
                    "空间里的动态只在登录期间加载，不会保存到本机。",
                    locale: locale
                ),
                onPresentAuthentication: onPresentAuthentication,
                offersSignIn: false
            ) {
                LibraryListContentView(
                    model: model,
                    text: text,
                    loading: {
                        // 卡片高矮不一，骨架画不出真实的样子，与动态来源一样直接转圈。
                        ProgressView()
                            .controlSize(.large)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityLabel(text.loading)
                            .revealsAfterLoadingDelay()
                    },
                    grid: { _, _ in EmptyView() },
                    headerHeight: headerHeight
                )
            }
            .padding(.top, isSignedIn ? 0 : headerHeight)
        }
        // 任务按「是否登录 + 这个人」重启：父视图在 UP 主变化时让列表换人（清空，不请求），这里要在换人之后再加载；只按
        // 登录状态重启时，原地换人或回到历史里记下「动态」的那一项时，换人可能晚于这里的加载，列表就空着没人去请求。
        .task(id: LoadKey(isSignedIn: isSignedIn, memberID: session.space.memberID)) {
            guard isSignedIn, session.space.memberID != nil else { return }
            model.loadIfNeeded()
            await model.waitForCurrentTask()
        }
    }

    private struct LoadKey: Equatable {
        let isSignedIn: Bool
        let memberID: Int64?
    }

    private var text: LibraryVideoListText {
        LibraryVideoListText(
            signInTitle: LibraryFeatureStrings.localized("登录后可以看到动态", locale: locale),
            signInDescription: LibraryFeatureStrings.localized(
                "空间里的动态只在登录期间加载，不会保存到本机。",
                locale: locale
            ),
            loading: LibraryFeatureStrings.localized("正在加载动态", locale: locale),
            emptyTitle: LibraryFeatureStrings.localized("没有动态", locale: locale),
            emptySymbol: "dot.radiowaves.left.and.right",
            emptyDescription: LibraryFeatureStrings.localized("这位 UP 主还没有发过动态。", locale: locale),
            failureTitle: LibraryFeatureStrings.localized("无法加载动态", locale: locale),
            refreshing: LibraryFeatureStrings.localized("正在刷新动态", locale: locale),
            loadingMore: LibraryFeatureStrings.localized("正在加载更多…", locale: locale),
            gridAccessibilityLabel: LibraryFeatureStrings.localized("空间动态", locale: locale),
            manualContinue: LibraryVideoListText.ManualContinue(
                emptyDescription: LibraryFeatureStrings.localized(
                    "当前页没有可显示的动态，可以继续查看更早的动态。",
                    locale: locale
                ),
                actionTitle: LibraryFeatureStrings.localized("加载更早的动态", locale: locale)
            )
        )
    }
}
