import BiliCommentsUI
import BiliModels
import SwiftUI

extension NativePlaybackSidebarActions {
    /// 接上评论写入：评论行上的赞、踩与「回复」交给 `write`；nil 时评论行不提供写入。
    ///
    /// 播放页与内容类页面（动态详情）的侧栏共用这一份接线，两处只是写入模型不同。
    @MainActor
    func writingComments(with write: PlaybackCommentWriteModel?) -> Self {
        var actions = self
        actions.reactToComment = write.map { write in { write.toggle($1, on: $0) } }
        actions.replyToComment = write.map { write in { write.beginReply(to: $0) } }
        return actions
    }
}

extension View {
    /// 侧栏底部的评论入口：`isShown` 时浮出输入框并让侧栏让位（`clearance`），评论区对象 `subject` 变化或侧栏重新挂上时
    /// 交给写入模型核对草稿属于哪个评论区（`PlaybackCommentWriteModel.subjectDidChange`）。
    ///
    /// 挂上时也要核对（`initial`）：动态详情的侧栏离开时整块拆除，下一次挂上时评论区可能已换成另一条，只靠变化回调
    /// 会把上一条的草稿留给这一条。
    func sidebarCommentComposer(
        _ write: PlaybackCommentWriteModel?,
        isShown: Bool,
        subject: CommentSubjectIdentity?,
        clearance: NativePlaybackComposerClearance
    ) -> some View {
        overlay(alignment: .bottom) {
            if let write, isShown {
                PlaybackCommentComposerView(
                    model: write,
                    onVisibleHeightChange: { [clearance] in clearance.visibleHeightDidChange($0) },
                    onLayoutHeightChange: { [clearance] in clearance.layoutHeightDidChange($0) }
                )
                .onDisappear { [clearance] in clearance.composerDidDisappear() }
            }
        }
        .onChange(of: subject, initial: true) { write?.subjectDidChange() }
    }
}
