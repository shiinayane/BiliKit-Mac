import BiliApplication
import BiliModels
import Foundation
import Testing

/// Feed 用例把完整的搜索条件交给 repository，空白关键词与反向的发布时间区间不发请求。
@Suite(.timeLimit(.minutes(1)))
struct FeedUseCaseTests {
    @Test
    func rejectsInvalidFeedRequestWithoutCallingRepository() async {
        let repository = FeedRepositoryStub()
        let useCase = FeedUseCase(repository: repository)

        await #expect(throws: ContentApplicationError.invalidRequest) {
            try await useCase.execute(.search(SearchRequest(criteria: .all(query: "   "), page: 1)))
        }
        #expect(await repository.searchRequests.isEmpty)
    }

    @Test
    func forwardsCompleteSearchCriteriaAndRejectsInvalidRange() async throws {
        let repository = FeedRepositoryStub()
        let useCase = FeedUseCase(repository: repository)
        let criteria = VideoSearchCriteria(
            query: "  macOS  ",
            order: .mostDanmaku,
            duration: .tenToThirtyMinutes,
            publicationRange: VideoPublicationTimeRange(
                beginTimestamp: 100,
                endTimestamp: 200
            )
        )

        _ = try await useCase.execute(
            .search(SearchRequest(criteria: .video(criteria), page: 2))
        )
        #expect(
            await repository.searchRequests
                == [SearchRequest(criteria: .video(criteria), page: 2)]
        )

        let invalid = VideoSearchCriteria(
            query: "macOS",
            publicationRange: VideoPublicationTimeRange(
                beginTimestamp: 201,
                endTimestamp: 200
            )
        )
        await #expect(throws: ContentApplicationError.invalidRequest) {
            try await useCase.execute(
                .search(SearchRequest(criteria: .video(invalid), page: 1))
            )
        }
        #expect(await repository.searchRequests.count == 1)
    }
}

private actor FeedRepositoryStub: FeedRepository {
    private(set) var searchRequests: [SearchRequest] = []

    func recommendations(
        after continuation: RecommendationContinuation?
    ) async throws -> RecommendationPage {
        throw ContentApplicationError.unavailable
    }

    func popular(page: Int, pageSize: Int) async throws -> PopularPage {
        PopularPage(videos: [], pageNumber: page, pageSize: pageSize)
    }

    func search(request: SearchRequest) async throws -> SearchResultPage {
        searchRequests.append(request)
        return SearchResultPage(
            results: .videos([], topUsers: []),
            pageNumber: request.page,
            pageSize: SearchCriteria.pageSize,
            totalResults: 0,
            totalPages: 0
        )
    }
}
