import BiliApplication
import BiliModels
import Testing

@testable import BiliLibraryFeature

/// 固定侧栏新动态数的契约。
///
/// 读了动态列表（「全部」或「视频」）就清零，清零之前发出的读取迟到回来不把旧数写回；换账户清空数值，上一账户读列表不能清零新账户的数；
/// 被取消的读取不占用读取间隔；登出不显示；角标在 0 时不显示，到上限及以上显示加号。
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct DynamicUnreadCounterTests {
    private static let accountA = AccountSessionScope.signedIn(accountID: 1)
    private static let accountB = AccountSessionScope.signedIn(accountID: 2)

    /// 「全部」与「视频」读第一页都清零（实测服务端两种都清零）。
    @Test(arguments: [DynamicFeedFilter.all, .video])
    func aCountReadInFlightWhenEitherFeedIsReadIsDropped(filter: DynamicFeedFilter) async {
        let counter = DynamicUnreadCounter()
        let (started, markStarted) = AsyncStream<Void>.makeStream()
        let (release, releaseRead) = AsyncStream<Int>.makeStream()
        let refresh = Task {
            await counter.refresh(for: Self.accountA, minimumGap: .zero) {
                markStarted.yield()
                for await number in release { return number }
                return 0
            }
        }
        var iterator = started.makeAsyncIterator()
        await iterator.next()

        let feedRead = counter.beginFeedRead(filter, scope: Self.accountA)
        if let feedRead { counter.finishFeedRead(feedRead) }
        releaseRead.yield(5)
        await refresh.value

        #expect(feedRead != nil)
        #expect(counter.count == 0)
        #expect(counter.badgeText == nil)
    }

    @Test
    func switchingAccountsClearsTheCountAndTheOldAccountsFeedReadCannotClearTheNewOne() async {
        let counter = DynamicUnreadCounter()
        await counter.refresh(for: Self.accountA, minimumGap: .zero) { 5 }
        #expect(counter.count == 5)
        let oldFeedRead = counter.beginFeedRead(.all, scope: Self.accountA)

        await counter.refresh(for: Self.accountB, minimumGap: .seconds(600)) { 3 }
        if let oldFeedRead { counter.finishFeedRead(oldFeedRead) }
        #expect(counter.count == 3)

        await counter.refresh(for: .signedOut, minimumGap: .zero) { 7 }
        #expect(counter.count == nil)
    }

    /// 被取消的读取（发起它的窗口关了）没有读到数：不占用读取间隔，另一个窗口随后的读取照常发出。
    @Test
    func aCancelledReadDoesNotUseUpTheGap() async {
        let counter = DynamicUnreadCounter()
        await counter.refresh(for: Self.accountA, minimumGap: .seconds(600)) {
            throw CancellationError()
        }
        await counter.refresh(for: Self.accountA, minimumGap: .seconds(600)) { 4 }

        #expect(counter.count == 4)
    }

    @Test(arguments: [(0, nil), (5, "5"), (99, "99+"), (120, "99+")] as [(Int, String?)])
    func badgeHidesZeroAndCapsAtNinetyNine(count: Int, badge: String?) async {
        let counter = DynamicUnreadCounter()
        await counter.refresh(for: Self.accountA, minimumGap: .zero) { count }

        #expect(counter.badgeText == badge)
    }
}
