import BiliApplication
import BiliCommentsUI
import BiliModels
import BiliVideoCollectionUI
import CoreGraphics

/// 「全部」列表的卡片种类：测高单列（卡片不超过 `DynamicCardGeometry.maximumCardWidth`、在视口里居中），行高与卡片
/// 排版是同一份计算（`DynamicCardRendering.layout`）。
enum DynamicCardKind: NativeGridCardKind {
    typealias Item = DynamicCardCollectionItem

    static var layoutStyle: NativeGridLayoutStyle {
        .measuredColumn(maximumItemWidth: DynamicCardGeometry.maximumCardWidth)
    }

    @MainActor
    static func measuredHeight(
        of presentation: DynamicCardPresentation,
        width: CGFloat,
        context: DynamicCardContext
    ) -> CGFloat {
        context.rendering.layout(of: presentation, width: width).height
    }
}

/// 动态卡片从窗口拿到的依赖（网格的卡片 context，见 `NativeGridCardItem`）：渲染资源与卡片里各处可点内容的去向。
///
/// 点卡片正文、「全文」与评论数不在这里：它们与点击、回车一样经网格的激活（`onSelect`）交给 Feature。
@MainActor
struct DynamicCardContext {
    let rendering: DynamicCardRendering
    let actions: DynamicCardActions
}

/// 卡片里可点内容的去向，由 App 经 `DynamicFeedView` 注入。
///
/// 卡片在配置时取用这一份、直到下次配置；App 给的闭包都只转发到窗口级的稳定对象（导航协调者、评论链接打开器、图片预览
/// 的 owner），所以沿用配置时的那一份不会走偏。
struct DynamicCardActions {
    /// 点头像或名字：作者的空间（只给有正整数 mid 的作者）。
    let openSpace: (VideoOwner) -> Void
    /// 点内嵌视频：在应用内播放这个 BVID。
    let openPlayback: (String) -> Void
    /// 点正文里的链接：与评论同一条链接路由。
    let openLink: (CommentLinkTarget) -> Void
    /// 点图片：评论图片预览。
    let openPictures: (NativePlaybackCommentPictureGallery) -> Void
    /// 点底栏的赞：要的结果是卡片此刻显示的反面（已赞时取消、未赞时赞上）。
    let setLiked: (DynamicLikeTarget, Bool) -> Void
}
