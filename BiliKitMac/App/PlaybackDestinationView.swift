import BiliVideoDetailFeature
import SwiftUI

/// 播放页的横排开合偏好由进程持有，本视图将它绑定给 Feature；视频状态由各播放模型持有。
struct PlaybackDestinationView: View {
    @Bindable var shelfVisibility: PlaybackShelfVisibilityStore

    let layout: PlaybackWindowLayout
    let exitFocus: () -> Void

    private var shelfExpanded: Binding<Bool> {
        Binding(
            get: { layout.showsShelf(preferred: shelfVisibility.isExpanded) },
            set: { expands in
                if layout.isFocused { exitFocus() }
                if shelfVisibility.isExpanded != expands { shelfVisibility.isExpanded = expands }
            }
        )
    }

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
            isShelfExpanded: shelfExpanded,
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

/// 播放页在侧栏列把专注、横排与侧栏开关放在同一组，开合状态由窗口持有。
///
/// 横排命令由窗口读取，与「显示」菜单共用；侧栏按钮交给系统分栏处理。
struct PlaybackLayoutControls: ToolbarContent {
    let isFocused: Bool
    let sidebarHidden: Bool
    let shelf: PlaybackShelfCommand?
    let toggleFocus: () -> Void
    let toggleSidebar: () -> Void

    var body: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarSpacer(.flexible, placement: .primaryAction)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            let title: LocalizedStringKey = isFocused ? "退出专注模式" : "进入专注模式"
            Button(action: toggleFocus) {
                Label(
                    title,
                    systemImage: isFocused
                        ? "arrow.down.right.and.arrow.up.left"
                        : "arrow.up.left.and.arrow.down.right"
                )
            }
            .help(Text(title))
            // 详情加载或切换期间命令暂时为空，保留按钮以免整组移位。
            let shelfTitle = Text(playbackShelf: shelf)
            Button {
                shelf?.perform()
            } label: {
                Label {
                    shelfTitle
                } icon: {
                    Image(systemName: "inset.filled.bottomthird.rectangle")
                }
            }
            .help(shelfTitle)
            .disabled(shelf == nil)
            let sidebarTitle: LocalizedStringKey = sidebarHidden ? "显示侧栏" : "隐藏侧栏"
            Button(action: toggleSidebar) {
                Label(sidebarTitle, systemImage: "sidebar.left")
            }
            .help(Text(sidebarTitle))
        }
    }
}
