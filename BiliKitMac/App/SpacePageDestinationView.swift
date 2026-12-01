import BiliApplication
import BiliLibraryFeature
import BiliModels
import BiliVideoCollectionUI
import BiliVideoDetailFeature
import SwiftUI

/// 整页空间页：VideoDetail 的 `UploaderSpacePageView`（投稿与「投稿／动态」页签），动态页签是 Library 的
/// `DynamicSpaceListView`，两者的头部都是 VideoDetail 的 `UploaderSpacePageHeaderView`。
///
/// 两个 Feature 互不 import，所以在 App 拼：头部以 `AnyView` 交给 Library 的列表，列表以 `AnyView` 交给空间页。空间动态的
/// 列表归 `DynamicFeedSession.space`（窗口一份），这里在 UP 主变化时让它换人；关闭与账户变化时的清空由窗口外壳负责。
/// 独立成 View 结构体，在自己的 `body` 里读模型，换人只刷新这一页。
struct SpacePageDestinationView: View {
    let page: UploaderSpaceViewModel
    let imagePipeline: NativeVideoImagePipeline
    let videosGridHost: NativeVideoGridHostContext
    let dynamicsGridHost: NativeVideoGridHostContext
    let follow: VideoUploaderFollowContent?
    let onToggleFollow: @MainActor () -> Void
    let onUnfollow: @MainActor () -> Void
    let dynamicSession: DynamicFeedSession
    let accountState: AccountPresentationState
    let onSelectVideo: (String) -> Void
    let onOpenSpace: DynamicFeedView.OpenSpace
    let onOpenLink: DynamicFeedView.OpenLink
    let onOpenPictures: DynamicFeedView.OpenPictures
    let onOpenDetail: DynamicFeedView.OpenDetail
    let onSetLiked: DynamicFeedView.SetLiked
    let onPresentAuthentication: () -> Void

    var body: some View {
        UploaderSpacePageView(
            model: page,
            imagePipeline: imagePipeline,
            gridHost: videosGridHost,
            follow: follow,
            onToggleFollow: onToggleFollow,
            onUnfollow: onUnfollow,
            onSelect: onSelectVideo,
            dynamics: AnyView(
                DynamicSpaceListView(
                    session: dynamicSession,
                    accountState: accountState,
                    header: AnyView(
                        UploaderSpacePageHeaderView(
                            model: page,
                            imagePipeline: imagePipeline,
                            follow: follow,
                            onToggleFollow: onToggleFollow,
                            onUnfollow: onUnfollow
                        )
                    ),
                    headerHeight: UploaderSpacePageHeaderView.height,
                    gridHost: dynamicsGridHost,
                    onSelectVideo: onSelectVideo,
                    onOpenSpace: onOpenSpace,
                    onOpenLink: onOpenLink,
                    onOpenPictures: onOpenPictures,
                    onOpenDetail: onOpenDetail,
                    onSetLiked: onSetLiked,
                    onPresentAuthentication: onPresentAuthentication
                )
            )
        )
        .historyPageBackground()
        .onChange(of: page.owner?.id, initial: true) { _, memberID in
            if let memberID { dynamicSession.space.show(memberID: memberID) }
        }
    }
}
