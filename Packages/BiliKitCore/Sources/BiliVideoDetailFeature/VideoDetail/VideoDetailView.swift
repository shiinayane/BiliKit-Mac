import BiliApplication
import BiliModels
import BiliUI
import BiliVideoCollectionUI
import Foundation
import SwiftUI

/// 已有详情时的播放页主区：播放器、可收起的下方横排（`PlaybackShelf`），以及工具栏上的互动和弹幕操作。
///
/// 主区持有横排动画的状态，开合偏好经绑定交给 App 保存，播放和横排分页分别交给播放器和 `PlaybackShelf`。
/// macOS 26 起相邻的工具栏项会并进同一块玻璃，用固定宽度的 `ToolbarSpacer` 分开按钮组。
struct VideoDetailView<PlayerContent: View>: View {
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var isShelfExpanded: Bool
    @State private var shelfTransition: ShelfTransition?

    /// 横排先保持原来的布局，再由挂载或绑定变化启动过渡，避免窗口刷新时跳到最终位置。
    private enum ShelfTransition: Equatable {
        case mounting
        /// 暂时保留完整高度，等绑定变更后收起，见 ARCHITECTURE「播放页布局」。
        case preparingCollapse
        /// 每次动画分配新标识，只有对应的完成回调可以回到偏好驱动的稳态。
        case animating(expands: Bool, id: UUID)
    }

    private var isShelfLayoutExpanded: Bool {
        switch shelfTransition {
        case .mounting: false
        case .preparingCollapse: true
        case .animating(let expands, _): expands
        case nil: isShelfExpanded
        }
    }

    let context: VideoContext
    /// 充电专属或试看提示；取决于播放清单，开播前为 nil，副标题这时不带这一项。
    let accessNotice: PlaybackAccessNotice?
    let danmakuModel: DanmakuControlsViewModel
    let danmakuComposer: DanmakuComposerModel?
    let engagementModel: VideoEngagementModel
    let relatedVideoState: RelatedVideoState
    let onSelectRelatedVideo: (String) -> Void
    let onRetryRelatedVideos: () -> Void
    /// 选集投影；视频不属于合集时为 nil，横排没有「合集」分页。
    let collectionShelf: PlaybackSelectionProjection?
    /// 正在呈现的分 P 的分段章节；没有章节时为 nil，横排没有「章节」分页。
    let chapterShelf: ChapterShelfInput?
    /// 正在呈现的分 P 的「正在看」人数文本（`VideoOnlineViewerModel`）；没有时副标题不带这一项。
    let onlineViewerText: String?
    let recentlyWatched: [RecentlyWatchedVideo]
    let isReplacingVideo: Bool
    let onSelectRecentlyWatched: (PlaybackSelectionIntent) -> Void
    let onSelectCollectionEpisode: (VideoCollectionEpisodeIdentity) -> Void
    let relatedImageLoader: any NativeVideoImageLoading
    /// 旧详情不可操作时挡住播放器的点击。
    ///
    /// 只挂在播放器上：挂在整页上时 SwiftUI 会给 AppKit 横排临时套一层不传递安全区的
    /// 容器，横排的前缘边距在换视频途中归零又恢复，卡片左右跳一下；横排自己按 `isEnabled` 拦截点击、悬停与菜单。
    let blocksPlayerHitTesting: Bool
    let playerContent: () -> PlayerContent

    var body: some View {
        PlaybackDetailLayout(isShelfExpanded: isShelfLayoutExpanded) {
            player
        } related: {
            PlaybackShelf(
                showsContent: shelfTransition != nil || isShelfExpanded,
                onContentAppear: animateMountedShelf,
                collection: collectionShelf,
                chapters: chapterShelf,
                recentlyWatched: recentlyWatched,
                isReplacingVideo: isReplacingVideo,
                relatedState: shelfState,
                relatedContentIdentity: context.detail.bvid,
                onSelectRelated: onSelectRelatedVideo,
                onRetryRelated: onRetryRelatedVideos,
                onSelectRecent: onSelectRecentlyWatched,
                onSelectEpisode: onSelectCollectionEpisode,
                imageLoader: relatedImageLoader
            )
        }
        .onChange(of: isShelfExpanded) { _, expands in
            synchronizeShelfTransition(expands: expands)
        }
        .onChange(of: reduceMotion) { _, reducesMotion in
            if reducesMotion { shelfTransition = nil }
        }
        .focusedSceneValue(
            \.playbackShelfCommand,
            blocksPlayerHitTesting
                ? nil
                : PlaybackShelfCommand(
                    title: shelfToggleTitle,
                    prepareToggle: prepareShelfToggle,
                    perform: toggleShelf
                )
        )
        .navigationTitle(context.detail.title)
        .navigationSubtitle(toolbarSubtitle)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                VideoEngagementControls(model: engagementModel)
            }
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            if let danmakuComposer {
                ToolbarItem(placement: .primaryAction) {
                    DanmakuPostButton(composer: danmakuComposer)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                DanmakuControlsView(model: danmakuModel)
            }
        }
    }

    private var shelfToggleTitle: String {
        isShelfExpanded
            ? VideoDetailFeatureStrings.localized("收起播放横排", locale: locale)
            : VideoDetailFeatureStrings.localized("展开播放横排", locale: locale)
    }

    private func toggleShelf() {
        prepareShelfToggle()
        isShelfExpanded.toggle()
    }

    private func prepareShelfToggle() {
        let expands = !isShelfExpanded
        if shelfTransition != nil {
            synchronizeShelfTransition(expands: expands)
        } else if !reduceMotion {
            if expands {
                // 横排先在底边外挂载，再由它的 onAppear 启动布局动画。
                shelfTransition = .mounting
            } else {
                shelfTransition = .preparingCollapse
            }
        }
    }

    private func synchronizeShelfTransition(expands: Bool) {
        // 其他窗口写入偏好时，本窗口没有准备中的过渡，直接跟随绑定。
        switch shelfTransition {
        case .preparingCollapse:
            if expands || reduceMotion {
                shelfTransition = nil
            } else {
                animateShelf(expands: false)
            }
        case .mounting where !expands:
            shelfTransition = nil
        case .animating(let target, _) where target != expands:
            if reduceMotion {
                shelfTransition = nil
            } else {
                animateShelf(expands: expands)
            }
        default:
            break
        }
    }

    private func animateMountedShelf() {
        guard shelfTransition == .mounting, isShelfExpanded, !reduceMotion else { return }
        animateShelf(expands: true)
    }

    private func animateShelf(expands: Bool) {
        let next = ShelfTransition.animating(expands: expands, id: UUID())
        var transaction = Transaction(
            animation: .easeInOut(duration: PlaybackPageLayout.shelfToggleDuration)
        )
        transaction[PlaybackShelfToggleTransaction.self] = true
        transaction.addAnimationCompletion(criteria: .removed) {
            guard shelfTransition == next else { return }
            shelfTransition = nil
        }
        withTransaction(transaction) { shelfTransition = next }
    }

    private var shelfState: RelatedVideoShelfState {
        switch relatedVideoState {
        case .idle, .loading:
            .loading
        case .loaded(let bvid, let videos) where bvid == context.detail.bvid:
            .loaded(
                videos.map { RelatedVideoCardPresentation(video: $0) }
            )
        case .empty(let bvid) where bvid == context.detail.bvid:
            .empty
        case .failed(let bvid, _) where bvid == context.detail.bvid:
            .failure
        case .loaded, .empty, .failed:
            .loading
        }
    }

    /// 工具栏副标题：播放 · 弹幕 · 发布时间，有访问限制时接上充电／试看提示，最后是「正在看」人数。
    ///
    /// 「正在看」排在最后：它比详情晚到、之后还会刷新，放在别的项前面会在出现与变化时把后面各项推来推去；读不到时这一项
    /// 不出现。
    private var toolbarSubtitle: String {
        let statistics = context.detail.statistics
        return [
            VideoMetadataFormatting.viewCountText(statistics.viewCount),
            VideoMetadataFormatting.danmakuCountText(statistics.danmakuCount),
            VideoMetadataFormatting.fullPublishedDate(context.detail.publishedAt),
            accessNoticeText,
            onlineViewerText.map {
                String(
                    format: VideoDetailFeatureStrings.localized("%@ 人正在看", locale: locale),
                    locale: locale,
                    $0
                )
            }
        ].compactMap { $0 }.joined(separator: " · ")
    }

    private var accessNoticeText: String? {
        switch accessNotice {
        case .none:
            return nil
        case .upowerExclusive:
            return VideoDetailFeatureStrings.localized("充电专属", locale: locale)
        case .upowerPreview(let previewDurationSeconds, let fullDurationSeconds):
            let preview = VideoDurationFormatting.string(seconds: previewDurationSeconds)
            let full = VideoDurationFormatting.string(seconds: fullDurationSeconds)
            let durationNotice = String(
                format: VideoDetailFeatureStrings.localized(
                    "可试看至 %@ / 完整视频 %@",
                    locale: locale
                ),
                locale: locale,
                preview,
                full
            )
            return [
                VideoDetailFeatureStrings.localized("充电专属", locale: locale),
                durationNotice
            ].joined(separator: " · ")
        }
    }

    private var player: some View {
        playerContent()
            .background(.black)
            .allowsHitTesting(!blocksPlayerHitTesting)
    }
}
