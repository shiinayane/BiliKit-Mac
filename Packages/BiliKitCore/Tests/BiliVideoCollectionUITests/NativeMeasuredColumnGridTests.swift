import AppKit
import SwiftUI
import Testing

@testable import BiliVideoCollectionUI

/// 测高单列的网格：卡片限宽居中、改宽度与内容变化时视野不跳。
///
/// 卡片不超过最大列宽、在视口里居中，视口变宽而列宽不变时只移动横向位置；连续收窄与放宽（跨过最大
/// 列宽）的每一步视野首卡都不离开原位置，已建出视图的卡片都是精测高度；分批精测期间滚到别处或贴着底部收窄，精测后
/// 仍停在原处；摘下再挂回后分批精测照常做完；差异动画中跳到别处、或带动画换成更短的列表时视野里的卡片齐全；顶部附加
/// 视图不被首卡盖住；尾部追加不移动视野；接近底部时请求下一页。改宽度的用例在 overlay 与传统滚动条下各跑一遍。
@Suite(.serialized, .timeLimit(.minutes(1)))
@MainActor
struct NativeMeasuredColumnGridTests {
    private nonisolated static let maximumItemWidth: CGFloat = 640
    /// 拖窄窗口再放宽时细节栏的宽度：跨过最大列宽（640 加两侧边距），每步约一帧。
    private nonisolated static let resizeWidths: [CGFloat] = Array(
        stride(from: 1_000, through: 420, by: -20)
    )
    private nonisolated static let scrollerStyles: [NSScroller.Style] = [.overlay, .legacy]

    @Test
    func cardsAreCappedAndCenteredAndOnlyMoveWhenTheViewportWidens() async throws {
        let grid = try await Self.makeGrid(width: 1_000)
        let before = try Self.frame(of: "0", in: grid)

        #expect(before.width == Self.maximumItemWidth)
        #expect(abs(before.midX - grid.viewportWidth / 2) <= 1, "\(grid.diagnostics)")

        grid.setViewport(width: 1_200)
        let after = try Self.frame(of: "0", in: grid)

        #expect(after.width == Self.maximumItemWidth)
        #expect(after.height == before.height)
        #expect(
            abs(after.midX - grid.viewportWidth / 2) <= 1,
            "居中位置 \(after.midX)，视口 \(grid.viewportWidth)，集合视图 \(grid.collectionView.bounds.width)；\(grid.diagnostics)"
        )
    }

    @Test(arguments: scrollerStyles)
    func narrowingAndWideningKeepTheFirstVisibleCardAndMeasureDisplayedCards(
        scrollerStyle: NSScroller.Style
    ) async throws {
        let grid = try await Self.makeGrid(
            width: Self.resizeWidths[0],
            scrollerStyle: scrollerStyle
        )
        grid.scroll(toLogicalOffset: 12_000)
        let original = try #require(grid.firstVisibleCard())

        for width in Self.resizeWidths.dropFirst() + Self.resizeWidths.reversed().dropFirst() {
            grid.setViewport(width: width)
            let card = try #require(grid.card(original.id), "\(grid.diagnostics)")
            #expect(
                abs(card.offsetFromViewportTop - original.offsetFromViewportTop) <= 1,
                "宽度 \(width) 时首卡 \(original.id) 离开了原位置：原距离 \(original.offsetFromViewportTop)，现距离 \(card.offsetFromViewportTop)；\(grid.diagnostics)"
            )
            try Self.expectDisplayedCardsAreMeasured(in: grid, width: width)
        }
        #expect(grid.firstVisibleCard() == original, "\(grid.diagnostics)")
    }

    /// 改宽度后视野外的卡片还在等分批精测时用户滚到别处：精测做完后视野停在新位置，不被拉回改宽度时的首卡。
    @Test
    func scrollingWhileRefinementIsPendingKeepsTheNewPosition() async throws {
        let grid = try await Self.makeGrid(width: 1_000)
        grid.scroll(toLogicalOffset: 4_000)
        grid.setViewport(width: 500)
        let layout = try #require(grid.coordinator.measuredLayout)
        #expect(!layout.pendingRefinementIndexes.isEmpty, "改宽度后应留有待精测的卡片")

        grid.scroll(toLogicalOffset: 20_000)
        let scrolled = try #require(grid.firstVisibleCard(), "\(grid.diagnostics)")
        try await Self.waitForRefinement(of: layout)

        let card = try #require(grid.card(scrolled.id), "\(grid.diagnostics)")
        #expect(
            abs(card.offsetFromViewportTop - scrolled.offsetFromViewportTop) <= 1,
            "精测后首卡 \(scrolled.id) 离开了滚到的位置；\(grid.diagnostics)"
        )
    }

    /// 贴着底部收窄：按比例估算把固定高度的部分也放大了，精测后内容变矮、偏移被夹取；分批精测在重排保护里按批前的
    /// 锚点恢复，放宽回去后仍是原来的首卡。
    @Test(arguments: scrollerStyles)
    func resizingAtTheBottomReturnsToTheSameFirstCardAfterRefinement(
        scrollerStyle: NSScroller.Style
    ) async throws {
        let grid = try await Self.makeGrid(width: 1_000, scrollerStyle: scrollerStyle)
        grid.scroll(toLogicalOffset: grid.maximumLogicalOffset - 120)
        let original = try #require(grid.firstVisibleCard())
        let layout = try #require(grid.coordinator.measuredLayout)

        for width in Self.resizeWidths.dropFirst() {
            grid.setViewport(width: width)
        }
        try await Self.waitForRefinement(of: layout)
        for width in Self.resizeWidths.reversed().dropFirst() {
            grid.setViewport(width: width)
        }
        try await Self.waitForRefinement(of: layout)

        #expect(grid.firstVisibleCard() == original, "\(grid.diagnostics)")
    }

    /// 摘下取消了分批精测；挂回时视口没变，精测也要接着做完，否则视野外的卡片一直是估算高度。
    @Test
    func refinementFinishesAfterDetachAndReattach() async throws {
        let grid = try await Self.makeGrid(width: 1_000)
        grid.setViewport(width: 500)
        let layout = try #require(grid.coordinator.measuredLayout)
        #expect(!layout.pendingRefinementIndexes.isEmpty)

        grid.detach()
        _ = try await grid.reattach()
        try await Self.waitForRefinement(of: layout)
    }

    @Test(
        .enabled("需要差异动画：运行机器开了「减少动态效果」") {
            await MainActor.run { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        }
    )
    func jumpingDuringRemovalAnimationShowsEveryVisibleCard() async throws {
        let grid = try await Self.makeGrid(width: 800)
        grid.scroll(toLogicalOffset: 6_000)
        let first = try #require(grid.firstVisibleCard())
        let removed = try #require(grid.ids.firstIndex(of: first.id)) + 1

        grid.removeItems(at: [removed])
        #expect(grid.isAnimatingUpdate)
        grid.scroll(toLogicalOffset: 0)

        let counts = grid.visibleCardCounts()
        #expect(counts.expected > 0)
        #expect(counts.realized == counts.expected, "\(counts) \(grid.diagnostics)")
    }

    /// 往下翻过之后整份换成更短的列表（刷新换上新的第一页）且带差异动画：AppKit 先按更新前的条目数排一遍，布局不能
    /// 已经只认新条目，否则旧数据里仍可见的卡片拿不到属性，AppKit 断言崩溃。
    @Test(
        .enabled("需要差异动画：运行机器开了「减少动态效果」") {
            await MainActor.run { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        }
    )
    func replacingWithAShorterListAfterScrollingDownAnimatesWithoutLosingCards() async throws {
        let grid = try await Self.makeGrid(width: 800)
        grid.scroll(toLogicalOffset: 3_000)

        grid.replaceItems(with: (500..<510).map(String.init))
        #expect(grid.isAnimatingUpdate)

        let counts = grid.visibleCardCounts()
        #expect(counts.expected > 0)
        #expect(counts.realized == counts.expected, "\(counts) \(grid.diagnostics)")
    }

    @Test
    func topAccessoryIsNotCoveredByTheFirstCard() async throws {
        let accessoryHeight: CGFloat = 100
        let grid = try await Self.makeGrid(
            width: 800,
            decorations: NativeVideoGridDecorations(
                topAccessory: NativeVideoGridTopAccessory(
                    height: accessoryHeight,
                    content: AnyView(Color.clear)
                ),
                scrollToTopLabel: nil
            )
        )

        #expect(try Self.frame(of: "0", in: grid).minY >= accessoryHeight, "\(grid.diagnostics)")
    }

    @Test
    func appendingAtTheTailKeepsTheViewport() async throws {
        let grid = try await Self.makeGrid(width: 800)
        grid.scroll(toLogicalOffset: 8_000)
        let original = try #require(grid.firstVisibleCard())

        grid.replaceItems(with: grid.ids + (300..<340).map(String.init))

        #expect(grid.firstVisibleCard() == original, "\(grid.diagnostics)")
    }

    @Test
    func scrollingNearTheEndRequestsTheNextPage() async throws {
        let grid = try await Self.makeGrid(width: 800)
        let requests = grid.nearEndRequests

        grid.scroll(toLogicalOffset: grid.maximumLogicalOffset)

        #expect(grid.nearEndRequests == requests + 1, "\(grid.diagnostics)")
    }

    private static func makeGrid(
        width: CGFloat,
        scrollerStyle: NSScroller.Style = .overlay,
        decorations: NativeVideoGridDecorations = .none
    ) async throws -> CardGridHarness<MeasuredTestKind> {
        try await CardGridHarness<MeasuredTestKind>(
            makeCard: { id in
                NativePersonCardPresentation(
                    id: id,
                    name: "用户 \(id)",
                    avatarURL: nil,
                    isVIP: false,
                    subtitle: nil
                )
            },
            context: (),
            width: width,
            scrollerStyle: scrollerStyle,
            decorations: decorations
        )
    }

    /// 等分批精测做完（待精测集合清空）；固定时长只作超时。
    private static func waitForRefinement(
        of layout: NativeMeasuredColumnLayout<String>
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !layout.pendingRefinementIndexes.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(layout.pendingRefinementIndexes.isEmpty, "分批精测没有在超时内做完")
    }

    private static func frame(
        of id: String,
        in grid: CardGridHarness<MeasuredTestKind>
    ) throws -> NSRect {
        let index = try #require(grid.ids.firstIndex(of: id))
        return try #require(
            grid.collectionView.collectionViewLayout?
                .layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame
        )
    }

    /// 集合视图已建出视图的卡片都是按当前宽度精测的高度，不是估算值。
    private static func expectDisplayedCardsAreMeasured(
        in grid: CardGridHarness<MeasuredTestKind>,
        width: CGFloat
    ) throws {
        for item in grid.collectionView.visibleItems() {
            let indexPath = try #require(grid.collectionView.indexPath(for: item))
            let frame = try Self.frame(of: grid.ids[indexPath.item], in: grid)
            let expected = MeasuredTestKind.measuredHeight(
                of: grid.cards[indexPath.item],
                width: frame.width,
                context: ()
            )
            #expect(
                frame.height == ceil(expected),
                "宽度 \(width) 时卡片 \(grid.ids[indexPath.item]) 仍是估算高度 \(frame.height)，精测为 \(expected)"
            )
        }
    }
}

/// 测高单列的测试种类：借用人物卡片的集合项，行高是固定部分（头部、图框、底栏）加按宽度换行、至多 6 行的正文，
/// 正文字数随卡片 ID 变化，与动态卡片的高度形状一致（不是按宽度比例缩放）。
private enum MeasuredTestKind: NativeGridCardKind {
    typealias Item = NativePersonCollectionItem

    static var layoutStyle: NativeGridLayoutStyle { .measuredColumn(maximumItemWidth: 640) }

    static func measuredHeight(
        of presentation: NativePersonCardPresentation,
        width: CGFloat,
        context: Void
    ) -> CGFloat {
        let characters = (Int(presentation.id) ?? 0) % 7 * 60 + 20
        let charactersPerLine = max(1, Int(width / 14))
        let lines = min(6, (characters + charactersPerLine - 1) / charactersPerLine)
        return 120 + CGFloat(lines) * 22
    }
}
