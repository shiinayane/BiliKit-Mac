import BiliCommentsUI
import BiliLibraryFeature
import BiliVideoDetailFeature

/// 评论图片预览属于哪一页，以及从当前页点开图片：预览只挂在窗口此刻显示的那一页上，页面变了由窗口外壳按 `owner` 的变化
/// 关闭（`NativeCommentImagePreviewPresenter.ownerDidChange`）。
///
/// 播放页是正在播放的视频，动态详情是这条动态，整页空间页的动态页签是这个人的空间，动态来源的根页是动态卡片，其余页面
/// 没有。点开图片都经 `open`：按此刻的页面取预览的归属，没有归属的页面不打开。只是从协调器与空间动态读出的值，不持有状态。
@MainActor
struct CommentImagePreviewRouting {
    let navigationCoordinator: AppNavigationCoordinator
    let spaceDynamics: DynamicSpaceFeed
    let presenter: NativeCommentImagePreviewPresenter

    var owner: NativeCommentImagePreviewOwner? {
        if let bvid = navigationCoordinator.currentPlaybackBVID {
            return .video(bvid: bvid)
        }
        if let id = navigationCoordinator.currentDynamicDetailID {
            return .dynamicDetail(id: id)
        }
        if case .uploaderSpace = navigationCoordinator.history.last?.destination {
            guard navigationCoordinator.uploaderSpacePage.content == .dynamics,
                let memberID = spaceDynamics.memberID
            else { return nil }
            return .spaceDynamics(memberID: memberID)
        }
        guard navigationCoordinator.selectedTab == .dynamic, navigationCoordinator.history.isEmpty
        else { return nil }
        return .dynamicFeed
    }

    /// 从当前页点开的图片（评论、动态卡片与详情）；当前页没有预览归属时不打开。
    func open(_ gallery: NativePlaybackCommentPictureGallery) {
        guard let owner,
            let request = NativeCommentImagePreviewRequest(owner: owner, gallery: gallery)
        else { return }
        presenter.present(request)
    }
}
