import BiliApplication
import BiliModels
import Foundation
import Testing

@testable import BiliLibraryFeature

/// 动态页的列表：第一页请求「视频」列表，之后按上一页给的 offset 翻页、按动态 ID 去重；条目全被丢掉的一页交给用户
/// 显式继续，不静默停住。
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
        let model = DynamicFeedViewModel(useCase: DynamicFeedUseCase(repository: repository))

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
                DynamicFeedCursor(filter: .video),
                DynamicFeedCursor(filter: .video, offset: offset)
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
        let model = DynamicFeedViewModel(useCase: DynamicFeedUseCase(repository: repository))

        model.loadIfNeeded()
        await model.waitForCurrentTask()
        #expect(model.requiresManualLoadMore)
        #expect(model.paginationTailIdentity == nil)

        model.loadMore()
        await model.waitForCurrentTask()

        #expect(model.state.loadedItems.map(\.id.rawValue) == ["4"])
        #expect(await repository.cursors.last == DynamicFeedCursor(filter: .video, offset: offset))
    }
}
