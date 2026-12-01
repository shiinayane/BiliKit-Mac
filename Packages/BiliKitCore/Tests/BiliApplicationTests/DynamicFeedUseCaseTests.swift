import BiliModels
import Testing

@testable import BiliApplication

/// 固定动态流的到底规则：接口原始条数为 0 或没给下一页游标时到底。
///
/// 一页的条目全被丢掉（折叠项）时仍给出下一页游标，下一页沿用同一份来源（同一种列表或同一个人的空间）；之后是否继续翻由
/// 调用方 `PagedVideoList` 的无进展策略决定。
struct DynamicFeedUseCaseTests {
    @Test(arguments: [
        // （接口条数、是否给游标、是否到底）
        (20, true, false),
        (20, false, true),
        (0, true, true),
        (3, true, false)
    ])
    func feedEndsOnAnEmptyPageOrMissingOffset(
        rows: Int,
        hasOffset: Bool,
        reachesEnd: Bool
    ) async throws {
        let offset = DynamicFeedOffset(rawValue: "1099999999999999999")
        let useCase = DynamicFeedUseCase(
            repository: StubDynamicFeedRepository(
                page: DynamicFeedRemotePage(
                    items: [],
                    rowCount: rows,
                    nextOffset: hasOffset ? offset : nil
                )
            )
        )

        for source in [DynamicFeedSource.following(.video), .space(memberID: 42)] {
            let page = try await useCase.page(DynamicFeedCursor(source: source))

            let expected = reachesEnd ? nil : DynamicFeedCursor(source: source, offset: offset)
            #expect(page.nextCursor == expected)
        }
    }
}

private struct StubDynamicFeedRepository: DynamicFeedRepository {
    let page: DynamicFeedRemotePage

    func page(_ cursor: DynamicFeedCursor) async throws -> DynamicFeedRemotePage { page }

    func unreadCount() async throws -> Int { 0 }
}
