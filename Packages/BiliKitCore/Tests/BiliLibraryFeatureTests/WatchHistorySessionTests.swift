import BiliApplication
import BiliModels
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
}
