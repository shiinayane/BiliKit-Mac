import BiliApplication
import BiliModels
import BiliVideoCollectionUI
import SwiftUI

/// 观看历史来源的根视图：给资料库列表的共用根视图（`LibraryVideoListView`）提供历史的文案与卡片映射；登录门槛、
/// 加载、刷新与网格的语义都在共用视图。
///
/// 卡片按条目分为视频、专栏与不可用条目（网格拒绝激活）。点视频进入播放；点专栏按 cv 号交给 App 的链接路由
/// （`CommentLinkTarget.article`，与正文里的 `read/cv` 链接同一条路：查出动态 ID 进阅读栏，查不到在浏览器中打开）。空态文字
/// 随分类变化；有关键词而结果为空时，空态改为“没有找到符合的观看历史”并经会话清除搜索。分类分段（工具栏正中）与搜索框的宿主在 App。
public struct WatchHistoryView: View {
    /// 打开一个站内链接目标（App 的评论链接路由）。
    public typealias OpenLink = (CommentLinkTarget) -> Void

    @Environment(\.locale) private var locale
    private let session: WatchHistorySession
    private let accountState: AccountPresentationState
    private let gridHost: NativeVideoGridHostContext
    /// 选中一个视频：BV 号与列表给的第一个分 P 的 CID（没有时为 nil），后者交给播放页提前请求播放清单。
    private let onSelectVideo: (String, Int64?) -> Void
    /// 打开一个站内链接目标；专栏经它打开。
    private let onOpenLink: OpenLink
    private let onPresentAuthentication: () -> Void
    /// 工具栏正中的「全部／视频／专栏」分段（App 宿主）。
    private let categoryControl: AnyView

    public init(
        session: WatchHistorySession,
        accountState: AccountPresentationState,
        gridHost: NativeVideoGridHostContext,
        onSelectVideo: @escaping (String, Int64?) -> Void,
        onOpenLink: @escaping OpenLink,
        onPresentAuthentication: @escaping () -> Void,
        categoryControl: AnyView
    ) {
        self.session = session
        self.accountState = accountState
        self.gridHost = gridHost
        self.onSelectVideo = onSelectVideo
        self.onOpenLink = onOpenLink
        self.onPresentAuthentication = onPresentAuthentication
        self.categoryControl = categoryControl
    }

    public var body: some View {
        LibraryVideoListView(
            model: session.model,
            text: text,
            card: { WatchHistoryCardPresentation(item: $0).nativeCard },
            watchLaterAction: .add,
            accountState: accountState,
            gridHost: gridHost,
            onSelect: select,
            onPresentAuthentication: onPresentAuthentication,
            categoryControl: categoryControl
        )
    }

    private func select(_ id: String) {
        guard let item = session.model.state.loadedItems.first(where: { $0.id == id }) else {
            return
        }
        switch item.content {
        case .video(let bvid, _, _, let firstPageCID):
            onSelectVideo(bvid, firstPageCID)
        case .article(let cv):
            onOpenLink(.article(cv: cv))
        case .unavailable:
            break
        }
    }

    private var text: LibraryVideoListText {
        LibraryVideoListText(
            signInTitle: LibraryFeatureStrings.localized("登录后查看观看历史", locale: locale),
            signInDescription: LibraryFeatureStrings.localized(
                "观看历史只在登录期间加载，不会保存到本机。",
                locale: locale
            ),
            loading: LibraryFeatureStrings.localized("正在加载观看历史", locale: locale),
            emptyTitle: LibraryFeatureStrings.localized("暂无可显示的观看历史", locale: locale),
            emptySymbol: "clock.arrow.circlepath",
            emptyDescription: emptyDescription,
            failureTitle: LibraryFeatureStrings.localized("无法加载观看历史", locale: locale),
            refreshing: LibraryFeatureStrings.localized("正在刷新观看历史", locale: locale),
            loadingMore: LibraryFeatureStrings.localized("正在加载更早的记录…", locale: locale),
            gridAccessibilityLabel: session.filter == .video
                ? LibraryFeatureStrings.localized("观看历史视频", locale: locale)
                : LibraryFeatureStrings.localized("观看历史", locale: locale),
            manualContinue: LibraryVideoListText.ManualContinue(
                emptyDescription: session.filter == .video
                    ? LibraryFeatureStrings.localized(
                        "当前页没有普通视频记录，可以继续检查更早的历史。",
                        locale: locale
                    )
                    : LibraryFeatureStrings.localized(
                        "当前页没有可显示的记录，可以继续检查更早的历史。",
                        locale: locale
                    ),
                actionTitle: LibraryFeatureStrings.localized("加载更早的记录", locale: locale)
            ),
            filteredEmpty: session.appliedKeyword.isEmpty
                ? nil
                : LibraryVideoListText.FilteredEmpty(
                    title: LibraryFeatureStrings.localized("没有找到符合的观看历史", locale: locale),
                    description: LibraryFeatureStrings.localized("试试换一个搜索词。", locale: locale),
                    clearTitle: LibraryFeatureStrings.localized("清除搜索", locale: locale),
                    clear: session.clearSearch
                )
        )
    }

    private var emptyDescription: String {
        switch session.filter {
        case .all:
            LibraryFeatureStrings.localized("在哔哩哔哩看过的视频与读过的专栏会显示在这里。", locale: locale)
        case .video:
            LibraryFeatureStrings.localized("在哔哩哔哩观看过的普通视频会显示在这里。", locale: locale)
        case .article:
            LibraryFeatureStrings.localized("在哔哩哔哩读过的专栏会显示在这里。", locale: locale)
        }
    }
}
