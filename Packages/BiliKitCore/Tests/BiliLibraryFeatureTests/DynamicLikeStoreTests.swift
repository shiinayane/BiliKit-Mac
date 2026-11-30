import BiliModels
import Testing

@testable import BiliLibraryFeature

/// 固定动态点赞的本地显示状态。
///
/// 点了赞先按本地改动显示，计数只在条目自己的状态与本地不同时加减一（服务端读回后不重复计）；迟到的回滚不抹掉之后的改动；
/// 别的窗口确认的结果照样显示；换号清空。
@Suite
@MainActor
struct DynamicLikeStoreTests {
    @Test
    func localLikesShowAtOnceAndCountOnlyUntilTheItemCatchesUp() throws {
        let store = DynamicLikeStore()
        let item = try Self.item(likeCount: 10, viewerLiked: false)

        _ = store.set(true, for: item.id)
        #expect(store.displayed(item).stats.viewerLiked)
        #expect(store.displayed(item).stats.likeCount == 11)

        // 重新加载后条目自己已是赞上的状态：照条目的数，不再加一。
        let reloaded = try Self.item(likeCount: 11, viewerLiked: true)
        #expect(store.displayed(reloaded).stats.likeCount == 11)

        store.reset()
        #expect(store.displayed(item) == item)
    }

    @Test
    func aLateRollbackDoesNotUndoALaterChange() throws {
        let store = DynamicLikeStore()
        let item = try Self.item(likeCount: 10, viewerLiked: false)

        let like = store.set(true, for: item.id)
        let unlike = store.set(false, for: item.id)
        store.rollback(like)
        #expect(!store.isLiked(item))

        store.rollback(unlike)
        #expect(store.isLiked(item))

        store.confirm(false, for: item.id)
        store.rollback(like)
        #expect(!store.isLiked(item))
    }

    private static func item(likeCount: Int64, viewerLiked: Bool) throws -> DynamicItem {
        DynamicItem(
            id: try #require(DynamicID(rawValue: "77")),
            content: DynamicContent(
                author: DynamicAuthor(memberID: 1, name: "作者"),
                body: .pictures([])
            ),
            stats: DynamicStats(
                forwardCount: 0,
                commentCount: 0,
                likeCount: likeCount,
                viewerLiked: viewerLiked
            )
        )
    }
}
