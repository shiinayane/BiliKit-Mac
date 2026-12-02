import AppKit
import BiliCommentsUI
import BiliVideoCollectionUI

extension NativeCardPressableView {
    /// 动态卡片的点击判定（`DynamicCardView.hitTest`）是否应把 `view` 交出。
    ///
    /// 交出的是有动作的可点区域（头像、内嵌视频、图片格子、转发框）、可选择的文本视图（列表里正文自己只在链接上接收点按，
    /// 标题不可选择；详情页里两者都可拖选）与底栏操作（含禁用的转发与赞：点它们不应打开动态）。其余点按都落在卡片上，
    /// 打开这条动态。
    static func ownsClicks(_ view: NSView) -> Bool {
        if let pressable = view as? NativeCardPressableView { return pressable.isPressEnabled }
        if let text = view as? NSTextView { return text.isSelectable }
        return view is NativePlaybackCommentFooterAction
    }
}
