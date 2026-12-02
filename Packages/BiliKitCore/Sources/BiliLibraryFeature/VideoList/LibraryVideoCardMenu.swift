import BiliModels
import BiliUI
import BiliVideoCollectionUI
import SwiftUI

/// 观看历史、稍后再看、动态与收藏夹网格的卡片菜单：视频列表的网格（`LibraryVideoGrid`）与收藏夹内容
/// （`FavoriteFolderContentView`）都把它交给 `NativeVideoGridView` 的 `cardMenu`。
///
/// 「查看空间」一组（卡片有 UP 主入口、App 注入了 `openOwnerSpace` 时）、写操作一组加「拷贝链接」「在浏览器中打开」一组，规则在共用的 `NativeVideoCardMenu.video`：观看历史、动态与收藏夹给
/// 「添加到稍后再看」（只给可进入播放的卡片），稍后再看页给「从稍后再看移除」（⌘⌫ 同一项；失效等不可用条目也能移除，
/// 但没有链接项）；可进入播放的卡片都有「收藏到…」。收藏夹页另给 `removeFromFavoriteFolder`（视频条目才有，⌘⌫），
/// 没有 BVID 的失效视频只有这一项；其他 ID 不是合法 BVID 的卡片（专栏、不可用条目）只有「查看空间」，没有 UP 主入口时没有菜单。`writing` 是 App 从环境注入的写入口，
/// 未登录或复核中时写操作项禁用；`openURL` 是视图从环境取得的系统 `OpenURLAction`。无状态。
enum LibraryVideoCardMenu {
    @MainActor
    static func menu(
        for card: NativeVideoCardPresentation,
        openURL: OpenURLAction,
        writing: VideoCardAccountWriting?,
        openOwnerSpace: OpenUploaderSpaceAction?,
        watchLater: NativeVideoCardMenu.WatchLaterAction,
        removeFromFavoriteFolder: (@MainActor @Sendable () -> Void)? = nil
    ) -> NativeVideoCardMenu? {
        NativeVideoCardMenu.video(
            videoID: card.id,
            isActivatable: card.isActivatable,
            webPageURL: BVID.webPageURL(card.id),
            openURL: openURL,
            writing: writing,
            watchLater: watchLater,
            removeFromFavoriteFolder: removeFromFavoriteFolder,
            ownerSpace: NativeVideoCardMenu.Item.ownerSpace(for: card, open: openOwnerSpace)
        )
    }
}
