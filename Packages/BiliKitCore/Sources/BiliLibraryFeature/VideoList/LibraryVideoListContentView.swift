import BiliApplication
import BiliModels
import BiliUI
import BiliVideoCollectionUI
import SwiftUI

/// 资料库列表页的来源文案，由来源的根视图按当前 locale 本地化后交给共用视图。
struct LibraryVideoListText {
    /// 显式继续策略的来源（观看历史）空页之后的文案。
    struct ManualContinue {
        /// 当前页没有可显示条目、但还能继续时的空态说明。
        let emptyDescription: String
        /// 显式继续按钮的标题。
        let actionTitle: String
    }

    /// 条件筛掉了全部结果时的空态：取代来源的普通空态，并给出清除条件的动作。
    struct FilteredEmpty {
        let title: String
        let description: String
        let clearTitle: String
        let clear: () -> Void
    }

    let signInTitle: String
    let signInDescription: String
    let loading: String
    let emptyTitle: String
    let emptySymbol: String
    let emptyDescription: String
    let failureTitle: String
    let refreshing: String
    let loadingMore: String
    let gridAccessibilityLabel: String
    /// 只有显式继续策略的来源给出；停止策略的来源没有显式继续入口。
    let manualContinue: ManualContinue?
    /// 只在来源有筛选或关键词在起作用时给出（稍后再看）；为 nil 时空结果用普通空态。
    var filteredEmpty: FilteredEmpty? = nil
}

/// 网格的输入：从列表状态取出条目与分页状态。
///
/// 没有条目的 `loaded`、加载中与失败时构造失败，由空页、骨架或失败页接手；加载更多期间总能构造。
struct LibraryVideoListLoadedSurface<Item: Sendable & Equatable, Cursor: Equatable & Sendable>:
    Equatable
{
    let items: [Item]
    let canLoadMore: Bool
    let isLoadingMore: Bool
    let requiresManualLoadMore: Bool
    let loadMoreError: ContentApplicationError?

    init?(state: LibraryVideoListState<Item, Cursor>, requiresManualLoadMore: Bool) {
        switch state {
        case .loaded(let items, let continuation, let loadMoreError)
        where !items.isEmpty:
            self.items = items
            canLoadMore = continuation != nil
            isLoadingMore = false
            self.requiresManualLoadMore = requiresManualLoadMore
            self.loadMoreError = loadMoreError
        case .loadingMore(let items, _):
            self.items = items
            canLoadMore = true
            isLoadingMore = true
            self.requiresManualLoadMore = false
            loadMoreError = nil
        case .idle, .loading, .loaded, .failed:
            return nil
        }
    }
}

/// 已登录时的资料库列表主区：视频列表（观看历史、稍后再看、动态）与关注页共用。
///
/// 按 `LibraryVideoListModel` 的状态显示加载中、空页、失败页或原生网格，叠加刷新与分页状态胶囊；凭据失败的说明按模型的
/// 账户复核进度区分。
///
/// 不拥有请求、分页与复核（`LibraryVideoListModel`）。加载中的样子与网格由来源给出：视频列表是卡片骨架与视频卡片网格
/// （`LibraryVideoGrid`），关注页是转圈与人物卡片网格；网格的近尾加载接到模型，尾标与刷新、分页胶囊在这里。
struct LibraryListContentView<
    Item: Sendable & Equatable,
    Cursor: Equatable & Sendable,
    Loading: View,
    Grid: View
>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    let model: LibraryVideoListModel<Item, Cursor>
    let text: LibraryVideoListText
    @ViewBuilder let loading: () -> Loading
    /// 有条目时的网格：参数是条目与尾部状态，近尾时调用 `model.loadMore`。
    @ViewBuilder let grid: (_ items: [Item], _ tailState: NativeVideoGridTailState) -> Grid
    /// 网格由调用方一直放在下面、顶部带一块这么高的头部时给出。
    ///
    /// 用于整页空间页的「动态」：头部是网格的顶部附加视图，各状态下都在，焦点不丢。这时有条目的状态不画 `grid`、只叠刷新
    /// 与分页胶囊，其余状态的内容画在头部下方。
    var headerHeight: CGFloat? = nil

    var body: some View {
        ZStack {
            content
                .padding(.top, isShowingStateBelowHeader ? headerHeight ?? 0 : 0)
                .transition(.opacity)
        }
        .animation(
            LoadingStateTransition.animation(reduceMotion: reduceMotion),
            value: visualPhase
        )
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .idle, .loading:
            loading()
        case .loaded(let items, let continuation, let loadMoreError) where items.isEmpty:
            emptyList(
                canLoadMore: continuation != nil,
                loadMoreError: loadMoreError
            )
        case .failed(let error):
            failures.view(error, fallbackTitle: text.failureTitle, retry: { model.reload() })
        case .loaded, .loadingMore:
            // 有条目的 loaded 与加载更多共用这一支，网格在加载更多前后保持同一视图身份；
            // 这两种状态下 surface 总能构造。
            if let surface = LibraryVideoListLoadedSurface(
                state: model.state,
                requiresManualLoadMore: model.requiresManualLoadMore
            ) {
                list(surface)
            }
        }
    }

    /// 头部由调用方的网格承载、此刻画的是加载、空页或失败（有条目时只有胶囊，不让出头部的位置）。
    private var isShowingStateBelowHeader: Bool {
        guard headerHeight != nil else { return false }
        if case .loadingMore = model.state { return false }
        if case .loaded(let items, _, _) = model.state, !items.isEmpty { return false }
        return true
    }

    private var visualPhase: LoadingVisualPhase {
        switch model.state {
        case .idle, .loading:
            .loading
        case .loaded(let items, _, _) where items.isEmpty:
            .empty
        case .loaded, .loadingMore:
            .content
        case .failed:
            .failure
        }
    }

    @ViewBuilder
    private func emptyList(
        canLoadMore: Bool,
        loadMoreError: ContentApplicationError?
    ) -> some View {
        if let filteredEmpty = text.filteredEmpty, !canLoadMore, loadMoreError == nil {
            ContentUnavailableView {
                Label(filteredEmpty.title, systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text(filteredEmpty.description)
            } actions: {
                Button(filteredEmpty.clearTitle, action: filteredEmpty.clear)
            }
        } else {
            unfilteredEmptyList(canLoadMore: canLoadMore, loadMoreError: loadMoreError)
        }
    }

    private func unfilteredEmptyList(
        canLoadMore: Bool,
        loadMoreError: ContentApplicationError?
    ) -> some View {
        ContentUnavailableView {
            Label(text.emptyTitle, systemImage: text.emptySymbol)
        } description: {
            if let loadMoreError {
                Text(failures.message(for: loadMoreError))
            } else if canLoadMore, let manualContinue = text.manualContinue {
                Text(manualContinue.emptyDescription)
            } else {
                Text(text.emptyDescription)
            }
        } actions: {
            if canLoadMore, loadMoreError?.isRetryable ?? true,
                let manualContinue = text.manualContinue
            {
                Button(manualContinue.actionTitle) {
                    model.loadMore()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func list(
        _ surface: LibraryVideoListLoadedSurface<Item, Cursor>
    ) -> some View {
        Group {
            if headerHeight == nil {
                grid(surface.items, model.gridTailState)
            } else {
                // 网格在调用方那里；这一层只承载胶囊，点按穿过去落到网格上。
                Color.clear.allowsHitTesting(false)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .overlay(alignment: .top) {
            RefreshStatusCapsule(
                isRefreshing: model.isRefreshing,
                refreshingLabel: text.refreshing,
                errorMessage: model.refreshError.map(failures.message(for:))
            )
            .padding(.top, headerHeight ?? 0)
        }
        .overlay(alignment: .bottom) {
            PaginationStatusOverlay(paginationStatus(surface))
        }
    }

    private func paginationStatus(
        _ surface: LibraryVideoListLoadedSurface<Item, Cursor>
    ) -> PaginationStatusOverlay.Status {
        if surface.isLoadingMore {
            return .loadingMore(label: text.loadingMore)
        }
        if let loadMoreError = surface.loadMoreError {
            let canRetry = surface.canLoadMore && loadMoreError.isRetryable
            return .failed(
                message: failures.message(for: loadMoreError),
                retry: canRetry ? { model.loadMore() } : nil
            )
        }
        if surface.requiresManualLoadMore, let manualContinue = text.manualContinue {
            return .manualLoadMore(
                title: manualContinue.actionTitle,
                action: { model.loadMore() }
            )
        }
        return .idle
    }

    /// 失败文案按模型的账户复核进度区分（`LibraryContentFailure`）。
    private var failures: LibraryContentFailure {
        LibraryContentFailure(
            isAwaitingRevalidation: model.isAwaitingAuthenticationRevalidation,
            locale: locale
        )
    }
}

/// 视频列表（观看历史、稍后再看、动态）的网格：视频卡片按位置缓存，卡片菜单取 `LibraryVideoCardMenu`，写入口来自 App 注入的
/// 环境 `videoCardAccountWriting`；滚动位置、回顶请求与图片管线由根视图从 App 窗口转交。
struct LibraryVideoGrid<Item: Sendable & Equatable>: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.videoCardAccountWriting) private var accountWriting
    @Environment(\.openUploaderSpace) private var openUploaderSpace
    let items: [Item]
    let tailState: NativeVideoGridTailState
    let accessibilityLabel: String
    /// 条目到卡片；返回 nil 的条目不出卡片（动态里没有视频主体的条目）。
    ///
    /// 空页、显式继续与加载更多仍按模型的条目判断，不按卡片数：全部条目都不出卡片的一页显示为空网格而不是空态。
    let card: (Item) -> NativeVideoCardPresentation?
    /// 卡片菜单的稍后再看写操作：稍后再看页是移除，观看历史与动态是加入。
    let watchLaterAction: NativeVideoCardMenu.WatchLaterAction
    let gridHost: NativeVideoGridHostContext
    let onNearEnd: () -> Void
    let onSelect: (String) -> Void
    /// 卡片展示数据按条目位置缓存（含不出卡片的条目），加载更多时只格式化新追加的条目，见 `NativeGridCardCache`。
    @State private var cards = NativeGridCardCache<Item, NativeVideoCardPresentation?>()

    var body: some View {
        NativeVideoGridView(
            items: cards.cards(for: items, make: card).compactMap(\.self),
            accessibilityLabel: accessibilityLabel,
            tailState: tailState,
            host: gridHost,
            onNearEnd: onNearEnd,
            onSelect: onSelect,
            cardMenu: {
                LibraryVideoCardMenu.menu(
                    for: $0,
                    openURL: openURL,
                    writing: accountWriting,
                    openOwnerSpace: openUploaderSpace,
                    watchLater: watchLaterAction
                )
            }
        )
    }
}

extension LibraryVideoListModel {
    /// 网格的尾部状态：尾标只在可自动加载时存在，显式继续门、加载更多失败与原地刷新都暂停近尾触发。
    ///
    /// 共用列表视图与自己放网格的调用方（整页空间页的「动态」）都经这里，两处的近尾判断一致。
    var gridTailState: NativeVideoGridTailState {
        let isLoadingMore: Bool = if case .loadingMore = state { true } else { false }
        return NativeVideoGridTailState(
            canLoadMore: paginationTailIdentity != nil,
            tailIdentity: paginationTailIdentity,
            isLoading: isLoadingMore
        )
    }
}
