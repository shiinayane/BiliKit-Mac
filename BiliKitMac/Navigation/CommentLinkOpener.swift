import BiliLibraryFeature
import BiliModels
import BiliVideoDetailFeature
import Foundation

/// 执行评论与简介正文链接的路由（`CommentLinkRoute`，由 Composition 的 `CommentLinkRouting` 翻译）：视频（含分 P）
/// 在应用内播放，时间戳在当前视频里跳转（带分 P 序号时跳到那个分 P），空间链接在侧栏空间层打开，搜索词压一层搜索
/// 结果页，动态打开详情页（没有详情页的在浏览器中打开），其余交给系统浏览器。
///
/// 只持有窗口级依赖的引用，不拥有状态：导航与上下文层归 `AppNavigationCoordinator`，链接起播能否原地跳转由
/// `VideoViewModel` 判断，短链与动态链接的在途解析归窗口级 `CommentLinkResolution`（换视频与关窗时取消）。
/// `seekPlayback` 只在播放器 item 仍属该视频时跳转；`openURL` 是系统的 `OpenURLAction`，只在用户点击后调用，
/// 见 SECURITY-MODEL §4。
@MainActor
struct CommentLinkOpener {
    let navigationCoordinator: AppNavigationCoordinator
    let videoModel: VideoViewModel
    let linkResolution: CommentLinkResolution
    let seekPlayback: @MainActor (_ bvid: String, _ seconds: Int) -> Void
    let openURL: @MainActor (URL) -> Void

    /// 按路由执行一次点击。
    ///
    /// 空间链接在侧栏空间层打开。短链与动态链接先由窗口级 owner 解析，解析出的路由再走这里一次，
    /// 解析不出时打开原短链或动态的网页地址；解析期间用户离开了点击时所在的页面（导航代次变了：压一层、返回、换来源或
    /// 账户，从根页点的也算）时什么都不做，免得把用户从新页面带走。时间戳与指向正在播放分 P 的 `t=` 直接跳转，不经过导航去重，
    /// 同一个时间点可以反复点。带分 P 序号的时间戳与官方网页评论区一样跳到当前视频的那个分 P：
    /// 按同视频的分 P 链接处理，正是正在播的分 P 时原地跳转，否则切到那个分 P 并从该秒数起播。
    /// 没有播放时时间戳什么都不做。
    func open(_ route: CommentLinkRoute?) {
        switch route {
        case .playback(let intent):
            openPlayback(intent)
        case .seek(let seconds, let page):
            guard let bvid = navigationCoordinator.currentPlaybackBVID else { break }
            if let page {
                openPlayback(
                    PlaybackSelectionIntent(
                        bvid: bvid,
                        preferredPageNumber: page,
                        preferredStartSeconds: seconds
                    )
                )
            } else {
                seekPlayback(bvid, seconds)
            }
        case .space(let memberID):
            navigationCoordinator.openUploaderSpace(ownerID: memberID)
        case .search(let keyword):
            navigationCoordinator.openSearchPage(keyword: keyword)
        case .dynamicDetail(let item):
            if item.opensDetailPage {
                navigationCoordinator.openDynamicDetail(item)
            } else if let url = item.id.webPageURL {
                openURL(url)
            }
        case .web(let url):
            openURL(url)
        case .resolving(let resolve, let webFallback):
            let origin = navigationCoordinator.navigationGeneration
            linkResolution.start(resolve) { resolved in
                guard navigationCoordinator.navigationGeneration == origin else { return }
                open(resolved ?? webFallback.map(CommentLinkRoute.web))
            }
        case nil:
            break
        }
    }

    private func openPlayback(_ intent: PlaybackSelectionIntent) {
        if let seconds = videoModel.inPlaceStartSeconds(
            for: intent,
            currentPlaybackBVID: navigationCoordinator.currentPlaybackBVID
        ) {
            seekPlayback(intent.bvid, seconds)
        } else {
            navigationCoordinator.openPlayback(intent)
        }
    }
}
