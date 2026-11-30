import AppKit
import BiliApplication
import BiliModels
import BiliUI
import BiliVideoCollectionUI
import Foundation
import Testing

@testable import BiliVideoDetailFeature

/// 评论分页、上方内容变化、改变宽度与侧栏拆除后重新挂上同一播放项时保持阅读位置：高度先估后分批精测，换视频回到顶部，
/// 近尾分页不被短内容误判。
@Suite(.serialized, .timeLimit(.minutes(1)))
struct PlaybackSidebarScrollAnchorTests: PlaybackSidebarFixtures {
    @Test
    @MainActor
    func commentPaginationPreservesRowAnchorAtAndAboveTheOldBottom() async throws {
        let sidebar = HostedPlaybackSidebar()
        let controller = sidebar.controller
        defer { sidebar.tearDown() }
        let subject = CommentSubjectIdentity.video(aid: 700_001)
        // 呈现是值，先全部构造：构造要等 ViewModel 加载，中途让出主线程会让侧栏的精测 Task 先跑、改变测量基准。
        let initial = await commentsPresentation(
            subject: subject,
            threads: (1...60).map {
                commentThread(id: Int64($0), message: "第 \($0) 条评论")
            }
        )
        let appended = await commentsPresentation(
            subject: subject,
            threads: (1...70).map {
                commentThread(id: Int64($0), message: "第 \($0) 条评论")
            }
        )
        let loadingAtBottom = await commentsPresentation(
            subject: subject,
            threads: (1...70).map {
                commentThread(id: Int64($0), message: "第 \($0) 条评论")
            },
            isLoadingNextPage: true
        )
        let appendedAtBottom = await commentsPresentation(
            subject: subject,
            threads: (1...80).map {
                commentThread(id: Int64($0), message: "第 \($0) 条评论")
            }
        )
        controller.update(
            presentation: presentation(bvid: "BVAnchor", comments: initial),
            actions: actions
        )
        let collectionView = try #require(
            controller.rootView.scrollView.documentView as? NSCollectionView
        )
        let collectionLayout = try #require(collectionView.collectionViewLayout)
        let sidebarLayout = try #require(
            collectionLayout as? NativePlaybackSidebarLayout
        )
        #expect(
            await waitUntil(timeout: .seconds(5)) {
                collectionView.numberOfItems(inSection: 3) == 62
                    && collectionLayout.collectionViewContentSize.height > 600
                    && sidebarLayout.pendingRefinementIndexes.isEmpty
            }
        )
        let anchorPath = IndexPath(item: 31, section: 3)
        let initialAnchor = try #require(
            collectionLayout.layoutAttributesForItem(at: anchorPath)
        )
        controller.scroll(to: initialAnchor.frame.minY - 24)
        let relativeY =
            initialAnchor.frame.minY
            - controller.rootView.scrollView.documentVisibleRect.minY

        controller.update(
            presentation: presentation(bvid: "BVAnchor", comments: appended),
            actions: actions
        )
        #expect(
            await waitUntil(timeout: .seconds(5)) {
                guard
                    collectionView.numberOfItems(inSection: 3) == 72,
                    sidebarLayout.pendingRefinementIndexes.isEmpty,
                    let preservedAnchor = collectionLayout.layoutAttributesForItem(
                        at: anchorPath
                    )
                else { return false }
                return abs(
                    preservedAnchor.frame.minY
                        - controller.rootView.scrollView.documentVisibleRect.minY
                        - relativeY
                ) <= 1
            }
        )

        let previousHeight = collectionLayout.collectionViewContentSize.height
        controller.scroll(to: previousHeight)
        let previousMaximumY = max(
            0,
            previousHeight
                - controller.rootView.scrollView.documentVisibleRect.height
        )
        #expect(
            abs(
                controller.rootView.scrollView.documentVisibleRect.minY
                    - previousMaximumY
            ) <= 2
        )
        collectionView.layoutSubtreeIfNeeded()
        let bottomAnchorPath = try #require(
            collectionView.indexPathsForVisibleItems()
                .filter { $0.section == 3 && (1...70).contains($0.item) }
                .min { lhs, rhs in
                    let lhsY =
                        collectionLayout.layoutAttributesForItem(at: lhs)?
                        .frame.minY ?? .greatestFiniteMagnitude
                    let rhsY =
                        collectionLayout.layoutAttributesForItem(at: rhs)?
                        .frame.minY ?? .greatestFiniteMagnitude
                    return lhsY < rhsY
                }
        )
        let bottomAnchor = try #require(
            collectionLayout.layoutAttributesForItem(at: bottomAnchorPath)
        )
        let bottomRelativeY =
            bottomAnchor.frame.minY
            - controller.rootView.scrollView.documentVisibleRect.minY

        controller.update(
            presentation: presentation(
                bvid: "BVAnchor",
                comments: loadingAtBottom
            ),
            actions: actions
        )
        #expect(
            await waitUntil(timeout: .seconds(5)) {
                guard
                    collectionView.numberOfItems(inSection: 3) == 72,
                    let preservedAnchor = collectionLayout.layoutAttributesForItem(
                        at: bottomAnchorPath
                    )
                else { return false }
                return abs(
                    preservedAnchor.frame.minY
                        - controller.rootView.scrollView.documentVisibleRect.minY
                        - bottomRelativeY
                ) <= 1
            }
        )

        controller.update(
            presentation: presentation(
                bvid: "BVAnchor",
                comments: appendedAtBottom
            ),
            actions: actions
        )
        #expect(
            await waitUntil(timeout: .seconds(5)) {
                guard
                    collectionView.numberOfItems(inSection: 3) == 82,
                    sidebarLayout.pendingRefinementIndexes.isEmpty,
                    let preservedAnchor = collectionLayout.layoutAttributesForItem(
                        at: bottomAnchorPath
                    )
                else {
                    return false
                }
                let maximumY = max(
                    0,
                    collectionLayout.collectionViewContentSize.height
                        - controller.rootView.scrollView.documentVisibleRect.height
                )
                return abs(
                    preservedAnchor.frame.minY
                        - controller.rootView.scrollView.documentVisibleRect.minY
                        - bottomRelativeY
                ) <= 1
                    && maximumY
                        - controller.rootView.scrollView.documentVisibleRect.minY
                        > 40
            }
        )
        let appendedFooter = try #require(
            collectionLayout.layoutAttributesForItem(
                at: IndexPath(item: 81, section: 3)
            )
        )
        #expect(
            !appendedFooter.frame.intersects(
                controller.rootView.scrollView.documentVisibleRect
            )
        )
    }

    @Test
    @MainActor
    func continuousResizeRefinesRowsWithViewsAtOnceAndTheRestAfterWidthSettles() async throws {
        let sidebar = HostedPlaybackSidebar()
        let controller = sidebar.controller
        let window = sidebar.window
        defer { sidebar.tearDown() }
        let comments = await commentsPresentation(
            subject: .video(aid: 700_001),
            threads: (1...60).map { commentThread(id: Int64($0), message: "第 \($0) 条评论") }
        )
        controller.update(
            presentation: presentation(bvid: "BVResizeRefinement", comments: comments),
            actions: actions
        )
        let layout = controller.layout
        #expect(
            await waitUntil(timeout: .seconds(5)) {
                layout.collectionViewContentSize.height > 600
                    && layout.pendingRefinementIndexes.isEmpty
            }
        )

        // 停在列表中段：视野上方也有已建出视图的行，它们按估算高度排时内容会画进视野。
        controller.scroll(to: layout.collectionViewContentSize.height / 2)

        for width in [520.0, 600.0, 680.0] {
            // 屏幕上的窗口会为视野上下各多建一段条目视图（responsive scrolling 的预备区），离屏测试窗口不会；
            // 这里显式扩大预备区，模拟上方有已建出视图、却在视野外的行。
            let visibleRect = controller.rootView.scrollView.documentVisibleRect
            controller.collectionView.prepareContent(in: visibleRect.insetBy(dx: 0, dy: -400))
            let resizedAt = ContinuousClock.now
            window.setContentSize(NSSize(width: width, height: 600))
            window.contentView?.layoutSubtreeIfNeeded()
            // 待精测集合按条目顺序编号，与全部属性的顺序一致。
            let allAttributes = layout.layoutAttributesForElements(
                in: NSRect(x: 0, y: 0, width: 10_000, height: 1_000_000)
            )
            let rowsWithViews = Set(controller.collectionView.indexPathsForVisibleItems())
            let pendingWithViews = layout.pendingRefinementIndexes.filter {
                allAttributes[$0].indexPath.map(rowsWithViews.contains) ?? false
            }
            #expect(pendingWithViews.isEmpty, "width \(width)")
            let pendingCount = layout.pendingRefinementIndexes.count
            #expect(pendingCount > 0, "width \(width)")
            // 宽度还在变：几轮 main actor 之后视野外的行仍未精测，没有每次变化都白测一批。
            // 契约只在稳定延迟之内成立：机器卡顿超过延迟时分批精测本就该开始，这一轮不判。
            for _ in 0..<5 { await Task.yield() }
            if resizedAt.duration(to: .now) < NativePlaybackSidebarLayout.refinementSettleDelay {
                #expect(layout.pendingRefinementIndexes.count == pendingCount, "width \(width)")
            }
        }
        #expect(
            await waitUntil(timeout: .seconds(5)) { layout.pendingRefinementIndexes.isEmpty }
        )
    }

    @Test
    @MainActor
    func aboveAnchorMutationAndContinuousResizeKeepTheSameCommentPosition() async throws {
        let sidebar = HostedPlaybackSidebar()
        let controller = sidebar.controller
        let window = sidebar.window
        defer { sidebar.tearDown() }
        let subject = CommentSubjectIdentity.video(aid: 700_001)
        let initialThreads = (1...60).map {
            commentThread(id: Int64($0), message: "第 \($0) 条评论")
        }
        var mutatedThreads = initialThreads
        mutatedThreads[0] = commentThread(
            id: 1,
            message: String(repeating: "位于锚点上方的长评论正文", count: 20)
        )
        // 呈现是值，先全部构造：构造要等 ViewModel 加载，中途让出主线程会让侧栏的精测 Task 先跑、改变测量基准。
        let initialComments = await commentsPresentation(subject: subject, threads: initialThreads)
        let mutatedComments = await commentsPresentation(subject: subject, threads: mutatedThreads)
        controller.update(
            presentation: presentation(bvid: "BVResizeAnchor", comments: initialComments),
            actions: actions
        )
        let collectionView = try #require(
            controller.rootView.scrollView.documentView as? NSCollectionView
        )
        let collectionLayout = try #require(collectionView.collectionViewLayout)
        let sidebarLayout = try #require(
            collectionLayout as? NativePlaybackSidebarLayout
        )
        #expect(
            await waitUntil(timeout: .seconds(5)) {
                collectionView.numberOfItems(inSection: 3) == 62
                    && collectionLayout.collectionViewContentSize.height > 600
                    && sidebarLayout.pendingRefinementIndexes.isEmpty
            }
        )
        let anchorPath = IndexPath(item: 31, section: 3)
        let anchor = try #require(
            collectionLayout.layoutAttributesForItem(at: anchorPath)
        )
        controller.scroll(to: anchor.frame.minY)
        let expectedRelativeY =
            anchor.frame.minY
            - controller.rootView.scrollView.documentVisibleRect.minY

        controller.update(
            presentation: presentation(bvid: "BVResizeAnchor", comments: mutatedComments),
            actions: actions
        )

        func anchorRelativeY() throws -> CGFloat {
            let attributes = try #require(
                collectionLayout.layoutAttributesForItem(at: anchorPath)
            )
            return attributes.frame.minY
                - controller.rootView.scrollView.documentVisibleRect.minY
        }
        #expect(
            await waitUntil(timeout: .seconds(5)) {
                sidebarLayout.pendingRefinementIndexes.isEmpty
                    && (try? abs(anchorRelativeY() - expectedRelativeY) <= 1)
                        == true
            }
        )

        for width in [360.0, 520.0, 440.0] {
            window.setContentSize(NSSize(width: width, height: 600))
            window.contentView?.layoutSubtreeIfNeeded()
            let stabilized = await waitUntil(timeout: .seconds(5)) {
                sidebarLayout.pendingRefinementIndexes.isEmpty
                    && (try? abs(anchorRelativeY() - expectedRelativeY) <= 2)
                        == true
            }
            let currentRelativeY = try anchorRelativeY()
            let pendingCount = sidebarLayout.pendingRefinementIndexes.count
            #expect(
                stabilized,
                "width \(width), relativeY \(currentRelativeY), expected \(expectedRelativeY), pending \(pendingCount)"
            )
        }
    }

    @Test
    @MainActor
    func resizeEstimatesImmediatelyAndRefinesAtMostThirtyTwoRowsPerBatch() {
        let host = MeasuredLayoutHost()
        let layout = host.layout
        let collectionView = host.collectionView
        let subject = CommentSubjectIdentity.video(aid: 700_001)
        let entries = (0..<80).map { index in
            NativePlaybackSidebarLayout.Entry(
                indexPath: IndexPath(item: index, section: 0),
                itemID: .commentThread(
                    subject: subject,
                    rootID: CommentID(rawValue: Int64(index + 1))
                )
            )
        }
        var measurements = 0
        layout.heightProvider = { _, width in
            measurements += 1
            return 80 + width.truncatingRemainder(dividingBy: 7)
        }
        host.show(entries)
        layout.prepare()
        #expect(measurements == 80)

        collectionView.frame.size.width = 520
        layout.invalidateLayout()
        layout.prepare()
        #expect(layout.pendingRefinementIndexes.count == 80)
        #expect(measurements == 80)

        #expect(
            layout.refineNextBatch(
                maximumCount: NativePlaybackSidebarLayout.refinementBatchSize,
                prioritizing: entries[40].itemID
            )
        )
        #expect(measurements == 112)
        #expect(layout.pendingRefinementIndexes.count == 48)
    }

    @Test
    @MainActor
    func commentAppendMeasuresOnlyNewRowsAndTheMovedFooter() {
        let host = MeasuredLayoutHost()
        let layout = host.layout
        let subject = CommentSubjectIdentity.video(aid: 700_001)
        let first = NativePlaybackSidebarLayout.Entry(
            indexPath: IndexPath(item: 0, section: 0),
            itemID: .commentThread(subject: subject, rootID: CommentID(rawValue: 1))
        )
        let oldFooter = NativePlaybackSidebarLayout.Entry(
            indexPath: IndexPath(item: 1, section: 0),
            itemID: .commentsFooter(subject: subject)
        )
        let second = NativePlaybackSidebarLayout.Entry(
            indexPath: IndexPath(item: 1, section: 0),
            itemID: .commentThread(subject: subject, rootID: CommentID(rawValue: 2))
        )
        let movedFooter = NativePlaybackSidebarLayout.Entry(
            indexPath: IndexPath(item: 2, section: 0),
            itemID: .commentsFooter(subject: subject)
        )
        var measurements = 0
        layout.heightProvider = { _, _ in
            measurements += 1
            return 80
        }

        host.show([first, oldFooter])
        layout.prepare()
        #expect(measurements == 2)
        host.show(
            [first, second, movedFooter],
            invalidating: [second.itemID, movedFooter.itemID]
        )
        layout.prepare()

        #expect(measurements == 4)
        #expect(
            layout.layoutAttributesForItem(at: movedFooter.indexPath)?.frame.minY
                == 208
        )
    }

    @Test
    @MainActor
    func commentAppendPreservesPendingPrefixRefinementAfterResize() {
        let host = MeasuredLayoutHost()
        let layout = host.layout
        let collectionView = host.collectionView
        let subject = CommentSubjectIdentity.video(aid: 700_001)
        let first = NativePlaybackSidebarLayout.Entry(
            indexPath: IndexPath(item: 0, section: 0),
            itemID: .commentThread(subject: subject, rootID: CommentID(rawValue: 1))
        )
        let oldFooter = NativePlaybackSidebarLayout.Entry(
            indexPath: IndexPath(item: 1, section: 0),
            itemID: .commentsFooter(subject: subject)
        )
        let second = NativePlaybackSidebarLayout.Entry(
            indexPath: IndexPath(item: 1, section: 0),
            itemID: .commentThread(subject: subject, rootID: CommentID(rawValue: 2))
        )
        let movedFooter = NativePlaybackSidebarLayout.Entry(
            indexPath: IndexPath(item: 2, section: 0),
            itemID: .commentsFooter(subject: subject)
        )
        var measurements = 0
        layout.heightProvider = { _, _ in
            measurements += 1
            return 80
        }
        host.show([first, oldFooter])
        layout.prepare()

        collectionView.frame.size.width = 520
        layout.invalidateLayout()
        layout.prepare()
        #expect(layout.pendingRefinementIndexes == IndexSet(integersIn: 0..<2))
        #expect(measurements == 2)

        host.show(
            [first, second, movedFooter],
            invalidating: [second.itemID, movedFooter.itemID]
        )
        layout.prepare()

        #expect(layout.pendingRefinementIndexes == IndexSet(integer: 0))
        #expect(measurements == 4)
        #expect(layout.layoutAttributesForItem(at: movedFooter.indexPath) != nil)
    }

    @Test
    func shortLoadingContentIsNeverTreatedAsBottomPinned() {
        let viewport = NSRect(x: 0, y: 0, width: 440, height: 600)

        #expect(
            !NativePlaybackSidebarAnchorPolicy.isBottomPinned(
                contentHeight: 420,
                viewport: viewport
            )
        )
        #expect(
            NativePlaybackSidebarAnchorPolicy.isBottomPinned(
                contentHeight: 1_200,
                viewport: NSRect(x: 0, y: 600, width: 440, height: 600)
            )
        )
        #expect(
            !NativePlaybackSidebarAnchorPolicy.isBottomPinned(
                contentHeight: 1_200,
                viewport: viewport
            )
        )
    }

    @Test
    func firstPresentedContentAndReplacementBothResetToTop() {
        #expect(
            NativePlaybackSidebarIdentityPolicy.resetsToTop(
                previous: nil,
                next: .video(bvid: "BVFirst")
            )
        )
        #expect(
            NativePlaybackSidebarIdentityPolicy.resetsToTop(
                previous: .video(bvid: "BVFirst"),
                next: .video(bvid: "BVSecond")
            )
        )
        #expect(
            !NativePlaybackSidebarIdentityPolicy.resetsToTop(
                previous: .video(bvid: "BVFirst"),
                next: .video(bvid: "BVFirst")
            )
        )
        #expect(
            !NativePlaybackSidebarIdentityPolicy.resetsToTop(
                previous: .video(bvid: "BVFirst"),
                next: nil
            )
        )
        // 动态详情与视频共用一个侧栏时，从视频换到动态也是换内容。
        #expect(
            NativePlaybackSidebarIdentityPolicy.resetsToTop(
                previous: .video(bvid: "BVFirst"),
                next: .dynamic(id: "1")
            )
        )
    }

    @Test
    @MainActor
    func initialCommentsSnapshotRestoresTopBeforeConsideringFooterPagination() async throws {
        let controller = makeSidebarController()
        controller.rootView.frame = NSRect(x: 0, y: 0, width: 440, height: 600)
        controller.rootView.layoutSubtreeIfNeeded()
        let subject = CommentSubjectIdentity.video(aid: 700_001)
        let loading = await liveCommentsPresentation(subject: subject, rootIsLoading: true)
        let loaded = await commentsPresentation(
            subject: subject,
            threads: (1...40).map {
                commentThread(id: Int64($0), message: "第 \($0) 条评论正文")
            }
        )
        var nextPageRequests = 0
        let testActions = sidebarActions(loadNextComments: { nextPageRequests += 1 })

        controller.update(
            presentation: presentation(bvid: "BVFirst", comments: loading),
            actions: testActions
        )
        controller.update(
            presentation: presentation(bvid: "BVFirst", comments: loaded),
            actions: testActions
        )
        #expect(
            await waitUntil(timeout: .seconds(5)) {
                guard
                    let collectionView = controller.rootView.scrollView.documentView
                        as? NSCollectionView
                else { return false }
                controller.rootView.layoutSubtreeIfNeeded()
                return collectionView.numberOfSections == 4
                    && collectionView.numberOfItems(inSection: 3) == 42
                    && (collectionView.collectionViewLayout?.collectionViewContentSize.height
                        ?? 0) > 600
            }
        )

        #expect(controller.rootView.scrollView.documentVisibleRect.minY <= 1)
        #expect(nextPageRequests == 0)
        controller.tearDown()
    }

    /// 播放页被浏览类页面盖住时侧栏拆除、返回时重建：同一播放项重新挂上回到原来那条评论，另一个播放项回到顶部。
    @Test
    @MainActor
    func remountingTheSamePlaybackEntryRestoresTheCommentReadingPosition() async throws {
        let subject = CommentSubjectIdentity.video(aid: 700_002)
        let comments = await commentsPresentation(
            subject: subject,
            threads: (1...60).map {
                commentThread(id: Int64($0), message: "第 \($0) 条评论")
            }
        )
        let shown = presentation(bvid: "BVRemount", comments: comments)
        let readingPosition = NativePlaybackSidebarReadingPosition()
        let anchorPath = IndexPath(item: 31, section: 3)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 600),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        defer { window.contentView = nil }
        // 与 SwiftUI 挂上的顺序一致：先取出阅读位置、给内容，有尺寸之前还会用同一内容再 update，最后放进窗口得到尺寸。
        func mount(placement: UInt64) -> NativePlaybackSidebarController {
            let controller = makeSidebarController()
            controller.attachReadingPosition(readingPosition, placement: placement)
            controller.update(presentation: shown, actions: actions)
            controller.update(presentation: shown, actions: actions)
            window.contentView = controller.rootView
            window.contentView?.layoutSubtreeIfNeeded()
            return controller
        }
        func layout(
            of controller: NativePlaybackSidebarController
        ) throws -> NativePlaybackSidebarLayout {
            let collectionView = try #require(
                controller.rootView.scrollView.documentView as? NSCollectionView
            )
            return try #require(collectionView.collectionViewLayout as? NativePlaybackSidebarLayout)
        }
        func anchorOffset(in controller: NativePlaybackSidebarController) throws -> CGFloat? {
            try layout(of: controller).layoutAttributesForItem(at: anchorPath).map {
                $0.frame.minY - controller.rootView.scrollView.documentVisibleRect.minY
            }
        }

        let first = mount(placement: 1)
        let firstLayout = try layout(of: first)
        #expect(
            await waitUntil(timeout: .seconds(5)) {
                firstLayout.collectionViewContentSize.height > 600
                    && firstLayout.pendingRefinementIndexes.isEmpty
            }
        )
        let anchorFrame = try #require(firstLayout.layoutAttributesForItem(at: anchorPath)?.frame)
        first.scroll(to: anchorFrame.minY - 24)
        let relativeY = try #require(try anchorOffset(in: first))
        first.tearDown()

        let remounted = mount(placement: 1)
        let remountedLayout = try layout(of: remounted)
        #expect(
            await waitUntil(timeout: .seconds(5)) {
                guard remountedLayout.pendingRefinementIndexes.isEmpty,
                    let offset = try? anchorOffset(in: remounted)
                else { return false }
                return abs(offset - relativeY) <= 1
            }
        )
        remounted.tearDown()

        let otherEntry = mount(placement: 2)
        let otherLayout = try layout(of: otherEntry)
        #expect(
            await waitUntil(timeout: .seconds(5)) {
                otherLayout.collectionViewContentSize.height > 600
                    && otherLayout.pendingRefinementIndexes.isEmpty
            }
        )
        #expect(otherEntry.rootView.scrollView.documentVisibleRect.minY <= 1)
        otherEntry.tearDown()
    }
}

/// 布局单元测试的宿主：集合视图只靠一个报条目数的数据源，`show` 把条目交给布局、再把同样条数交给集合视图，与生产里
/// 先交条目、再应用快照的顺序相同（布局按集合视图认的条目数排版）。
@MainActor
private final class MeasuredLayoutHost: NSObject, NSCollectionViewDataSource {
    let layout = NativePlaybackSidebarLayout()
    let collectionView = NSCollectionView(frame: NSRect(x: 0, y: 0, width: 440, height: 600))
    private var itemCount = 0

    override init() {
        super.init()
        collectionView.collectionViewLayout = layout
        collectionView.dataSource = self
    }

    func show(
        _ entries: [NativePlaybackSidebarLayout.Entry],
        invalidating itemIDs: Set<NativePlaybackSidebarItemID> = []
    ) {
        layout.update(entries: entries, invalidating: itemIDs)
        itemCount = entries.count
        collectionView.reloadData()
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        numberOfItemsInSection section: Int
    ) -> Int {
        itemCount
    }

    func collectionView(
        _ collectionView: NSCollectionView,
        itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
        NSCollectionViewItem()
    }
}
