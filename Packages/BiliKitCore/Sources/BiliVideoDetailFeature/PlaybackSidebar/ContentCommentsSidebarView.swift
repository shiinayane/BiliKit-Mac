import BiliApplication
import BiliCommentsUI
import BiliModels
import BiliUI
import SwiftUI

/// 播放页以外的内容类页面（动态详情）的侧栏：作者一行加评论，与播放页同一个原生侧栏控制器。
///
/// 只有作者名片与评论两段：没有简介与选集，评论里的时间戳按普通文字显示（没有可跳转的播放器）。评论的赞、踩、回复与
/// 底部输入框和播放页同一套（`sidebarCommentComposer`），写入模型是这一页自己的 `commentWrite`。作者行只显示名字
/// （按大会员配色）与头像，不读名片、不放关注按钮。评论数据归宿主交来的 `commentsModel`，激活哪个评论区由宿主决定；
/// 这里只在它的评论区就是 `commentSubject` 时呈现，否则按还没开始加载显示。用户操作经回调交给 App。
public struct ContentCommentsSidebarView: View {
    let contextID: NativePlaybackSidebarContextID
    /// 作者；`id` 不是正数时（非普通用户的作者）作者行不可点。
    let author: VideoOwner
    /// 作者是不是有效的大会员（宿主从内容里读到的），名字据此配色。
    let authorIsVIP: Bool
    let commentSubject: CommentSubjectIdentity?
    let commentsModel: PlaybackCommentsViewModel
    let commentAssetURLResolver: CommentAssetURLResolver
    let commentImagePipeline: any VideoDetailImageLoading
    let onOpenCommentLink: (CommentLinkTarget) -> Void
    let onOpenCommentPictures: (NativePlaybackCommentPictureGallery) -> Void
    /// 点击作者行、评论作者（头像与昵称）或正文 @ 提及进入空间。
    let onOpenUserSpace: (VideoOwner) -> Void
    /// 被空间层盖住时隐藏原生视图，理由同 `NativePlaybackSidebarView.isObscured`。
    let isObscured: Bool
    /// 侧栏拆除与重新挂上之间保存阅读位置的那一格；宿主为这类页面另持一份，不与播放页共用（只有一格，共用时
    /// 盖在播放页上的这一页挂上就会取走播放页留下的位置）。
    let readingPosition: NativePlaybackSidebarReadingPosition
    /// 这一页的历史项标识；栈顶不是这一页时为 nil。
    let readingPositionPlacement: AnyHashable?
    /// 这一页评论区的写入：评论行上的赞、踩、回复与底部输入框。
    let commentWrite: PlaybackCommentWriteModel

    public init(
        contextID: NativePlaybackSidebarContextID,
        author: VideoOwner,
        authorIsVIP: Bool,
        commentSubject: CommentSubjectIdentity?,
        commentsModel: PlaybackCommentsViewModel,
        commentAssetURLResolver: @escaping CommentAssetURLResolver,
        commentImagePipeline: any VideoDetailImageLoading,
        onOpenCommentLink: @escaping (CommentLinkTarget) -> Void,
        onOpenCommentPictures: @escaping (NativePlaybackCommentPictureGallery) -> Void,
        onOpenUserSpace: @escaping (VideoOwner) -> Void,
        isObscured: Bool,
        readingPosition: NativePlaybackSidebarReadingPosition,
        readingPositionPlacement: AnyHashable?,
        commentWrite: PlaybackCommentWriteModel
    ) {
        self.contextID = contextID
        self.author = author
        self.authorIsVIP = authorIsVIP
        self.commentSubject = commentSubject
        self.commentsModel = commentsModel
        self.commentAssetURLResolver = commentAssetURLResolver
        self.commentImagePipeline = commentImagePipeline
        self.onOpenCommentLink = onOpenCommentLink
        self.onOpenCommentPictures = onOpenCommentPictures
        self.onOpenUserSpace = onOpenUserSpace
        self.isObscured = isObscured
        self.readingPosition = readingPosition
        self.readingPositionPlacement = readingPositionPlacement
        self.commentWrite = commentWrite
    }

    public var body: some View {
        let presentation = presentation
        let openUserSpace = openCommentUserSpace
        NativePlaybackSidebarRepresentable(
            presentation: presentation,
            commentAssetURLResolver: commentAssetURLResolver,
            commentImagePipeline: commentImagePipeline,
            isObscured: isObscured,
            readingPosition: readingPosition,
            readingPositionPlacement: readingPositionPlacement,
            composerClearance: composerClearance,
            actions: NativePlaybackSidebarActions(
                selectPage: { _, _ in },
                retryPages: {},
                selectCommentSort: { commentsModel.selectSort($0) },
                retryComments: { commentsModel.retryRoot() },
                loadNextComments: { commentsModel.loadNextPage() },
                expandReplies: { commentsModel.expandReplies(for: $0) },
                collapseReplies: { commentsModel.collapseReplies(for: $0) },
                showReplyPage: { commentsModel.showReplyPage($1, for: $0) },
                showDialog: { commentsModel.showDialog(of: $1, for: $0) },
                loadMoreDialog: { commentsModel.loadMoreDialog(for: $0) },
                closeDialog: { commentsModel.closeDialog(for: $0) },
                retryReplies: { commentsModel.retryReplies(for: $0) },
                openCommentLink: { [onOpenCommentLink] target in
                    NativePlaybackCommentAuthorSpace.openLink(
                        target,
                        openSpace: openUserSpace,
                        otherwise: onOpenCommentLink
                    )
                },
                openCommentPictures: onOpenCommentPictures,
                openUploaderSpace: author.id > 0
                    ? { [author, onOpenUserSpace] in onOpenUserSpace(author) } : nil,
                openCommentAuthorSpace: openUserSpace
            ).writingComments(with: commentWrite)
        )
        .sidebarCommentComposer(
            commentWrite,
            isShown: presentation.content?.comments.subject != nil
                && commentsModel.acceptsNewComments && !isObscured,
            subject: commentsModel.subject,
            clearance: composerClearance
        )
        .accessibilityAnnouncement(
            presentation.content?.comments.refreshFailureText,
            trigger: presentation.content?.comments.refreshState
        )
        .navigationTitle(VideoDetailFeatureStrings.localized("作者与评论"))
    }

    /// 把评论入口逐帧的高度转给侧栏滚动视图的「返回顶部」，理由同 `NativePlaybackSidebarView` 的那一份。
    @State private var composerClearance = NativePlaybackComposerClearance()

    private var openCommentUserSpace: (CommentAuthor) -> Void {
        { [commentAssetURLResolver, onOpenUserSpace] user in
            guard
                let owner = NativePlaybackCommentAuthorSpace.owner(
                    for: user,
                    resolveAvatar: commentAssetURLResolver
                )
            else { return }
            onOpenUserSpace(owner)
        }
    }

    private var presentation: NativePlaybackSidebarPresentation {
        let isCurrentSubject = commentSubject != nil && commentsModel.subject == commentSubject
        return NativePlaybackSidebarPresentation(
            content: NativePlaybackSidebarContent(
                contextID: contextID,
                uploader: VideoUploaderHeaderContent(
                    owner: author,
                    profileState: .loaded(UploaderProfile(isVIP: authorIsVIP))
                ),
                summary: "",
                summaryLinks: [],
                selection: nil,
                comments: NativePlaybackCommentsPresentation(
                    model: isCurrentSubject ? commentsModel : nil,
                    canWrite: commentWrite.isWritable
                ),
                timestampLimits: nil
            ),
            overlay: .none
        )
    }
}
