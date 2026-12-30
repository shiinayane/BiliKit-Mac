import SwiftUI

/// 播放详情向所在窗口的侧栏工具栏和「显示」菜单提供同一份横排开合命令；动画由详情管理。
public struct PlaybackShelfCommand {
    public let title: String
    /// 窗口切换专注模式且横排可见性即将反转时调用；调用方须在同一轮更新绑定，不写开合偏好。
    public let prepareToggle: @MainActor () -> Void
    public let perform: @MainActor () -> Void
}

extension FocusedValues {
    /// `VideoDetailView` 按场景交出命令，播放器或评论列表的 AppKit 第一响应者也能使用菜单。
    @Entry public var playbackShelfCommand: PlaybackShelfCommand?
}
