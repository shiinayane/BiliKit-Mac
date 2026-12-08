import SwiftUI

/// 播放详情交给 App「显示」菜单的开合命令；文字与动作来自当前窗口的工具栏，偏好与动画由播放页处理。
public struct PlaybackShelfCommand {
    public let title: String
    public let perform: @MainActor () -> Void
}

extension FocusedValues {
    /// `VideoDetailView` 按场景交出命令，播放器或评论列表的 AppKit 第一响应者也能使用菜单。
    @Entry public var playbackShelfCommand: PlaybackShelfCommand?
}
