import AppKit
import BiliApplication
import BiliCommentsUI
import BiliModels
import BiliVideoCollectionUI

/// 播放页侧栏的 `NSCollectionView` 协调器：拥有 diffable 数据源、行高缓存、评论分页与滚动状态。
///
/// 窗口级图片管线与评论资源 resolver 由宿主注入，管线的关闭不归这里；评论数据、排序与分页请求归
/// `PlaybackCommentsViewModel`，这里只把呈现落到集合视图并在近尾时调用 `loadNextComments`。职责按文件拆开：
/// 单元格（`+Items`）、快照与行高（`+Snapshot`）、视口与锚点（`+Viewport`）、遮挡与焦点（`+Focus`）、
/// 评论近尾分页（`+Pagination`）。
///
/// 只在主线程使用（`@MainActor`）。`tearDown` 由 `NativePlaybackSidebarView` 在视图拆除时调用一次：先把阅读位置
/// 写进宿主给的 `NativePlaybackSidebarReadingPosition`，再递增快照代次并取消精测与分页 Task，再交出焦点、移除
/// observer、释放可见项资源，最后丢掉数据源与 document view；
/// 之后的 `update` 与回调都直接返回。用 AppKit 的理由见 ARCHITECTURE「原生 AppKit 集合视图」。
@MainActor
final class NativePlaybackSidebarController: NSObject, NSCollectionViewDelegate {
    /// 新增或更新的评论先准备约一屏，限制分页和展开时额外取图的范围。
    private static let initialThreads = 8
    /// 随滚动向下准备约半屏，避免为还没浏览的整页下载图片。
    private static let upcomingThreads = 4

    let rootView = NativePlaybackSidebarRootView()
    let collectionView = NSCollectionView()
    let layout = NativePlaybackSidebarLayout()
    /// 行高缓存：只在主线程使用；换视频不清空（身份已不同），拆除时清空。
    let heightCache = CostBoundedLRUCache<NativePlaybackSidebarHeightCacheKey, CGFloat>(
        limits: .sidebarRowHeights
    )
    let imagePipeline: any VideoDetailImageLoading
    private let commentAssetURLResolver: CommentAssetURLResolver
    lazy var commentTextRenderer = NativePlaybackCommentTextRenderer(
        imagePipeline: imagePipeline,
        resolveURL: commentAssetURLResolver
    )
    lazy var commentAvatarLoader = NativePlaybackCommentAvatarLoader(
        imagePipeline: imagePipeline,
        resolveURL: commentAssetURLResolver
    )
    lazy var commentPictureLoader = NativePlaybackCommentPictureLoader(
        imagePipeline: imagePipeline,
        resolveURL: commentAssetURLResolver
    )
    private(set) var dataSource:
        NSCollectionViewDiffableDataSource<
            NativePlaybackSidebarSectionID,
            NativePlaybackSidebarItemID
        >?
    private(set) var presentation = NativePlaybackSidebarPresentation(
        content: nil,
        overlay: .unavailable(
            title: VideoDetailFeatureStrings.localized("没有播放上下文"),
            message: VideoDetailFeatureStrings.localized("返回来源页并重新选择视频。")
        )
    )
    private(set) var actions = NativePlaybackSidebarActions(
        selectPage: { _, _ in },
        retryPages: {},
        selectCommentSort: { _ in },
        retryComments: {},
        loadNextComments: {},
        expandReplies: { _ in },
        collapseReplies: { _ in },
        showReplyPage: { _, _ in },
        showDialog: { _, _ in },
        loadMoreDialog: { _ in },
        closeDialog: { _ in },
        retryReplies: { _ in },
        openCommentLink: { _ in },
        openCommentPictures: { _ in }
    )
    var itemIDs: [NativePlaybackSidebarItemID] = []
    private(set) var commentThreadsByItemID:
        [NativePlaybackSidebarItemID: NativePlaybackCommentThreadPresentation] = [:]
    /// 评论正文重新排版的次数：表情或链接图标加载失败、改回原文时递增（成功到达只在固定尺寸的附件里换图，
    /// 行高不变）；并入行高缓存的 revision，让这一行重新测量。
    var commentRenderRevisions: [NativePlaybackSidebarItemID: UInt64] = [:]
    /// 简介是否展开：侧栏自己的界面状态，不进 ViewModel；换视频时复位。
    private(set) var summaryExpanded = false
    /// 上次按它重新布局的视口宽度；变化不足 0.5pt 的尺寸通知忽略，避免重复失效布局。
    var measuredViewportWidth: CGFloat = 0
    /// 快照的代次与在途数（含义见 `NativePlaybackSidebarSnapshotTracker`）。
    let snapshots = NativePlaybackSidebarSnapshotTracker()
    /// 分批精测行高；本控制器拥有，`cancelRefinement` 与 `tearDown` 取消。
    let refinement = NativeMeasuredColumnRefinementScheduler()
    /// 评论分页判断；快照更新、条目原地变化与 `tearDown` 时取消。
    let pagination = NativePlaybackSidebarPaginationScheduler()
    /// 评论近尾分页的布防状态：同一尾部只请求一次，离开阈值后才重新布防（阈值比一页评论矮，见
    /// `NearEndPagination.TailChangeInsideThreshold.requiresExit`）。
    var commentsPagination = NearEndPagination<NativePlaybackCommentsPaginationIdentity>(
        tailChangeInsideThreshold: .requiresExit
    )
    private(set) var isLiveScrolling = false
    /// 换视频（回到顶部）与换排序（跳到评论区）的视口意图：快照应用完成后才执行，回到顶部优先。
    var pendingResetToTop = false
    var pendingScrollToComments = false
    /// 楼中楼翻页、进出对话或收起时记下的定位意图，见 `prepareThreadAlignment`。
    ///
    /// 每次快照应用完成时执行，这一楼不再加载后清掉；回到顶部与跳到评论区优先并清掉它，用户开始拖动滚动时作废。
    var pendingThreadAlignment: NativePlaybackSidebarThreadAlignment?
    /// 拆除时把阅读位置写进这里，挂上时从这里取出；由 representable 在挂上时设置（见 `attachReadingPosition`）。
    var readingPosition: NativePlaybackSidebarReadingPosition?
    /// 宿主给的当前播放项标识；栈顶的播放项原地换成另一项时随 `updateNSView` 更新。
    var readingPositionPlacement: AnyHashable?
    /// 挂上时取出、还没恢复的阅读位置。
    ///
    /// 第一份内容是同一 BVID 时代替“换视频回到顶部”，否则丢弃。快照应用完、视口有了宽度才恢复：挂上时 SwiftUI 先给
    /// 内容、后给尺寸，没有尺寸时滚动会被夹到 0。恢复后、条目已不在时（回到顶部）或用户开始拖动滚动时清掉。
    var pendingReadingPosition: NativePlaybackSidebarReadingPosition.Saved?
    /// 滚动与实时滚动的通知观察；`tearDown` 时移除。
    private var observers = NativeVideoNotificationObservers()
    private(set) var isTornDown = false

    init(
        commentAssetURLResolver: @escaping CommentAssetURLResolver,
        imagePipeline: any VideoDetailImageLoading
    ) {
        self.commentAssetURLResolver = commentAssetURLResolver
        self.imagePipeline = imagePipeline
        super.init()
        configureCollectionView()
        rootView.scrollView.topButton.target = self
        rootView.scrollView.topButton.action = #selector(scrollToTopFromButton)
        rootView.scrollView.contentView.postsBoundsChangedNotifications = true
        observers.observeScrolling(of: rootView.scrollView) { [weak self] in
            self?.viewportDidScroll()
        }
        observers.observe(
            NSScrollView.willStartLiveScrollNotification,
            object: rootView.scrollView
        ) { [weak self] in
            self?.isLiveScrolling = true
            self?.pendingThreadAlignment = nil
            self?.pendingReadingPosition = nil
            self?.commentsPagination.releaseBackpressure()
            self?.scheduleNextCommentsPageIfNeeded()
        }
        observers.observe(
            NSScrollView.didEndLiveScrollNotification,
            object: rootView.scrollView
        ) { [weak self] in
            self?.isLiveScrolling = false
        }
        rootView.viewportSizeDidChange = { [weak self] size in
            self?.viewportSizeDidChange(size)
        }
        rootView.scrollView.onContentInsetsChange = { [weak self] oldInsets, newInsets in
            guard let self, !self.isTornDown else { return }
            self.rootView.scrollView.preserveLogicalVerticalOffset(from: oldInsets, to: newInsets)
        }
    }

    func update(
        presentation: NativePlaybackSidebarPresentation,
        actions: NativePlaybackSidebarActions
    ) {
        guard !isTornDown else { return }
        self.actions = actions
        let previousPresentation = self.presentation
        let previousContextID = previousPresentation.content?.contextID
        let nextContextID = presentation.content?.contextID
        var changesIdentity = NativePlaybackSidebarIdentityPolicy.resetsToTop(
            previous: previousContextID,
            next: nextContextID
        )
        if let pending = pendingReadingPosition, let nextContextID {
            if pending.contextID != nextContextID {
                pendingReadingPosition = nil
            } else {
                // 重新挂上同一份内容：按留下的阅读位置恢复（快照完成、有了尺寸后执行），不回到顶部。挂上后到给出尺寸前
                // SwiftUI 还会用同一内容再 update 几次，这期间要一直保留。
                changesIdentity = false
            }
        }
        let previousComments = previousPresentation.content?.comments
        let nextComments = presentation.content?.comments
        // 换排序与原地刷新成功都是同一评论区整体换上新的第一页，翻页从头算。只有换排序把视口带回评论区标题：
        // 刷新是点着屏幕上的标题条发起的，标题条本来就在视野里，不再移动视口。
        let changesCommentSort =
            previousComments?.subject == nextComments?.subject
            && previousComments?.sort != nextComments?.sort
        let replacesCommentRoots =
            changesCommentSort
            || (previousComments?.subject == nextComments?.subject
                && previousComments?.refreshGeneration != nextComments?.refreshGeneration)
        let preservesCommentPaginationPosition =
            NativePlaybackCommentsAnchorPolicy.preservesRelativePosition(
                previous: previousPresentation.content?.comments,
                next: presentation.content?.comments
            )
        if changesIdentity {
            summaryExpanded = false
            commentsPagination.reset()
        }
        if replacesCommentRoots {
            commentsPagination.reset()
        }
        let changedItemIDs = presentation.changedItemIDs(
            comparedTo: previousPresentation
        )
        let resetsPrefetch =
            changesIdentity || replacesCommentRoots
            || previousComments?.subject != nextComments?.subject
        if resetsPrefetch { commentTextRenderer.cancelEmotePrefetches() }
        self.presentation = presentation
        updateCommentThreads(
            nextComments?.threads ?? [],
            prepareFirstPage: resetsPrefetch || previousPresentation.overlay.blocksContent
        )
        commentTextRenderer.timestampLimits =
            presentation.content?.timestampLimits
        commentTextRenderer.retainFailureScopes(
            Set(commentThreadsByItemID.values.map(\.textScope))
        )
        commentRenderRevisions = commentRenderRevisions.filter {
            commentThreadsByItemID[$0.key] != nil
        }
        updateOverlay()
        applySnapshot(
            resetToTop: changesIdentity,
            scrollToComments: changesCommentSort,
            preservesCommentPaginationPosition: preservesCommentPaginationPosition,
            changedItemIDs: changedItemIDs
        )
    }

    // 构建条目索引时一并启动预取，让图片请求和快照排版重叠。只变赞踩数时正文无需重新准备。
    private func updateCommentThreads(
        _ threads: [NativePlaybackCommentThreadPresentation],
        prepareFirstPage: Bool
    ) {
        var remaining = presentation.overlay.blocksContent ? 0 : Self.initialThreads
        var next: [NativePlaybackSidebarItemID: NativePlaybackCommentThreadPresentation] = [:]
        next.reserveCapacity(threads.count)
        for row in threads {
            let id = NativePlaybackSidebarItemID.commentThread(
                subject: row.subject,
                rootID: row.thread.id
            )
            next[id] = row
            guard remaining > 0,
                prepareFirstPage || commentThreadsByItemID[id]?.revision != row.revision
            else { continue }
            commentTextRenderer.prefetchEmotes(row)
            remaining -= 1
        }
        commentThreadsByItemID = next
    }

    func tearDown() {
        guard !isTornDown else { return }
        // 先于一切清理：要用数据源与布局把视野换成锚点。
        saveReadingPosition()
        isTornDown = true
        snapshots.invalidate()
        cancelRefinement()
        pagination.cancel()
        commentsPagination.reset()
        isLiveScrolling = false
        pendingResetToTop = false
        pendingScrollToComments = false
        pendingThreadAlignment = nil
        releaseCollectionFirstResponder()
        rootView.viewportSizeDidChange = nil
        rootView.scrollView.onContentInsetsChange = nil
        observers.removeAll()
        for item in collectionView.visibleItems() {
            (item as? NativePlaybackSidebarUploaderItem)?.releaseOffscreenResources()
            (item as? NativePlaybackCommentThreadItem)?.releaseOffscreenResources()
        }
        dataSource = nil
        itemIDs.removeAll()
        commentThreadsByItemID.removeAll(keepingCapacity: false)
        commentRenderRevisions.removeAll(keepingCapacity: false)
        commentTextRenderer.cancelEmotePrefetches()
        commentTextRenderer.removeAllFailures()
        heightCache.removeAll()
        collectionView.delegate = nil
        rootView.scrollView.documentView = nil
    }

    private func configureCollectionView() {
        layout.heightProvider = { [weak self] entry, width in
            self?.cachedHeight(for: entry.itemID, width: width) ?? 1
        }
        collectionView.collectionViewLayout = layout
        collectionView.delegate = self
        collectionView.isSelectable = false
        collectionView.backgroundColors = [.clear]
        collectionView.register(
            NativePlaybackSidebarUploaderItem.self,
            forItemWithIdentifier: NativePlaybackSidebarUploaderItem.reuseIdentifier
        )
        collectionView.register(
            NativePlaybackSidebarSummaryItem.self,
            forItemWithIdentifier: NativePlaybackSidebarSummaryItem.reuseIdentifier
        )
        collectionView.register(
            NativePlaybackSidebarSelectionItem.self,
            forItemWithIdentifier: NativePlaybackSidebarSelectionItem.reuseIdentifier
        )
        collectionView.register(
            NativePlaybackCommentsHeaderItem.self,
            forItemWithIdentifier: NativePlaybackCommentsHeaderItem.reuseIdentifier
        )
        collectionView.register(
            NativePlaybackCommentsStateItem.self,
            forItemWithIdentifier: NativePlaybackCommentsStateItem.reuseIdentifier
        )
        collectionView.register(
            NativePlaybackCommentThreadItem.self,
            forItemWithIdentifier: NativePlaybackCommentThreadItem.reuseIdentifier
        )
        collectionView.register(
            NativePlaybackCommentsFooterItem.self,
            forItemWithIdentifier: NativePlaybackCommentsFooterItem.reuseIdentifier
        )
        dataSource = NSCollectionViewDiffableDataSource(
            collectionView: collectionView
        ) { [weak self] collectionView, indexPath, itemID in
            self?.makeItem(
                collectionView: collectionView,
                indexPath: indexPath,
                itemID: itemID
            )
        }
        rootView.scrollView.documentView = collectionView
    }

    func toggleSummary() {
        guard let contextID = presentation.content?.contextID else { return }
        mutateItem(.summary(context: contextID)) {
            summaryExpanded.toggle()
        }
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        didEndDisplaying item: NSCollectionViewItem,
        forRepresentedObjectAt indexPath: IndexPath
    ) {
        guard collectionView.indexPath(for: item) == nil else { return }
        (item as? NativePlaybackSidebarUploaderItem)?.releaseOffscreenResources()
        (item as? NativePlaybackCommentThreadItem)?.releaseOffscreenResources()
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        willDisplay item: NSCollectionViewItem,
        forRepresentedObjectAt indexPath: IndexPath
    ) {
        guard !isTornDown, let itemID = dataSource?.itemIdentifier(for: indexPath) else { return }
        if case .commentsFooter = itemID {
            scheduleNextCommentsPageIfNeeded()
        } else if case .commentThread = itemID, !presentation.overlay.blocksContent {
            for offset in 1...Self.upcomingThreads {
                let next = IndexPath(item: indexPath.item + offset, section: indexPath.section)
                guard next.item < collectionView.numberOfItems(inSection: indexPath.section),
                    let id = dataSource?.itemIdentifier(for: next),
                    let row = commentThreadsByItemID[id]
                else { break }
                commentTextRenderer.prefetchEmotes(row)
            }
        }
    }
}
