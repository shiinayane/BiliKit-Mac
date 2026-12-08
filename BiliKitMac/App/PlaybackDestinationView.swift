import BiliVideoDetailFeature
import SwiftUI

/// 播放页的横排开合偏好由进程持有，本视图将它绑定给 Feature；视频状态由各播放模型持有。
struct PlaybackDestinationView: View {
    @Bindable var shelfVisibility: PlaybackShelfVisibilityStore

    let model: VideoViewModel
    let danmakuModel: DanmakuControlsViewModel
    let chapterModel: VideoChapterModel
    let onlineViewerModel: VideoOnlineViewerModel
    let danmakuComposer: DanmakuComposerModel
    let engagementModel: VideoEngagementModel
    let playerContent: AnyView
    let imagePipeline: NativeVideoImagePipeline
    let onRetry: () -> Void
    let onSelectRelatedVideo: (String, Int64?) -> Void
    let onSelectPlayback: (String, Int64?) -> Void
    /// 在本视图的 body 里读，让「刚才看过」的变化只刷新播放页（见 ARCHITECTURE「播放页」对 detail 观察的要求）。
    let recentlyWatched: () -> [RecentlyWatchedVideo]
    let onSelectRecentlyWatched: (PlaybackSelectionIntent) -> Void
    let onSeek: @MainActor (String, Int) -> Void

    var body: some View {
        VideoPlaybackView(
            model: model,
            isShelfExpanded: $shelfVisibility.isExpanded,
            danmakuModel: danmakuModel,
            chapterModel: chapterModel,
            onlineViewerModel: onlineViewerModel,
            danmakuComposer: danmakuComposer,
            engagementModel: engagementModel,
            onRetry: onRetry,
            onSelectRelatedVideo: onSelectRelatedVideo,
            onSelectPlayback: onSelectPlayback,
            recentlyWatched: recentlyWatched(),
            onSelectRecentlyWatched: onSelectRecentlyWatched,
            relatedImageLoader: imagePipeline,
            onSeek: onSeek
        ) {
            playerContent
        }
        .historyPageBackground()
        .navigationTitle("播放")
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
    }
}
