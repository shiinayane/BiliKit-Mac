import BiliModels
import BiliUI
import BiliVideoCollectionUI
import SwiftUI

/// 专栏搜索结果的已加载网格：视频卡片外观（`SearchArticleCard`），交给共享的 `NativeVideoGridView`；用 AppKit 网格的理由见
/// ARCHITECTURE「原生 AppKit 集合视图」。
///
/// 点卡片交出 cv 号（App 经链接路由打开阅读栏）；没有卡片菜单：卡片 ID 不是 BV 号，视频的写操作与链接都不适用。
struct SearchArticleGridView: View {
    @Environment(\.locale) private var locale
    let articles: [SearchArticle]
    let tailState: NativeVideoGridTailState
    let host: NativeVideoGridHostContext
    let loadMore: () -> Void
    let onOpen: (Int64) -> Void
    /// 卡片展示数据按位置缓存，加载更多时只生成新追加的卡片，见 `NativeGridCardCache`。
    @State private var cards = NativeGridCardCache<SearchArticle, NativeVideoCardPresentation>()

    var body: some View {
        NativeVideoGridView(
            items: cards.cards(for: articles) {
                SearchArticleCard.presentation($0, locale: locale)
            },
            accessibilityLabel: BrowseFeatureStrings.localized("搜索结果专栏", locale: locale),
            tailState: tailState,
            host: host,
            onNearEnd: loadMore,
            onSelect: select,
            cardMenu: { _ in nil }
        )
    }

    private func select(_ cardID: String) {
        guard let article = articles.first(where: { $0.id == cardID }) else { return }
        onOpen(article.cv)
    }
}

/// 用户搜索结果的已加载网格：关注列表同一种人物卡片（`SearchUserCard`），点卡片交出这个人（App 压一层整页空间页）。
///
/// 没有卡片菜单：搜索结果不给关注关系，关注列表那组写操作在这里无从判断该显示哪一个。
struct SearchUserGridView: View {
    @Environment(\.locale) private var locale
    let users: [SearchUser]
    let tailState: NativeVideoGridTailState
    let host: NativeVideoGridHostContext
    let loadMore: () -> Void
    let onOpen: (VideoOwner) -> Void
    @State private var cards = NativeGridCardCache<SearchUser, NativePersonCardPresentation>()

    var body: some View {
        NativeGridView<NativePersonCardKind>(
            items: cards.cards(for: users) { SearchUserCard.presentation($0, locale: locale) },
            accessibilityLabel: BrowseFeatureStrings.localized("搜索结果用户", locale: locale),
            tailState: tailState,
            host: host,
            onNearEnd: loadMore,
            onSelect: select,
            cardMenu: { _ in nil }
        )
    }

    private func select(_ cardID: String) {
        guard let user = users.first(where: { $0.id == cardID }) else { return }
        onOpen(user.owner)
    }
}
