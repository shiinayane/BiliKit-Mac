import AppKit
import BiliApplication
import BiliModels
import Foundation

@testable import BiliCommentsUI

/// 评论各 Suite 共用的评论与评论行构造；Suite 遵循本协议即可直接调用，不各自复制。
protocol PlaybackSidebarFixtures {}

extension PlaybackSidebarFixtures {
    func commentThread(
        id: Int64,
        message: String,
        links: [CommentLink] = [],
        pictures: [CommentImage] = [],
        pictureCount: Int? = nil,
        replyCount: Int = 0,
        preview: [BiliModels.Comment] = [],
        author: CommentAuthor? = nil,
        provenance: [CommentProvenance] = []
    ) -> CommentThread {
        CommentThread(
            root: comment(
                id: id,
                message: message,
                links: links,
                pictures: pictures,
                pictureCount: pictureCount,
                replyCount: replyCount,
                author: author,
                provenance: provenance
            ),
            replyPreview: preview
        )
    }

    func comment(
        id: Int64,
        rootID: Int64? = nil,
        message: String,
        links: [CommentLink] = [],
        pictures: [CommentImage] = [],
        pictureCount: Int? = nil,
        replyCount: Int = 0,
        author: CommentAuthor? = nil,
        provenance: [CommentProvenance] = []
    ) -> BiliModels.Comment {
        BiliModels.Comment(
            id: CommentID(rawValue: id),
            rootID: rootID.map { CommentID(rawValue: $0) },
            payload: .available(
                CommentDetails(
                    author: author
                        ?? CommentAuthor(
                            id: CommentAuthorID(rawValue: "author-\(id)"),
                            name: "评论者\(id)",
                            level: 6,
                            isVIP: true
                        ),
                    content: CommentContent(
                        message: message,
                        links: links,
                        pictures: pictures,
                        pictureCount: pictureCount
                    ),
                    createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                    location: "东京",
                    likeCount: 42,
                    replyCount: replyCount,
                    provenance: provenance
                )
            )
        )
    }

    @MainActor
    func makeCommentTextRenderer(
        resolveURL: @escaping CommentAssetURLResolver = { _, _ in nil }
    ) -> NativePlaybackCommentTextRenderer {
        NativePlaybackCommentTextRenderer(
            imagePipeline: StubVideoDetailImageLoader(),
            resolveURL: resolveURL
        )
    }

    /// 按评论行自己的测量高度（宽 408）装配一条评论行并完成布局；取图全部未命中，没传的回调都不做事。
    @MainActor
    func configureThreadItem(
        _ item: NativePlaybackCommentThreadItem,
        with row: NativePlaybackCommentThreadPresentation,
        textRenderer: NativePlaybackCommentTextRenderer? = nil,
        onShowDialog: @escaping (BiliModels.Comment) -> Void = { _ in },
        onCloseDialog: @escaping () -> Void = {},
        onOpenPictures: @escaping (NativePlaybackCommentPictureGallery) -> Void = { _ in },
        onOpenAuthorSpace: ((CommentAuthor) -> Void)? = nil
    ) {
        item.view.frame = NSRect(
            x: 0,
            y: 0,
            width: 408,
            height: NativePlaybackCommentsItemMeasurement.thread(row, width: 408)
        )
        item.configure(
            presentation: row,
            textRenderer: textRenderer ?? makeCommentTextRenderer(),
            avatarLoader: NativePlaybackCommentAvatarLoader(
                imagePipeline: StubVideoDetailImageLoader(),
                resolveURL: { _, _ in nil }
            ),
            pictureLoader: NativePlaybackCommentPictureLoader(
                imagePipeline: StubVideoDetailImageLoader(),
                resolveURL: { _, _ in nil }
            ),
            onTextLayoutChange: {},
            onExpand: {},
            onCollapse: {},
            onShowPage: { _ in },
            onRetry: {},
            onShowDialog: onShowDialog,
            onLoadMoreDialog: {},
            onCloseDialog: onCloseDialog,
            onOpenLink: { _ in },
            onOpenPictures: onOpenPictures,
            onOpenAuthorSpace: onOpenAuthorSpace,
            rowActions: nil
        )
        item.view.layoutSubtreeIfNeeded()
    }
}
