import BiliBrowseFeature
import BiliLibraryFeature
import BiliModels
import BiliVideoDetailFeature
import Foundation
import Observation

/// 侧栏的平级来源，也是来源描述（`AppSourceDescriptor`）的 id；case 的声明顺序就是同一侧栏分组内的顺序，
/// 分组之间的顺序由 `AppSourceGroup` 固定。
enum AppTab: Hashable, CaseIterable {
    case search
    case home
    case popular
    /// 动态：关注的人的视频投稿；在顶部无标题的一组里，但只按账户读取，未登录时是登录门槛。
    case dynamic
    case watchLater
    case history
    /// 关注：侧栏「关注」组里「全部关注」与每个分组一行（`AppSidebarSelection.item`），选中的行记在关注会话里。
    case follows
    /// 收藏夹：侧栏「收藏夹」组里每个收藏夹一行（`AppSidebarSelection.item`），选中的收藏夹记在收藏夹模型里。
    case favorites
}

/// 进出页面时页面切换的方向，供视图层选择转场；同类替换、换来源、登出与关窗不转场。
///
/// 移动的总是历史里的页（压一层时是压进来的新栈顶，弹出时是弹出去的旧栈顶），根页从不移动；历史页都铺不透明底色，
/// 所以视图层只按方向选转场（见 ARCHITECTURE「播放页布局」）。
enum AppPageTransition {
    case push
    case pop
}

/// 右侧历史里一页的内容；来源根页不在历史里。
///
/// 播放页与动态详情是内容类页面（侧栏是它的详情），空间页与搜索页是浏览类页面（侧栏是来源导航）。
enum AppDestination: Equatable {
    /// 播放页：选择意图。活视频被新视频取代时，换成带离开时分 P 与秒数的意图，回到这一页时按它重建。
    case playback(PlaybackSelectionIntent)
    /// 整页 UP 主空间：回到这一页时按记下的排序与搜索词重建。
    case uploaderSpace(UploaderSpaceDestination)
    /// 压栈的搜索结果页：回到这一页时按记下的草稿、排序与筛选重建。
    case search(VideoSearchSession.Snapshot)
    /// 动态详情：列表里的那一条（已是全文），回到这一页时按它重建，评论从第一页重新加载。
    case dynamic(DynamicItem)
}

/// 整页空间页这一项记下的内容条件；页面上改排序或搜索时，在模型被另一项占用之前写回这里。
struct UploaderSpaceDestination: Equatable {
    var owner: VideoOwner
    var order: UploaderVideoOrder
    var searchKeyword: String?
    /// 「投稿／动态」；回到这一项时按它重建。
    var content: UploaderSpaceContent = .videos
}

/// 右侧历史里的一项。
///
/// `id` 在压入时分配，窗口内不重复；同类原地替换只改 `destination`、保留 `id`。活视频按 `id` 绑定在某一项上，
/// 不按内容查找：同一个视频可以在历史里出现不止一次。
struct AppHistoryEntry: Identifiable, Equatable {
    let id: UInt64
    var destination: AppDestination
}

/// 协调器驱动播放的入口，由 `WindowComposition` 构造；协调器不拥有播放器。
struct AppPlaybackSession {
    /// 开始或替换活视频。
    let start: (PlaybackSelectionIntent) -> Void
    /// 停止播放器与弹幕。
    let stop: () -> Void
    /// 暂停，让画面停在当前帧随旧页离开；还没有呈现中的画面（仍在加载）时不暂停并返回 false：这时没有画面可留，
    /// 暂停也拦不住随后加载完成的自动起播。
    let pauseKeepingPicture: () -> Bool
    /// 活视频此刻是否在播放（含等待缓冲）；被盖住时据此记下“是不是盖住暂停的”。
    let isPlaying: () -> Bool
    /// 继续播放活视频；回到被盖住、由盖住暂停的视频时调用。
    let resume: () -> Void
    /// 呈现中视频此刻的秒数；没有呈现中的视频时为 nil。
    ///
    /// 被盖住暂停时记下，回来时据此判断用户被盖住期间动过没有。
    let presentedPosition: () -> Double?
    /// 活视频此刻的分 P 与秒数，写成重建用的选择意图；没有呈现中的视频时为 nil。
    let resumePoint: () -> PlaybackSelectionIntent?
    /// 把呈现中的视频写成「刚才看过」的一项（标题、封面等取自视频模型）；呈现的已不是这个 BVID 时为 nil。
    let recentlyWatchedEntry: (PlaybackSelectionIntent) -> RecentlyWatchedVideo?
    /// 画中画是否进行中；被盖住时画中画里的视频继续播放，不暂停。
    let isPictureInPictureActive: () -> Bool
}

/// 活视频被盖住时由我们暂停的记录：暂停时的秒数（拿不到时为 nil）。
private struct CoveredPause {
    let position: Double?
}

/// 协调窗口内的顶层 Tab、右侧历史、播放生命周期副作用与侧栏上下文层。
///
/// 拥有右侧的历史栈（`history`，栈顶决定显示什么，空栈是来源根页）、活视频绑定在哪一项（`liveEntryID`）、每种浏览类
/// 页面那一份活模型属于哪一项（`HistoryPageSlot`）与一次延后的停止；不拥有播放器（经 `AppPlaybackSession`）与转场
/// （经 `transitionPage`）。
/// 压一层、原地替换、盖住与恢复的规则见 docs/ARCHITECTURE.md「动线与侧栏上下文层」。侧栏类别、侧栏宽度、右侧页面与评论
/// 图片预览看栈顶，评论激活看活视频。切换来源、登出与关窗经 `closePlayback()` 清空历史并立即停止。侧栏上下文层（UP 主
/// 空间预览）的打开与关闭入口都在这里，是否打开从预览模型的 `owner` 派生；它自己在返回按钮或账户会话切换时关闭，同样
/// 反映到 `isSidebarContextOpen`。
@MainActor
@Observable
final class AppNavigationCoordinator {
    var selectedTab: AppTab = .home {
        didSet {
            guard selectedTab != oldValue else { return }
            closePlayback()
        }
    }
    /// 右侧历史，栈顶在末尾；空时在来源根页。
    ///
    /// 栈一空就清空「刚才看过」：它只属于这一段历史，不论经哪条路回到来源根页（⌂、一路「返回」、换来源、登出、关窗）
    /// 都一起结束。各个回根页的入口因此不各自清空，新增入口也不会漏。
    private(set) var history: [AppHistoryEntry] = [] {
        didSet {
            if history.isEmpty, !recentlyWatched.isEmpty { recentlyWatched.removeAll() }
            if history.map(\.id) != oldValue.map(\.id) { navigationGeneration &+= 1 }
        }
    }
    /// 导航代次：历史栈的页面组成变化（压一层、返回）与每次清空历史（换来源、侧栏换行、账户变化、关窗，已在根页时也算）
    /// 时递增。
    ///
    /// 延后的导航（`CommentLinkOpener` 解析短链与动态链接）开始时记下、结果回来时比对，不同就丢弃：只看栈顶分不出根页之间
    /// 的切换。原地替换栈顶不递增，它经同一个解析 owner 开始，会先取消在途的那次。
    @ObservationIgnored private(set) var navigationGeneration: UInt64 = 0
    /// 「刚才看过」：这一段历史里离开过的视频（被另一个视频取代，或经「返回」离开），最近离开的在前，按 BVID 去重，
    /// 不含正在播放的这个。
    ///
    /// 只在内存里，生命周期与历史栈相同（见 `history`）。
    private(set) var recentlyWatched: [RecentlyWatchedVideo] = []
    /// 「刚才看过」最多留几项；横排一屏放五六张，留多了只是往后翻不到的旧记录。
    private static let recentlyWatchedLimit = 20
    var topDestination: AppDestination? {
        history.last?.destination
    }
    var canGoBack: Bool {
        !history.isEmpty
    }
    /// 栈顶的播放页；栈顶不是播放页时为 nil。
    var currentPlaybackIntent: PlaybackSelectionIntent? {
        guard case .playback(let intent) = history.last?.destination else { return nil }
        return intent
    }
    var currentPlaybackBVID: String? {
        currentPlaybackIntent?.bvid
    }
    /// 栈顶的动态详情所显示的动态 ID；栈顶不是动态详情时为 nil。
    var currentDynamicDetailID: String? {
        guard case .dynamic(let item) = history.last?.destination else { return nil }
        return item.id.rawValue
    }
    /// 栈顶是不是内容类页面（播放页、动态详情）：侧栏是这一页的详情，宽度按播放态。
    var isContentPageOnTop: Bool {
        currentPlaybackIntent != nil || currentDynamicDetailID != nil
    }
    /// 活视频：此刻载入播放器的视频；它所在的项可能是栈顶，也可能被盖住。
    var livePlaybackBVID: String? {
        liveIntent?.bvid
    }
    /// 侧栏上下文层（UP 主空间预览）的内容模型；每个窗口都有，空间入口与空间链接都在这里打开。
    @ObservationIgnored let uploaderSpace: UploaderSpaceViewModel
    /// 整页空间页的那一份活模型与占用它的空间项。
    @ObservationIgnored private let spacePages: HistoryPageSlot<UploaderSpaceViewModel>
    /// 整页空间页的内容模型。
    var uploaderSpacePage: UploaderSpaceViewModel {
        spacePages.model
    }
    /// 此刻占用整页空间模型的空间项；没有时为 nil。
    ///
    /// 视图按它区分网格保活与滚动位置。
    var liveSpaceEntryID: UInt64? {
        spacePages.liveEntryID
    }
    /// 压栈搜索页的那一份活模型与占用它的搜索项。
    @ObservationIgnored private let searchPages: HistoryPageSlot<SearchPageModel>
    /// 压栈搜索页的内容模型。
    var searchPage: SearchPageModel {
        searchPages.model
    }
    /// 此刻占用压栈搜索模型的搜索项；没有时为 nil。
    ///
    /// 视图按它区分网格保活与滚动位置。
    var liveSearchEntryID: UInt64? {
        searchPages.liveEntryID
    }
    /// 动态详情的那一份活模型与占用它的详情项。
    @ObservationIgnored private let dynamicPages: HistoryPageSlot<DynamicDetailModel>
    /// 动态详情的内容模型。
    var dynamicDetailPage: DynamicDetailModel {
        dynamicPages.model
    }
    /// 此刻占用动态详情模型的详情项；没有时为 nil。
    ///
    /// 视图按它区分网格保活与滚动位置。
    var liveDynamicEntryID: UInt64? {
        dynamicPages.liveEntryID
    }
    /// 上下文层是否打开：底层要隐藏、侧栏要叠上空间列表。
    var isSidebarContextOpen: Bool {
        uploaderSpace.owner != nil
    }

    private var liveIntent: PlaybackSelectionIntent?
    /// 活视频所在的历史项；没有活视频时为 nil。
    @ObservationIgnored private var liveEntryID: UInt64?
    /// 活视频被浏览类页面盖住时由我们暂停的，记下暂停时的秒数；回到它时只恢复这种，用户自己暂停或已播完的保持不动。
    ///
    /// 被盖住期间用户仍能经媒体键、控制中心播放、暂停或拖动（照常播放）；回来时位置与记下的相差超过
    /// `coveredPositionTolerance`，说明用户动过，按用户此刻的状态保持不动。nil 表示没有要恢复的。
    @ObservationIgnored private var pausedByCovering: CoveredPause?
    /// 判断被盖住期间用户动过没有的位置容差（秒）。
    ///
    /// 盖住暂停后周期观察可能再报一次略晚的位置；用户被盖住期间播放或拖动造成的位移远大于这个值。调大会把短暂的播放
    /// 当成没动过，调小会把暂停后迟到的位置当成用户动过。
    private static let coveredPositionTolerance = 0.5
    /// 下一个压入的历史项的 id；只增不减。
    @ObservationIgnored private var nextEntryID: UInt64 = 0
    /// 返回时延后的停止是否还没执行。
    @ObservationIgnored private var hasPendingStop = false
    /// 延后停止的代次：每次发出延后停止与提前完成它时递增；转场结束的回调只在代次未变时停止，否则说明这次停止已被
    /// 提前完成（又进了播放页、换来源、登出或关窗），丢弃回调，不会停掉之后的播放。
    @ObservationIgnored private var pendingStopGeneration: UInt64 = 0
    @ObservationIgnored private let playback: AppPlaybackSession
    @ObservationIgnored private let transitionPage:
        (AppPageTransition, _ change: () -> Void, _ completion: @escaping () -> Void) -> Void
    @ObservationIgnored private let transitionSidebarContext:
        (AppPageTransition, _ change: () -> Void) -> Void

    /// - Parameters:
    ///   - playback: 开始、暂停与停止播放。
    ///   - transitionPage: 进出页面的转场。必须同步调用 `change` 恰好一次，转场结束（或没有转场）后调用 `completion`
    ///     恰好一次；`completion` 可以晚于本次调用。
    ///   - transitionSidebarContext: 侧栏上下文层打开（`.push`）与用户关闭（`.pop`）的转场。必须同步调用 `change` 恰好一次。
    ///   - uploaderSpace: 侧栏上下文层（UP 主空间预览）的模型。上下文层只在内容类页面（播放页、动态详情）上存在，
    ///     换页、或从上下文层以外的入口换视频时关闭它。
    ///   - uploaderSpacePage: 整页空间页的模型。
    ///   - searchPage: 压栈搜索页的模型，与侧栏「搜索」的会话与 Browse 模型分开。
    ///   - dynamicDetailPage: 动态详情的模型，带这一页专用的评论 ViewModel。
    init(
        playback: AppPlaybackSession,
        transitionPage:
            @escaping (
                AppPageTransition, _ change: () -> Void, _ completion: @escaping () -> Void
            ) -> Void,
        transitionSidebarContext: @escaping (AppPageTransition, _ change: () -> Void) -> Void,
        uploaderSpace: UploaderSpaceViewModel,
        uploaderSpacePage: UploaderSpaceViewModel,
        searchPage: SearchPageModel,
        dynamicDetailPage: DynamicDetailModel
    ) {
        self.playback = playback
        self.transitionPage = transitionPage
        self.transitionSidebarContext = transitionSidebarContext
        self.uploaderSpace = uploaderSpace
        spacePages = HistoryPageSlot(
            model: uploaderSpacePage,
            extract: { destination in
                guard case .uploaderSpace(let space) = destination else { return nil }
                return space
            },
            embed: AppDestination.uploaderSpace
        )
        searchPages = HistoryPageSlot(
            model: searchPage,
            extract: { destination in
                guard case .search(let snapshot) = destination else { return nil }
                return snapshot
            },
            embed: AppDestination.search
        )
        dynamicPages = HistoryPageSlot(
            model: dynamicDetailPage,
            extract: { destination in
                guard case .dynamic(let item) = destination else { return nil }
                return item
            },
            embed: AppDestination.dynamic
        )
    }

    /// 在侧栏上下文层打开某位 UP 主的空间（内容类页面侧栏的作者行、评论作者与 @ 提及）。
    func openUploaderSpace(owner: VideoOwner) {
        openSidebarContext { uploaderSpace.open(owner: owner) }
    }

    /// 只有 MID 的入口（评论正文里的空间链接）：先以 UID 作头部打开，名片到达后补上名字与头像。
    func openUploaderSpace(ownerID: Int64) {
        openSidebarContext { uploaderSpace.open(ownerID: ownerID) }
    }

    /// 上下文层已开着时原地换人，不再推一次。
    private func openSidebarContext(_ open: () -> Void) {
        if isSidebarContextOpen {
            open()
        } else {
            transitionSidebarContext(.push, open)
        }
    }

    /// 用户关掉上下文层（预览的返回按钮、⌘[、从上下文层以外换视频）：侧栏把原来的内容推回来。
    ///
    /// 换页的同时关闭（压一层、返回、回首页、换来源、登出、关窗）不走这里：换页转场已经让侧栏淡入淡出，不再叠一次推。
    func dismissSidebarContext() {
        guard isSidebarContextOpen else { return }
        transitionSidebarContext(.pop) { closeSidebarContext() }
    }

    /// 打开某位 UP 主的整页空间页（预览里的「打开完整空间」）：栈顶已是空间页时原地换人，否则压一层；被盖住的活视频
    /// 暂停，还在加载的直接停止。
    ///
    /// 原地换人那一支守住“同类页面不相邻”：空间页「动态」里点转发框里的原作者时走到这里，换成那个人的空间（同一历史项）。
    func openUploaderSpacePage(owner: VideoOwner) {
        closeSidebarContext()
        let destination = UploaderSpaceDestination(owner: owner, order: .newest, searchKeyword: nil)
        if let top = history.last, case .uploaderSpace(let current) = top.destination {
            guard current.owner.id != owner.id else { return }
            replaceTopPage(with: .uploaderSpace(destination))
            return
        }
        pushBrowsePage(.uploaderSpace(destination))
    }

    /// 视频卡片的 UP 主入口（经环境 `openUploaderSpace`，App 壳不认识 `VideoOwner`）：头像由空间页的名片补上。
    func openUploaderSpacePage(memberID: Int64, name: String) {
        openUploaderSpacePage(owner: VideoOwner(id: memberID, name: name))
    }

    /// 压一层搜索结果页，以默认排序与筛选搜索 `keyword`（按搜索规则规范化）；被盖住的活视频暂停，还在加载的直接停止。
    ///
    /// 栈顶已是搜索页时原地换成新的搜索；页内再搜不经过这里，由搜索会话在这一页里原地替换。
    func openSearchPage(keyword: String) {
        closeSidebarContext()
        let destination = AppDestination.search(.submitted(keyword))
        if let top = history.last, case .search = top.destination {
            replaceTopPage(with: destination)
            return
        }
        pushBrowsePage(destination)
    }

    /// 压一层动态详情；栈顶已是动态详情时原地换成这一条（同一条时不动作）。
    ///
    /// 被盖住的活视频暂停，还在加载的直接停止：盖住与恢复的规则与浏览类页面相同；它是内容类页面，只是侧栏换成这条动态的
    /// 作者与评论。
    func openDynamicDetail(_ item: DynamicItem) {
        closeSidebarContext()
        if let top = history.last, case .dynamic(let current) = top.destination {
            guard current.id != item.id else { return }
            replaceTopPage(with: .dynamic(item))
            return
        }
        pushBrowsePage(.dynamic(item))
    }

    /// 栈顶浏览类页面的模型被认证会话切换关掉时（会话切换通常会清空历史，这里兜底），按栈顶那一项重新打开。
    func restoreTopPageIfClosed() {
        guard let top = history.last, pageSlotNeedsShowing(top) else { return }
        showPage(top.destination, entryID: top.id)
    }

    /// 栈顶不是播放页时压一层播放页；栈顶是播放页时只替换它的媒体 identity。
    func openPlayback(_ bvid: String) {
        openPlayback(PlaybackSelectionIntent(bvid: bvid))
    }

    /// 来源列表与相关推荐打开视频：`firstPageCIDHint` 是列表给的第一个分 P 的 CID，只用来与详情并行请求播放清单。
    func openPlayback(_ bvid: String, firstPageCIDHint: Int64?) {
        openPlayback(PlaybackSelectionIntent(bvid: bvid, firstPageCIDHint: firstPageCIDHint))
    }

    /// 播放页侧栏的选分 P、选集：在当前视频里换分 P，或换到合集里的另一集；离开侧栏上下文层。
    func openPlayback(_ bvid: String, preferredCID: Int64?) {
        openPlayback(PlaybackSelectionIntent(bvid: bvid, preferredCID: preferredCID))
    }

    /// 播完后的自动连播与列表循环：与侧栏选分 P、选集同一意图，但不是用户从别处换视频，侧栏上下文层保留。
    ///
    /// 只在栈顶就是活视频那一项时生效：下一集要先解析，解析回来之前用户已经离开（返回中、被盖住或回到根页）时，
    /// 不把用户拉回播放页，也不在看不见的地方换片起播。
    func continuePlayback(_ bvid: String, preferredCID: Int64?) {
        guard let top = history.last, top.id == liveEntryID else { return }
        openPlayback(
            PlaybackSelectionIntent(bvid: bvid, preferredCID: preferredCID),
            preservesSidebarContext: true
        )
    }

    /// 从侧栏上下文层（UP 主空间）里选择视频：用户仍在逛这个空间，上下文层保留。
    func openPlaybackFromSidebarContext(_ bvid: String) {
        openPlayback(PlaybackSelectionIntent(bvid: bvid), preservesSidebarContext: true)
    }

    /// 来源页、相关推荐、选集、评论链接等入口换视频：用户已离开上下文层，关闭它退回详情。
    ///
    /// 按“从哪里打开”判断，不比较新视频的 UP 主：联合投稿的 UP 主字段可能是另一位。
    /// 重新点击正在播放的视频同样算离开上下文层。
    func openPlayback(_ intent: PlaybackSelectionIntent) {
        openPlayback(intent, preservesSidebarContext: false)
    }

    private func openPlayback(
        _ intent: PlaybackSelectionIntent,
        preservesSidebarContext: Bool
    ) {
        guard !intent.bvid.isEmpty else { return }
        if !preservesSidebarContext {
            dismissSidebarContext()
        }
        if let top = history.last, case .playback(let current) = top.destination {
            guard current != intent else { return }
            rememberRecentlyWatched(replacingWith: intent.bvid)
            rememberResumePoint(excluding: top.id)
            history[history.count - 1].destination = .playback(intent)
            makeLive(intent, entryID: top.id)
            return
        }
        // 返回的转场还没结束就又进了播放页：先完成上一次停止，与立即停止后再开始一样，不让旧视频的停止晚到。
        completePendingStop()
        capturePages()
        if let live = liveIntent, live.bvid == intent.bvid {
            // 被盖住的就是这个视频（空间页或搜索页里又点了它）：活视频改绑到新压的这一项，不重新起播；意图明确指向另一个分 P
            // 时按换分 P 处理（视频模型在已有分 P 里切换）。
            let switchesPage =
                intent.preferredCID != nil && intent.preferredCID != live.preferredCID
            let entry = AppHistoryEntry(
                id: takeEntryID(),
                destination: .playback(switchesPage ? intent : live)
            )
            pushPage(entry)
            if switchesPage {
                makeLive(intent, entryID: entry.id)
            } else {
                liveEntryID = entry.id
                resumeIfPausedByCovering()
            }
            return
        }
        rememberRecentlyWatched(replacingWith: intent.bvid)
        rememberResumePoint(excluding: nil)
        let entry = AppHistoryEntry(id: takeEntryID(), destination: .playback(intent))
        pushPage(entry)
        makeLive(intent, entryID: entry.id)
    }

    func retryPlayback() {
        guard let intent = currentPlaybackIntent else { return }
        playback.start(intent)
    }

    /// 工具栏「返回」：弹出栈顶一页，按新的栈顶恢复；在根页时不动作，所以连点只停止一次。
    ///
    /// - 回到播放页：是被盖住的活视频就接着它（只恢复盖住暂停的）；不是就按这一项记下的意图重建。
    /// - 离开活视频所在的播放页、回到浏览类页面（空间页、搜索页）或动态详情：下面最近的播放项是同一个视频时按被盖住处理，活视频改绑过去；否则先暂停、
    ///   转场结束后再停止（停止播放会立即清空画面，放在换页的同一次提交里时，旧页面带着黑掉的视频区离开）。
    /// - 回到根页：同上，先暂停、转场后停止；还没有画面可留时照样转场，但立即停止。
    func goBack() {
        guard let top = history.last else { return }
        let newTop = history.dropLast().last
        let change = {
            self.history.removeLast()
            self.closeSidebarContext()
        }
        switch newTop?.destination {
        case .playback(let intent)?:
            completePendingStop()
            popPage(change)
            closeUnusedPages()
            guard let newTop else { return }
            if newTop.id == liveEntryID {
                resumeIfPausedByCovering()
            } else {
                stopLivePlayback()
                makeLive(intent, entryID: newTop.id)
            }
        case let destination?:
            // 浏览类页面（整页空间页、搜索页）与动态详情。
            guard let newTop else { return }
            if top.id == liveEntryID, let lower = nearestPlaybackEntry(below: newTop.id),
                case .playback(let lowerIntent) = lower.destination,
                lowerIntent.bvid == liveIntent?.bvid
            {
                if let liveIntent {
                    history[historyIndex(of: lower.id)].destination = .playback(liveIntent)
                }
                liveEntryID = lower.id
                popPage(change)
                coverLivePlayback()
            } else if top.id == liveEntryID {
                popStoppingLivePlayback(returningToRoot: false, change)
            } else {
                popPage(change)
            }
            closeUnusedPages()
            if pageSlotNeedsShowing(newTop) {
                showPage(destination, entryID: newTop.id)
            }
        case nil:
            if top.id == liveEntryID {
                popStoppingLivePlayback(returningToRoot: true, change)
            } else {
                popPage(change)
                stopLivePlayback()
            }
            closeUnusedPages()
        }
    }

    /// 「前往 › 返回」（⌘[）：侧栏的 UP 主空间预览开着时先关预览（与预览自己的返回按钮一样），否则同工具栏「返回」。
    func navigateBack() {
        if isSidebarContextOpen {
            dismissSidebarContext()
        } else {
            goBack()
        }
    }

    /// 「前往 › 返回」此刻能否动作。
    var canNavigateBack: Bool {
        isSidebarContextOpen || canGoBack
    }

    /// 工具栏 ⌂：清空历史回到来源根页并停止播放。
    ///
    /// 栈顶就是活视频时先暂停、转场后停止（旧页面带着画面离开）；栈顶是浏览类页面时没有画面可留，立即停止。
    func goHome() {
        guard let top = history.last else { return }
        let change = {
            self.history.removeAll()
            self.closeSidebarContext()
        }
        if top.id == liveEntryID {
            popStoppingLivePlayback(returningToRoot: true, change)
        } else {
            popPage(change)
            stopLivePlayback()
        }
        closeUnusedPages()
    }

    /// 侧栏选了另一个来源或同一来源里的另一行（另一个收藏夹）：清空历史并停止播放，回到那个来源的根页。
    ///
    /// 换来源本来由 `selectedTab` 的变化收口；同一来源里换行不改 `selectedTab`，由侧栏的选择入口显式调用。
    func closeForSidebarSelection() {
        closePlayback()
    }

    /// 画中画「还原」：弹掉盖在活视频播放页上面的层，回到它；返回是否能还原（没有活视频时不能）。
    ///
    /// 画中画里的视频一直在播放，回到播放页时不再继续或暂停。
    func restoreLivePlaybackPage() -> Bool {
        guard let liveEntryID, let index = history.firstIndex(where: { $0.id == liveEntryID })
        else {
            return false
        }
        pausedByCovering = nil
        guard index < history.count - 1 else { return true }
        popPage {
            history.removeSubrange((index + 1)...)
            closeSidebarContext()
        }
        closeUnusedPages()
        return true
    }

    /// 画中画结束、但不是「还原」（用户点了关闭）：活视频被盖住时已没有可见的播放器，按被盖住处理（在播放的暂停，
    /// 还在加载的停止）；在播放页上时不动作。
    func pictureInPictureDidStopWithoutRestore() {
        guard liveEntryID != nil, history.last?.id != liveEntryID else { return }
        coverLivePlayback()
    }

    /// 登出只关闭当前播放，不改变来源 Tab。
    func closePlaybackForAuthenticationChange() {
        closePlayback()
    }

    /// 关闭当前播放，并恢复一个新窗口应有的来源。
    func resetForWindowClosure() {
        closePlayback()
        selectedTab = .home
    }

    /// 清空历史并立即停止活视频。
    private func closePlayback() {
        navigationGeneration &+= 1
        completePendingStop()
        guard !history.isEmpty || liveIntent != nil else { return }
        history.removeAll()
        closeSidebarContext()
        closeUnusedPages()
        stopLivePlayback()
    }

    private func makeLive(_ intent: PlaybackSelectionIntent, entryID: UInt64) {
        liveIntent = intent
        liveEntryID = entryID
        pausedByCovering = nil
        playback.start(intent)
    }

    private func clearLive() {
        liveIntent = nil
        liveEntryID = nil
        pausedByCovering = nil
    }

    /// 立即停止活视频；没有活视频时不动作。
    private func stopLivePlayback() {
        guard liveIntent != nil else { return }
        clearLive()
        playback.stop()
    }

    /// 活视频所在的播放页被异类页面盖住：画中画中的继续播放；在播放的暂停并记下；还在加载（没有画面、暂停拦不住随后的
    /// 自动起播）的直接停止，它那一项保留原来的意图，回来时重新加载。
    private func coverLivePlayback() {
        guard liveIntent != nil else { return }
        guard !playback.isPictureInPictureActive() else {
            pausedByCovering = nil
            return
        }
        let wasPlaying = playback.isPlaying()
        guard playback.pauseKeepingPicture() else {
            stopLivePlayback()
            return
        }
        pausedByCovering = wasPlaying ? CoveredPause(position: playback.presentedPosition()) : nil
    }

    private func resumeIfPausedByCovering() {
        guard let pause = pausedByCovering else { return }
        pausedByCovering = nil
        if let paused = pause.position, let current = playback.presentedPosition(),
            abs(current - paused) > Self.coveredPositionTolerance
        {
            return
        }
        playback.resume()
    }

    /// 活视频要被 `newBVID` 取代，或经「返回」离开（`newBVID` 为 nil）时记进「刚才看过」。
    ///
    /// 换的是另一个视频时把活视频此刻的位置记在最前，新视频自己移出列表；必须在清掉活视频之前调用。
    private func rememberRecentlyWatched(replacingWith newBVID: String?) {
        if let newBVID { recentlyWatched.removeAll { $0.id == newBVID } }
        guard let live = liveIntent, live.bvid != newBVID else { return }
        // 还没开始播放就切走时没有播放位置，按离开的分 P 从头记；详情也还没到时记不了，跳过。
        let point =
            playback.resumePoint().flatMap { $0.bvid == live.bvid ? $0 : nil }
            ?? PlaybackSelectionIntent(bvid: live.bvid, preferredCID: live.preferredCID)
        guard let entry = playback.recentlyWatchedEntry(point) else { return }
        recentlyWatched.removeAll { $0.id == entry.id }
        recentlyWatched.insert(entry, at: 0)
        if recentlyWatched.count > Self.recentlyWatchedLimit {
            recentlyWatched.removeLast(recentlyWatched.count - Self.recentlyWatchedLimit)
        }
    }

    /// 活视频要被新视频取代：把它此刻的分 P 与秒数写回历史里同一视频最近的播放项（`excluding` 是正被原地替换的那一项），
    /// 回去时从这里重建。
    private func rememberResumePoint(excluding excludedID: UInt64?) {
        guard let live = liveIntent, let point = playback.resumePoint(), point.bvid == live.bvid
        else { return }
        guard
            let index = history.lastIndex(where: { entry in
                guard entry.id != excludedID, case .playback(let intent) = entry.destination else {
                    return false
                }
                return intent.bvid == live.bvid
            })
        else { return }
        history[index].destination = .playback(point)
    }

    private func nearestPlaybackEntry(below entryID: UInt64) -> AppHistoryEntry? {
        let index = historyIndex(of: entryID)
        return history[..<index].last { entry in
            if case .playback = entry.destination { return true }
            return false
        }
    }

    private func historyIndex(of entryID: UInt64) -> Int {
        history.firstIndex { $0.id == entryID } ?? history.count
    }

    /// 压一层播放页以外的页面（浏览类页面与动态详情）：被盖住的活视频暂停，还在加载的直接停止。
    private func pushBrowsePage(_ destination: AppDestination) {
        completePendingStop()
        coverLivePlayback()
        let entry = AppHistoryEntry(id: takeEntryID(), destination: destination)
        pushPage(entry)
        showPage(destination, entryID: entry.id)
    }

    /// 栈顶已是同类的非播放页时原地换内容：保留这一项的 id，不转场。
    private func replaceTopPage(with destination: AppDestination) {
        guard let top = history.last else { return }
        history[history.count - 1].destination = destination
        showPage(destination, entryID: top.id)
    }

    /// 让这种页面的模型显示这一项；播放页不由这里显示。
    private func showPage(_ destination: AppDestination, entryID: UInt64) {
        apply(spacePages.show(destination, entryID: entryID, history: history))
        apply(searchPages.show(destination, entryID: entryID, history: history))
        apply(dynamicPages.show(destination, entryID: entryID, history: history))
    }

    /// 回到这一项时它所属那种页面的模型要不要重建；播放页为 false。
    private func pageSlotNeedsShowing(_ entry: AppHistoryEntry) -> Bool {
        let destination = entry.destination
        if spacePages.owns(destination) { return spacePages.needsShowing(entryID: entry.id) }
        if searchPages.owns(destination) { return searchPages.needsShowing(entryID: entry.id) }
        if dynamicPages.owns(destination) { return dynamicPages.needsShowing(entryID: entry.id) }
        return false
    }

    /// 被盖住之前，把各种页面模型此刻的条件写回占用它们的那一项。
    private func capturePages() {
        apply(spacePages.capture(from: history))
        apply(searchPages.capture(from: history))
        apply(dynamicPages.capture(from: history))
    }

    /// 关闭占用者已不在历史里的页面模型。
    private func closeUnusedPages() {
        spacePages.closeIfUnused(history: history)
        searchPages.closeIfUnused(history: history)
        dynamicPages.closeIfUnused(history: history)
    }

    private func apply(_ update: HistoryDestinationUpdate?) {
        guard let update else { return }
        history[update.index].destination = update.destination
    }

    private func takeEntryID() -> UInt64 {
        nextEntryID &+= 1
        return nextEntryID
    }

    /// 离开活视频所在的页面：有画面可留时先暂停，转场结束后再停止；没有时转场照常、立即停止。
    ///
    /// `returningToRoot` 为 true 时历史随这次换页清空。
    private func popStoppingLivePlayback(returningToRoot: Bool, _ change: () -> Void) {
        guard liveIntent != nil else {
            popPage(change)
            return
        }
        // 经「返回」离开的视频历史里已经没有它那一项，只剩「刚才看过」能回去。回到来源根页时不记：「刚才看过」随历史
        // 一起清空，记了也立即作废；而这次修改会让即将移除的播放页在换页前按新列表重算一遍横排，平白拖慢换页。
        if !returningToRoot { rememberRecentlyWatched(replacingWith: nil) }
        clearLive()
        guard playback.pauseKeepingPicture() else {
            popPage(change)
            playback.stop()
            return
        }
        hasPendingStop = true
        pendingStopGeneration &+= 1
        let generation = pendingStopGeneration
        popPage(change) { [weak self] in
            guard let self, self.hasPendingStop, self.pendingStopGeneration == generation else {
                return
            }
            self.hasPendingStop = false
            self.playback.stop()
        }
    }

    /// 压一层的转场：移动的是压进来的这一页。
    private func pushPage(_ entry: AppHistoryEntry) {
        transitionPage(.push, { history.append(entry) }, {})
    }

    /// 弹出的转场：`change` 弹掉栈顶，转场结束（或没有转场）后调用 `completion`。
    private func popPage(_ change: () -> Void, completion: @escaping () -> Void = {}) {
        transitionPage(.pop, change, completion)
    }

    /// 提前完成返回时延后的停止；没有延后的停止时不动作。
    private func completePendingStop() {
        guard hasPendingStop else { return }
        hasPendingStop = false
        pendingStopGeneration &+= 1
        playback.stop()
    }

    private func closeSidebarContext() {
        uploaderSpace.close()
    }
}
