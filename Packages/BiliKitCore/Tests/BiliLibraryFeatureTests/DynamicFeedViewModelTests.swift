import BiliApplication
import BiliModels
import Foundation
import Testing

@testable import BiliLibraryFeature

/// 动态列表的分页、去重与换来源规则。
///
/// 动态页第一页请求工具栏选中的列表种类（默认「全部」），之后按上一页给的 offset 翻页、按动态 ID 去重；条目全被丢掉的一页
/// 交给用户显式继续，不静默停住；换种类从空列表按新种类的第一页重新加载，旧种类的迟到结果不显示。整页空间页的「动态」只
/// 请求此刻那个人的空间，换人丢掉上一个人的列表，没有人或页签没打开过时（含复核之后）不请求。
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct DynamicFeedViewModelTests {
    /// 同一条动态在下一页重复出现只留一条；不同动态里的同一个视频都留下（卡片网格另按 BVID 兜底）。
    @Test
    func pagesTheVideoListByOffsetAndDedupesByDynamicID() async throws {
        let offset = try #require(DynamicFeedOffset(rawValue: "900"))
        let first = try dynamicItem(id: "1", bvid: "BV1DynA")
        let second = try dynamicItem(id: "2", bvid: "BV1DynB")
        let sameVideoAsFirst = try dynamicItem(id: "3", bvid: "BV1DynA")
        let repository = DynamicFeedRepositoryStub(
            results: [
                .success(
                    DynamicFeedRemotePage(items: [first, second], rowCount: 2, nextOffset: offset)
                ),
                .success(
                    DynamicFeedRemotePage(
                        items: [second, sameVideoAsFirst],
                        rowCount: 2,
                        nextOffset: nil
                    )
                )
            ]
        )
        let model = DynamicFeedViewModel(
            useCase: DynamicFeedUseCase(repository: repository),
            unread: DynamicUnreadCounter(),
            likes: DynamicLikeStore(),
            accountScope: { .unresolved }
        )

        model.loadIfNeeded()
        await model.waitForCurrentTask()
        model.loadMore()
        await model.waitForCurrentTask()

        #expect(model.state.loadedItems.map(\.id.rawValue) == ["1", "2", "3"])
        guard case .loaded(_, let continuation, _) = model.state else {
            Issue.record("动态状态不是 loaded")
            return
        }
        #expect(continuation == nil)
        #expect(
            await repository.cursors == [
                DynamicFeedCursor(filter: .all),
                DynamicFeedCursor(filter: .all, offset: offset)
            ]
        )
    }

    /// 一页的行全被丢掉（折叠或解码失败）时仍有下一页：显示显式继续，继续时请求接口给的 offset。
    @Test
    func pageWhoseRowsWereAllDroppedOffersManualContinue() async throws {
        let offset = try #require(DynamicFeedOffset(rawValue: "800"))
        let repository = DynamicFeedRepositoryStub(
            results: [
                .success(DynamicFeedRemotePage(items: [], rowCount: 3, nextOffset: offset)),
                .success(
                    DynamicFeedRemotePage(
                        items: [try dynamicItem(id: "4", bvid: "BV1DynC")],
                        rowCount: 1,
                        nextOffset: nil
                    )
                )
            ]
        )
        let model = DynamicFeedViewModel(
            useCase: DynamicFeedUseCase(repository: repository),
            unread: DynamicUnreadCounter(),
            likes: DynamicLikeStore(),
            accountScope: { .unresolved }
        )

        model.loadIfNeeded()
        await model.waitForCurrentTask()
        #expect(model.requiresManualLoadMore)
        #expect(model.paginationTailIdentity == nil)

        model.loadMore()
        await model.waitForCurrentTask()

        #expect(model.state.loadedItems.map(\.id.rawValue) == ["4"])
        #expect(await repository.cursors.last == DynamicFeedCursor(filter: .all, offset: offset))
    }

    /// 「全部」的第一页还在途时换到「视频」：旧条目与在途结果都不显示，只按「视频」的第一页重新加载；之后才到的「全部」结果
    /// 也不替换列表（「视频」接着翻页仍是同一份列表）；换回「全部」同样从头请求。
    @Test
    func switchingTheFilterReloadsFromEmptyAndDropsTheOldFiltersLateResult() async throws {
        let videoOffset = try #require(DynamicFeedOffset(rawValue: "700"))
        let repository = DynamicFeedRepositoryStub(
            results: [
                .success(try Self.page(id: "1", next: nil)),
                .success(try Self.page(id: "2", next: videoOffset)),
                .success(try Self.page(id: "3", next: nil)),
                .success(try Self.page(id: "4", next: nil))
            ],
            suspendedCalls: [1]
        )
        let likes = DynamicLikeStore()
        let model = DynamicFeedViewModel(
            useCase: DynamicFeedUseCase(repository: repository),
            unread: DynamicUnreadCounter(),
            likes: likes,
            accountScope: { .unresolved }
        )
        let session = DynamicFeedSession(
            model: model,
            cardRendering: makeDynamicCardRendering(),
            likes: likes,
            useCase: DynamicFeedUseCase(repository: repository)
        )

        model.loadIfNeeded()
        try await repository.waitUntilCallCount(1)
        session.selectFilter(.video)
        #expect(model.state == .loading)
        await model.waitForCurrentTask()
        #expect(model.state.loadedItems.map(\.id.rawValue) == ["2"])

        // 放行「全部」的第一页之后再翻页：仓库按到达顺序处理，迟到的结果先于下一页回到列表；被并入的话列表会换成
        // 「全部」的那一页，翻页也就不再请求「视频」的下一页。
        await repository.releaseCall(1)
        model.loadMore()
        await model.waitForCurrentTask()
        #expect(model.state.loadedItems.map(\.id.rawValue) == ["2", "3"])
        #expect(model.successfulReloadGeneration == 1)

        session.selectFilter(.all)
        #expect(model.state == .loading)
        await model.waitForCurrentTask()

        #expect(model.state.loadedItems.map(\.id.rawValue) == ["4"])
        #expect(
            await repository.cursors == [
                DynamicFeedCursor(filter: .all),
                DynamicFeedCursor(filter: .video),
                DynamicFeedCursor(filter: .video, offset: videoOffset),
                DynamicFeedCursor(filter: .all)
            ]
        )
    }

    /// 换人时上一个人还在途的那一页也不显示：迟到的结果放进新的人的列表，就是在 B 的头部下列出 A 的动态。
    @Test
    func spaceDynamicsFollowTheShownMemberAndDropTheOldList() async throws {
        let nextOffset = try #require(DynamicFeedOffset(rawValue: "600"))
        let repository = DynamicFeedRepositoryStub(
            results: [
                .success(try Self.page(id: "1", next: nil)),
                .success(try Self.page(id: "2", next: nil)),
                .success(try Self.page(id: "3", next: nil)),
                .success(try Self.page(id: "4", next: nextOffset)),
                .success(try Self.page(id: "5", next: nil))
            ],
            suspendedCalls: [3]
        )
        let space = DynamicSpaceFeed(
            useCase: DynamicFeedUseCase(repository: repository),
            likes: DynamicLikeStore()
        )

        space.model.loadIfNeeded()
        await space.model.waitForCurrentTask()
        #expect(await repository.cursors.isEmpty)

        space.show(memberID: 42)
        space.model.loadIfNeeded()
        await space.model.waitForCurrentTask()
        #expect(space.model.state.loadedItems.map(\.id.rawValue) == ["1"])

        space.show(memberID: 7)
        #expect(space.model.state.loadedItems.isEmpty)
        space.model.loadIfNeeded()
        await space.model.waitForCurrentTask()

        #expect(space.model.state.loadedItems.map(\.id.rawValue) == ["2"])

        // 第三次请求（回到 42）挂起时换到 9：9 的第一页先到；放行 42 的那一页之后再翻页（仓库按到达顺序处理，迟到的结果
        // 先于下一页回到列表），被并入的话列表会换成 42 的那一页，翻页也不再请求 9 的下一页。
        space.show(memberID: 42)
        space.model.loadIfNeeded()
        try await repository.waitUntilCallCount(3)
        space.show(memberID: 9)
        space.model.loadIfNeeded()
        await space.model.waitForCurrentTask()
        await repository.releaseCall(3)
        space.model.loadMore()
        await space.model.waitForCurrentTask()

        #expect(space.model.state.loadedItems.map(\.id.rawValue) == ["4", "5"])
        #expect(
            await repository.cursors == [
                DynamicFeedCursor(source: .space(memberID: 42)),
                DynamicFeedCursor(source: .space(memberID: 7)),
                DynamicFeedCursor(source: .space(memberID: 42)),
                DynamicFeedCursor(source: .space(memberID: 9)),
                DynamicFeedCursor(source: .space(memberID: 9), offset: nextOffset)
            ]
        )
    }

    /// 复核成功只让已为此刻这个人加载过的空间动态重读：没有人、或「动态」页签还没打开过时都不在后台请求。
    @Test
    func spaceDynamicsIgnoreRevalidationUntilLoadedForTheMember() async throws {
        let repository = DynamicFeedRepositoryStub(
            results: [.success(try Self.page(id: "1", next: nil))]
        )
        let space = DynamicSpaceFeed(
            useCase: DynamicFeedUseCase(repository: repository),
            likes: DynamicLikeStore()
        )

        space.authenticationRevalidationSucceeded()
        space.authenticationRevalidationFailed()
        space.show(memberID: 42)
        space.authenticationRevalidationSucceeded()
        await space.model.waitForCurrentTask()

        #expect(space.model.state == .idle)
        #expect(await repository.cursors.isEmpty)
    }

    private static func page(id: String, next: DynamicFeedOffset?) throws -> DynamicFeedRemotePage {
        DynamicFeedRemotePage(
            items: [try dynamicItem(id: id, bvid: "BV1Dyn\(id)")],
            rowCount: 1,
            nextOffset: next
        )
    }
}
