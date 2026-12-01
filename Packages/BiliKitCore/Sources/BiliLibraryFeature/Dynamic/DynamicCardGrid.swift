import BiliCommentsUI
import BiliModels
import BiliUI
import BiliVideoCollectionUI
import SwiftUI

/// 「全部」列表的卡片网格：每条动态一张卡片，点卡片（含回车、读屏按下、「全文」与评论数）进入应用内的详情页
/// （`DynamicItem.opensDetailPage`，专栏在那里显示阅读栏），没有评论区的在浏览器中打开；右键菜单是「拷贝链接」「在浏览器中打开」。
///
/// 动态的网页地址只由 `DynamicID.webPageURL` 按校验过的 ID 在本地拼出，打开只经系统 `OpenURLAction`（见 SECURITY-MODEL §4）。
/// 卡片展示值按位置缓存（`NativeGridCardCache`），加载更多时只生成新追加的卡片。
struct DynamicCardGrid: View {
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    let items: [DynamicItem]
    let tailState: NativeVideoGridTailState
    let accessibilityLabel: String
    let gridHost: NativeVideoGridHostContext
    let rendering: DynamicCardRendering
    /// 本地点赞状态：卡片按它显示赞与计数（`DynamicLikeStore.displayed`）。
    let likes: DynamicLikeStore
    let actions: DynamicCardActions
    let onOpenDetail: (DynamicItem) -> Void
    let onNearEnd: () -> Void
    /// 网格的装饰：整页空间页的「动态」带空间头部与「返回顶部」，动态来源没有。
    var decorations: NativeVideoGridDecorations = .none
    @State private var cards = NativeGridCardCache<DynamicItem, DynamicCardPresentation>()

    var body: some View {
        NativeGridView<DynamicCardKind>(
            items: cards.cards(for: items.map(likes.displayed)) {
                DynamicCardPresentation(item: $0, locale: locale)
            },
            context: DynamicCardContext(rendering: rendering, actions: actions),
            accessibilityLabel: accessibilityLabel,
            tailState: tailState,
            decorations: decorations,
            host: gridHost,
            onNearEnd: onNearEnd,
            onSelect: open,
            cardMenu: { Self.webLinksMenu(for: $0.dynamicID, openURL: openURL) }
        )
    }

    private func open(_ cardID: String) {
        if let item = items.first(where: { $0.id.rawValue == cardID }), item.opensDetailPage {
            onOpenDetail(item)
            return
        }
        guard let url = DynamicID(rawValue: cardID)?.webPageURL else { return }
        openURL(url)
    }

    /// 列表与详情页卡片共用的右键菜单：「拷贝链接」「在浏览器中打开」。
    static func webLinksMenu(for id: DynamicID, openURL: OpenURLAction) -> NativeVideoCardMenu? {
        guard let url = id.webPageURL else { return nil }
        return NativeVideoCardMenu(
            sections: [
                NativeVideoCardMenu.Item.webLinks(
                    isActivatable: true,
                    webPageURL: url,
                    openURL: openURL
                )
            ]
        )
    }
}
