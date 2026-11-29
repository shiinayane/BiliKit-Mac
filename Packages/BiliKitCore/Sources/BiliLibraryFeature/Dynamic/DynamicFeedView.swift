import BiliApplication
import BiliModels
import BiliVideoCollectionUI
import SwiftUI

/// 动态来源的根视图：给资料库列表的共用根视图（`LibraryVideoListView`）提供动态的文案与卡片映射（`DynamicVideoCard`）；
/// 登录门槛、加载、刷新、显式继续与网格的语义都在共用视图。
///
/// 只显示「视频」列表的视频网格；卡片菜单与观看历史相同（加入稍后再看）。
public struct DynamicFeedView: View {
    @Environment(\.locale) private var locale
    private let model: DynamicFeedViewModel
    private let accountState: AccountPresentationState
    private let gridHost: NativeVideoGridHostContext
    /// 选中一个视频：卡片的 BVID。
    private let onSelect: (String) -> Void
    private let onPresentAuthentication: () -> Void

    public init(
        model: DynamicFeedViewModel,
        accountState: AccountPresentationState,
        gridHost: NativeVideoGridHostContext,
        onSelect: @escaping (String) -> Void,
        onPresentAuthentication: @escaping () -> Void
    ) {
        self.model = model
        self.accountState = accountState
        self.gridHost = gridHost
        self.onSelect = onSelect
        self.onPresentAuthentication = onPresentAuthentication
    }

    public var body: some View {
        LibraryVideoListView(
            model: model,
            text: text,
            card: { DynamicVideoCard.presentation($0) },
            watchLaterAction: .add,
            accountState: accountState,
            gridHost: gridHost,
            onSelect: onSelect,
            onPresentAuthentication: onPresentAuthentication
        )
    }

    private var text: LibraryVideoListText {
        LibraryVideoListText(
            signInTitle: LibraryFeatureStrings.localized("登录后查看动态", locale: locale),
            signInDescription: LibraryFeatureStrings.localized(
                "动态只在登录期间加载，不会保存到本机。",
                locale: locale
            ),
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
