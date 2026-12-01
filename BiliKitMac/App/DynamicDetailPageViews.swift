import BiliCommentsUI
import BiliLibraryFeature
import BiliVideoCollectionUI
import BiliVideoDetailFeature
import SwiftUI

/// 动态详情页的主区：Library 的 `DynamicDetailView` 铺上历史页底色。
///
/// 独立成 View 结构体，在自己的 `body` 里读模型，打开另一条动态时只刷新这一页。
struct DynamicDetailDestinationView: View {
    let model: DynamicDetailModel
    /// 专栏正文字号；在本视图的 body 里读，改字号只刷新这一页。
    let articleFontSize: ArticleReaderFontSizeStore
    let gridHost: NativeVideoGridHostContext
    let onSelectVideo: (String) -> Void
    let onOpenSpace: DynamicFeedView.OpenSpace
    let onOpenLink: DynamicFeedView.OpenLink
    let onOpenPictures: DynamicFeedView.OpenPictures
    /// 与列表共用的本地点赞状态（`DynamicFeedSession.likes`）与点赞入口（写入协调者）。
    let likes: DynamicLikeStore
    let onSetLiked: DynamicFeedView.SetLiked

    var body: some View {
        DynamicDetailView(
            model: model,
            likes: likes,
            gridHost: gridHost,
            articleBodyFontSize: articleFontSize.bodyFontSize,
            onSelectVideo: onSelectVideo,
            onOpenSpace: onOpenSpace,
            onOpenLink: onOpenLink,
            onOpenPictures: onOpenPictures,
            onSetLiked: onSetLiked
        )
        .historyPageBackground()
        .navigationTitle("动态")
    }
}

/// 动态详情页的侧栏：VideoDetail 的 `ContentCommentsSidebarView`，作者与评论区取自 Library 的详情模型。
///
/// App 在这里把两个 Feature 配成一页（Feature 之间不 import）。模型还没打开任何动态时（换页的同一次更新里）不显示。
struct DynamicDetailSidebar: View {
    let model: DynamicDetailModel
    /// 栈顶这一页的历史项；用作阅读位置的标识。
    let entryID: UInt64?
    let commentAssetURLResolver: CommentAssetURLResolver
    let commentImagePipeline: any VideoDetailImageLoading
    let onOpenCommentLink: DynamicFeedView.OpenLink
    let onOpenCommentPictures: DynamicFeedView.OpenPictures
    let onOpenUserSpace: DynamicFeedView.OpenSpace
    let isObscured: Bool
    let readingPosition: NativePlaybackSidebarReadingPosition
    /// 详情评论区的写入（窗口的 `dynamicCommentWrite`）。
    let commentWrite: PlaybackCommentWriteModel

    var body: some View {
        if let itemID = model.itemID, let author = model.author {
            ContentCommentsSidebarView(
                contextID: .dynamic(id: itemID),
                author: author,
                authorIsVIP: model.authorIsVIP,
                commentSubject: model.commentSubject,
                commentsModel: model.comments,
                commentAssetURLResolver: commentAssetURLResolver,
                commentImagePipeline: commentImagePipeline,
                onOpenCommentLink: onOpenCommentLink,
                onOpenCommentPictures: onOpenCommentPictures,
                onOpenUserSpace: onOpenUserSpace,
                isObscured: isObscured,
                readingPosition: readingPosition,
                readingPositionPlacement: entryID,
                commentWrite: commentWrite
            )
            .ignoresSafeArea(.container, edges: .top)
        }
    }
}
