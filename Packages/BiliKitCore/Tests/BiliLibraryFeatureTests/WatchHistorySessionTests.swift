import BiliApplication
import BiliModels
import Foundation
import Testing

@testable import BiliLibraryFeature

/// 观看历史的分类与搜索：第一页按当前分类与关键词请求，换分类、提交或清除关键词都从头重新加载；换号时关键词清空、
/// 分类保留。
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct WatchHistorySessionTests {
    @Test
    func filterAndKeywordShapeTheFirstPageAndAccountChangeClearsOnlyTheKeyword() async throws {
        let repository = HistoryRepositoryStub(
            results: Array(
                repeating: .success(WatchHistoryPage(items: [], continuation: nil)),
                count: 5
            )
        )
        let session = WatchHistorySession(
            model: WatchHistoryViewModel(useCase: WatchHistoryUseCase(repository: repository))
        )

        session.model.loadIfNeeded()
        await session.model.waitForCurrentTask()
        session.selectFilter(.article)
        await session.model.waitForCurrentTask()
        session.searchDraft = "  关键词 "
        session.submitSearch()
        await session.model.waitForCurrentTask()
        session.clearSearch()
        await session.model.waitForCurrentTask()
        session.searchDraft = "另一个"
        session.submitSearch()
        await session.model.waitForCurrentTask()
        session.synchronizeAuthenticationSession(scope: .signedOut, isCurrentRoute: false)

        #expect(
            await repository.queries == [
                WatchHistoryQuery(filter: .all),
                WatchHistoryQuery(filter: .article),
                WatchHistoryQuery(filter: .article, keyword: "关键词"),
                WatchHistoryQuery(filter: .article),
                WatchHistoryQuery(filter: .article, keyword: "另一个")
            ]
        )
        #expect(session.appliedKeyword.isEmpty)
        #expect(session.searchDraft.isEmpty)
        #expect(session.filter == .article)
    }

    /// 读过的专栏记入历史后：列表里已有这一篇（从历史点开的）时不标记过期，回到历史不刷新、不回顶；列表里没有时标记，
    /// 下次出现原地刷新。
    @Test
    func aRecordedArticleRefreshesHistoryOnlyWhenItIsNotListed() async throws {
        let listed = WatchHistoryItem(
            id: "cv5",
            title: "专栏",
            coverURL: nil,
            owner: nil,
            viewedAt: Date(timeIntervalSince1970: 1_700_000_000),
            content: .article(cv: 5)
        )
        let page = WatchHistoryPage(items: [listed], continuation: nil)
        let repository = HistoryRepositoryStub(results: Array(repeating: .success(page), count: 3))
        let model = WatchHistoryViewModel(useCase: WatchHistoryUseCase(repository: repository))
        model.loadIfNeeded()
        await model.waitForCurrentTask()

        model.articleWasRecorded(cv: 5)
        model.loadIfNeeded()
        await model.waitForCurrentTask()
        #expect(await repository.queries.count == 1)

        model.articleWasRecorded(cv: 6)
        model.loadIfNeeded()
        await model.waitForCurrentTask()
        #expect(await repository.queries.count == 2)
    }
}
