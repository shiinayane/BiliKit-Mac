import AppKit
import BiliCommentsUI
import BiliModels
import BiliVideoCollectionUI
import Testing

@testable import BiliLibraryFeature

/// 动态卡片的测高与卡片本身的排版一致：网格按测出的行高给卡片的框，卡片里的文本视图排出的正文、内嵌内容与底栏都正好
/// 落在这个框里（底栏下面只剩卡片内边距），列表与详情页的卡片都如此；列表里正文超过 6 行时截断在 6 行并给「全文」，
/// 没超过时不给，详情页的卡片显示全文、不给「全文」。
@Suite
@MainActor
struct DynamicCardLayoutTests {
    private nonisolated static let widths: [CGFloat] = [640, 480, 360]

    @Test(arguments: DynamicCardFixture.allCases, widths)
    func measuredHeightIsTheHeightTheCardLaysOutTo(
        fixture: DynamicCardFixture,
        width: CGFloat
    ) throws {
        for isDetail in [false, true] {
            try expectMeasuredHeightIsLaidOut(
                DynamicCardPresentation(item: try fixture.item(), isDetail: isDetail),
                width: width
            )
        }
    }

    private func expectMeasuredHeightIsLaidOut(
        _ presentation: DynamicCardPresentation,
        width: CGFloat
    ) throws {
        let rendering = makeDynamicCardRendering()
        let measured = DynamicCardKind.measuredHeight(
            of: presentation,
            width: width,
            context: Self.context(rendering)
        )
        let card = Self.layOut(presentation, width: width, height: measured, rendering: rendering)

        let visible = Self.visibleDescendants(of: card)
        let footer = visible.compactMap { $0 as? NativePlaybackCommentFooterAction }
            .map { $0.convert($0.bounds, to: card) }
            .max { $0.maxY < $1.maxY }
        let footerBottom = try #require(footer).maxY
        #expect(footerBottom + DynamicCardGeometry.cardPadding == measured)
        // 铺满卡片的底色不算内容。
        for view in visible where view.frame != card.bounds {
            let frame = view.convert(view.bounds, to: card)
            #expect(frame.maxY <= footerBottom, "\(type(of: view)) 超出了测出的高度：\(frame)")
        }
        // 正文、标题与失效说明：文本视图排出的高度正是排版给它的框。
        for textView in visible.compactMap({ $0 as? NSTextView }) {
            #expect(Self.usedTextHeight(textView) == textView.frame.height)
        }
    }

    /// 同一条动态被编辑过（ID 不变、正文变长）：同一个渲染器按新正文排出高度与「全文」，不沿用旧正文缓存的高度。
    @Test
    func anEditedDynamicIsMeasuredByItsNewText() throws {
        let rendering = makeDynamicCardRendering()
        let original = try DynamicCardFixture.shortText.item()
        let edited = DynamicItem(
            id: original.id,
            content: try DynamicCardFixture.longText.item().content,
            stats: original.stats,
            commentSubject: original.commentSubject
        )

        let before = rendering.layout(of: DynamicCardPresentation(item: original), width: 640)
        let after = rendering.layout(of: DynamicCardPresentation(item: edited), width: 640)

        #expect(before.content.more == nil)
        #expect(after.content.more != nil)
        #expect(after.height > before.height)
    }

    @Test
    func longTextStopsAtSixLinesInTheFeedAndShowsInFullInTheDetail() throws {
        let rendering = makeDynamicCardRendering()
        let cases: [(DynamicCardFixture, isDetail: Bool, truncates: Bool)] = [
            (.longText, false, true), (.shortText, false, false), (.longText, true, false)
        ]
        for (fixture, isDetail, truncates) in cases {
            let presentation = DynamicCardPresentation(item: try fixture.item(), isDetail: isDetail)
            let layout = rendering.layout(of: presentation, width: 640)
            let card = Self.layOut(
                presentation,
                width: 640,
                height: layout.height,
                rendering: rendering
            )
            let textView = try #require(
                Self.visibleDescendants(of: card).compactMap {
                    $0 as? NativePlaybackCommentTextView
                }.first
            )

            #expect((layout.content.more != nil) == truncates, "\(fixture)")
            let lines = Self.lineCount(textView)
            let expectsLines: (Int) -> Bool =
                truncates
                ? { $0 == DynamicCardGeometry.maximumTextLines }
                : fixture == .longText
                    ? { $0 > DynamicCardGeometry.maximumTextLines } : { $0 == 1 }
            #expect(expectsLines(lines), "\(fixture) 详情页 \(isDetail)：\(lines) 行")
            let more = try layout.content.more.map { more in
                try #require(
                    Self.visibleDescendants(of: card)
                        .compactMap { $0 as? NativePlaybackCommentFooterAction }
                        .first {
                            $0.convert($0.bounds, to: card).minY == layout.content.frame.minY
                                + more.minY
                        }
                )
            }
            #expect((more != nil) == truncates, "\(fixture)")
        }
    }

    private static func context(_ rendering: DynamicCardRendering) -> DynamicCardContext {
        DynamicCardContext(
            rendering: rendering,
            actions: DynamicCardActions(
                openSpace: { _ in },
                openPlayback: { _ in },
                openLink: { _ in },
                openPictures: { _ in },
                setLiked: { _, _ in }
            )
        )
    }

    private static func layOut(
        _ presentation: DynamicCardPresentation,
        width: CGFloat,
        height: CGFloat,
        rendering: DynamicCardRendering
    ) -> DynamicCardView {
        let card = DynamicCardView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let context = context(rendering)
        card.configure(
            presentation: presentation,
            rendering: rendering,
            actions: context.actions,
            hoverDidChange: { _ in },
            activation: {}
        )
        card.layoutSubtreeIfNeeded()
        return card
    }

    private static func visibleDescendants(of view: NSView) -> [NSView] {
        view.subviews.filter { !$0.isHidden }.flatMap { [$0] + visibleDescendants(of: $0) }
    }

    /// 文本视图此刻排出的正文高度（TextKit 的已用区域）。
    private static func usedTextHeight(_ textView: NSTextView) -> CGFloat {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer
        else { return 0 }
        layoutManager.ensureLayout(for: container)
        return ceil(layoutManager.usedRect(for: container).height)
    }

    private static func lineCount(_ textView: NSTextView) -> Int {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer
        else { return 0 }
        layoutManager.ensureLayout(for: container)
        var lines = 0
        layoutManager.enumerateLineFragments(
            forGlyphRange: layoutManager.glyphRange(for: container)
        ) { _, _, _, _, _ in lines += 1 }
        return lines
    }
}
