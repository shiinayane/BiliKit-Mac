import AppKit
import BiliCommentsUI
import BiliModels
import BiliVideoCollectionUI
import Testing

@testable import BiliLibraryFeature

/// 动态卡片的点按去向与集合项的生命周期：正文的非链接处与「在浏览器中打开」卡片落在卡片上（打开这条动态），链接、图片、
/// 内嵌视频与底栏交给它们自己，转发框（含它的「全文」）打开原动态；被回收放掉图片与正文后，同一展示值再次配置时正文
/// 回来，复位后集合项不再代表任何卡片。
@Suite
@MainActor
struct DynamicCardInteractionTests {
    @Test
    func clicksReachTheirOwnControlsAndEverythingElseOpensTheCard() throws {
        let rendering = makeDynamicCardRendering()
        let linkText = "看看 BV1LinkTarget 这个"
        let linkRange = CommentTextRange(location: 3, length: 12)
        let item = try Self.item(
            text: CommentContent(
                message: linkText,
                links: [
                    CommentLink(
                        range: linkRange,
                        target: .video(bvid: "BV1LinkTarget", page: nil, startSeconds: nil)
                    )
                ]
            ),
            body: .pictures([DynamicCardFixture.picture(width: 800, height: 600)]),
            attachment: .browserOnly(.live, title: "直播间")
        )
        let (container, card) = Self.host(DynamicCardPresentation(item: item), rendering: rendering)
        let views = Self.visibleDescendants(of: card)
        let textView = try #require(views.compactMap { $0 as? NativePlaybackCommentTextView }.first)

        let linkPoint = try Self.center(ofCharacters: linkRange, in: textView, container: container)
        #expect(card.hitTest(linkPoint) === textView)
        let plainPoint = try Self.center(
            ofCharacters: CommentTextRange(location: 0, length: 2),
            in: textView,
            container: container
        )
        #expect(card.hitTest(plainPoint) === card)

        let tile = try #require(views.first { $0 is DynamicPictureTileView })
        #expect(card.hitTest(Self.center(of: tile, in: container)) === tile)
        let browserOnly = try #require(views.first { $0 is DynamicCardBrowserOnlyView })
        #expect(card.hitTest(Self.center(of: browserOnly, in: container)) === card)
        // 底栏三项在卡片最下面一行，评论是中间那项。
        let footer = views.compactMap { $0 as? NativePlaybackCommentFooterAction }
            .filter { $0.superview === card }
            .sorted { ($0.frame.maxY, $0.frame.minX) < ($1.frame.maxY, $1.frame.minX) }
            .suffix(DynamicCardGeometry.footerColumnCount)
        let comment = try #require(footer.dropFirst().first)
        #expect(card.hitTest(Self.center(of: comment, in: container)) === comment)
    }

    /// 转发框里的内嵌视频接收自己的点按；框里其余位置（原动态正文的非链接处）与原动态的「全文」打开原动态，经正文链接
    /// 的同一入口按 ID 打开。
    @Test
    func aForwardOpensItsOriginalWhileItsVideoKeepsItsOwnClick() throws {
        var openedLinks: [CommentLinkTarget] = []
        let (container, card) = Self.host(
            DynamicCardPresentation(item: try DynamicCardFixture.forwardWithVideo.item()),
            rendering: makeDynamicCardRendering(),
            openLink: { openedLinks.append($0) }
        )
        let views = Self.visibleDescendants(of: card)
        let video = try #require(views.first { $0 is DynamicCardVideoView })
        let forward = try #require(views.compactMap { $0 as? DynamicCardForwardView }.first)
        let originalText = try #require(
            Self.visibleDescendants(of: forward).compactMap { $0 as? NativePlaybackCommentTextView }
                .first
        )
        let more = try #require(
            Self.visibleDescendants(of: forward).compactMap {
                $0 as? NativePlaybackCommentFooterAction
            }
            .last
        )

        #expect(card.hitTest(Self.center(of: video, in: container)) === video)
        let textPoint = try Self.center(
            ofCharacters: CommentTextRange(location: 0, length: 2),
            in: originalText,
            container: container
        )
        #expect(card.hitTest(textPoint) === forward)
        forward.onPress?()
        more.onPress?()
        let original = try #require(DynamicID(rawValue: "77"))
        #expect(openedLinks == [.dynamic(original), .dynamic(original)])
    }

    @Test
    func releasedCardRestoresItsTextWhenConfiguredAgainAndResetForgetsTheCard() throws {
        let rendering = makeDynamicCardRendering()
        let presentation = DynamicCardPresentation(item: try DynamicCardFixture.shortText.item())
        let item = DynamicCardCollectionItem()
        let context = DynamicCardContext(
            rendering: rendering,
            actions: DynamicCardActions(
                openSpace: { _ in },
                openPlayback: { _ in },
                openLink: { _ in },
                openPictures: { _ in },
                setLiked: { _, _ in }
            )
        )
        func configure() {
            item.configure(
                presentation: presentation,
                context: context,
                imagePipeline: StubDynamicImageLoader(),
                hoverChanged: { _, _ in },
                activation: { _ in }
            )
        }
        configure()
        let textView = try #require(
            Self.visibleDescendants(of: item.view).compactMap {
                $0 as? NativePlaybackCommentTextView
            }
            .first
        )
        #expect(textView.textStorage?.string == "今天天气不错。")

        item.releaseDisplayedImages()
        #expect(textView.textStorage?.length == 0)
        configure()
        #expect(textView.textStorage?.string == "今天天气不错。")
        #expect(item.representedCardID == presentation.id)

        item.invalidate()
        #expect(item.representedCardID == nil)
        #expect(textView.textStorage?.length == 0)
    }

    private static func item(
        text: CommentContent,
        body: DynamicBody,
        attachment: DynamicAttachment?
    ) throws -> DynamicItem {
        DynamicItem(
            id: try #require(DynamicID(rawValue: "555")),
            content: DynamicContent(
                author: DynamicAuthor(memberID: 9, name: "作者"),
                text: text,
                body: body,
                attachment: attachment
            ),
            stats: DynamicStats(forwardCount: 0, commentCount: 5, likeCount: 0, viewerLiked: false)
        )
    }

    /// 卡片按测出的高度放进一个翻转坐标的容器里排好版；点按判定从卡片开始，点的坐标在容器（卡片的父视图）里，与集合视图里一样。
    ///
    /// 不从容器本身判定：没有窗口的根视图把传入的点当成窗口坐标，翻转坐标下会上下颠倒。
    private static func host(
        _ presentation: DynamicCardPresentation,
        rendering: DynamicCardRendering,
        openLink: @escaping (CommentLinkTarget) -> Void = { _ in }
    ) -> (NSView, DynamicCardView) {
        let width: CGFloat = 640
        let height = rendering.layout(of: presentation, width: width).height
        let container = FlippedView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        let card = DynamicCardView(frame: container.bounds)
        container.addSubview(card)
        card.configure(
            presentation: presentation,
            rendering: rendering,
            actions: DynamicCardActions(
                openSpace: { _ in },
                openPlayback: { _ in },
                openLink: openLink,
                openPictures: { _ in },
                setLiked: { _, _ in }
            ),
            hoverDidChange: { _ in },
            activation: {}
        )
        container.layoutSubtreeIfNeeded()
        return (container, card)
    }

    private static func visibleDescendants(of view: NSView) -> [NSView] {
        view.subviews.filter { !$0.isHidden }.flatMap { [$0] + visibleDescendants(of: $0) }
    }

    private static func center(of view: NSView, in container: NSView) -> NSPoint {
        let frame = view.convert(view.bounds, to: container)
        return NSPoint(x: frame.midX, y: frame.midY)
    }

    /// 一段字符排出来的第一块区域的中心，在容器坐标里。
    private static func center(
        ofCharacters range: CommentTextRange,
        in textView: NSTextView,
        container: NSView
    ) throws -> NSPoint {
        let layoutManager = try #require(textView.layoutManager)
        let textContainer = try #require(textView.textContainer)
        layoutManager.ensureLayout(for: textContainer)
        let glyphs = layoutManager.glyphRange(
            forCharacterRange: NSRange(location: range.location, length: range.length),
            actualCharacterRange: nil
        )
        let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        let local = NSPoint(
            x: rect.midX + textView.textContainerOrigin.x,
            y: rect.midY + textView.textContainerOrigin.y
        )
        return textView.convert(local, to: container)
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
