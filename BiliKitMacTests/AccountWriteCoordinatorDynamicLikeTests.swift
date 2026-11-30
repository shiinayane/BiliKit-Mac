import BiliApplication
import BiliLibraryFeature
import BiliModels
import Testing

@testable import BiliKit

/// 动态的赞：先在列表与详情共用的本地状态里改，同一条动态同时只有一次在途；失败放回并说明，成功不提示，其他窗口按确认的
/// 状态显示。
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct AccountWriteCoordinatorDynamicLikeTests {
    @Test
    func aDynamicLikeIsOptimisticSendsOneAtATimeAndRollsBackOnFailure() async throws {
        let writes = AccountWriteRepositoryStub(outcomes: [.restricted], holdsWrites: true)
        let process = makeTestProcess()
        let window = try await signedInWindow(process: process, writes: writes)
        defer { window.close() }
        let other = try await signedInWindow(process: process)
        defer { other.close() }
        let item = dynamicItem(id: 7)
        let target = DynamicLikeTarget(id: item.id, videoBVID: nil)
        let likes = window.dynamicSession.likes

        #expect(window.accountWrites.setDynamicLiked(true, target: target))
        #expect(likes.displayed(item).stats.viewerLiked)
        #expect(likes.displayed(item).stats.likeCount == 1)
        #expect(!window.accountWrites.setDynamicLiked(false, target: target))

        await writes.waitForCallCount(1)
        await writes.releaseWrites()
        await waitForObservedState { window.accountWrites.report != nil }
        #expect(window.accountWrites.report?.failure == .restricted)
        #expect(likes.displayed(item) == item)

        // 第二次成功：不提示，其他窗口按确认的状态显示。
        let sequence = window.accountWrites.reportSequence
        #expect(window.accountWrites.setDynamicLiked(true, target: target))
        await waitForObservedState { window.accountWrites.inFlight.isEmpty }
        #expect(window.accountWrites.reportSequence == sequence)
        #expect(likes.displayed(item).stats.viewerLiked)
        #expect(other.dynamicSession.likes.displayed(item).stats.viewerLiked)
        // 本窗口的改动也经效果落定：之后读回的列表（在别处取消过）按读到的状态显示。
        likes.adopt([item], readSince: likes.beginServerRead())
        #expect(likes.displayed(item) == item)
        #expect(await writes.calls == ["like dynamic 7 7", "like dynamic 7 7"])
    }
}
