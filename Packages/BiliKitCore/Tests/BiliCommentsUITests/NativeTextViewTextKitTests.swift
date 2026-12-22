import AppKit
import BiliModels
import Synchronization
import Testing

@testable import BiliCommentsUI

/// 正文与侧栏的文本视图一直走 TextKit 2：设内容、排版、算手形指针与点按判断都不会让视图退回 TextKit 1（退回后测量与显示
/// 各走一套排版，测出的高度不再是显示的高度）。
///
/// 首次绘制前已缓存的表情应当直接显示。
@Suite(.timeLimit(.minutes(1)))
struct NativeTextViewTextKitTests: PlaybackSidebarFixtures {
    @Test
    @MainActor
    func emoteCachedAfterConfigurationReplacesPlaceholderBeforeFirstDraw() throws {
        let asset = fixtureAssetReference()
        let cached = Mutex<CGImage?>(nil)
        let loader = StubVideoDetailImageLoader(lookup: { _, purpose in
            purpose == .commentEmote ? cached.withLock { $0 } : nil
        })
        let renderer = NativePlaybackCommentTextRenderer(
            imagePipeline: loader,
            resolveURL: { reference, _ in reference.remoteURL }
        )
        let content = CommentContent(
            message: "[doge]",
            emotes: [
                CommentEmote(
                    text: "[doge]",
                    range: CommentTextRange(location: 0, length: 6),
                    asset: asset,
                    size: .standard
                )
            ]
        )
        let view = NativePlaybackCommentTextView()
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 100)
        let window = NSWindow(
            contentRect: view.frame,
            styleMask: [],
            backing: .buffered,
            defer: false
        )
        window.contentView = view
        defer { view.releaseTextStorage() }
        view.setContent(
            content,
            renderer: renderer,
            scope: NativePlaybackCommentTextScope(
                subject: .video(aid: 1),
                rootID: CommentID(rawValue: 1),
                revision: 1
            ),
            onLayoutChange: { Issue.record("同尺寸表情不应改变行高") }
        )
        let attachment = try #require(
            view.textStorage?.attribute(.attachment, at: 0, effectiveRange: nil)
                as? NSTextAttachment
        )
        let placeholder = try #require(attachment.image)
        let image = try #require(
            NSImage(systemSymbolName: "face.smiling", accessibilityDescription: nil)?
                .cgImage(forProposedRect: nil, context: nil, hints: nil)
        )
        // 同一个主线程回合内模拟后台预取完成，异步加载任务还没有机会写回。
        cached.withLock { $0 = image }
        view.viewWillDraw()
        #expect(attachment.image != nil && attachment.image !== placeholder)
    }

    @Test
    @MainActor
    func commentAndSidebarTextViewsStayOnTextKit2() {
        let message = "看 BV17x411w7KC 的这一段"
        let range = (message as NSString).range(of: "BV17x411w7KC")
        let content = CommentContent(
            message: message,
            links: [
                CommentLink(
                    range: CommentTextRange(location: range.location, length: range.length),
                    target: .video(bvid: "BV17x411w7KC", page: nil, startSeconds: nil)
                )
            ]
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let comment = NativePlaybackCommentTextView()
        comment.frame = NSRect(x: 0, y: 0, width: 300, height: 120)
        comment.maximumLines = 2
        comment.hitsOnlyLinks = true
        comment.setContent(
            content,
            renderer: makeCommentTextRenderer(),
            scope: NativePlaybackCommentTextScope(
                subject: .video(aid: 1),
                rootID: CommentID(rawValue: 1),
                revision: 1
            ),
            onLayoutChange: {}
        )
        let sidebar = NativePlaybackSidebarReadOnlyTextView(font: .systemFont(ofSize: 13))
        sidebar.frame = NSRect(x: 0, y: 150, width: 300, height: 120)
        sidebar.setText(
            NativePlaybackSidebarLinkedText(
                text: message,
                links: content.links,
                timestampLimits: nil
            ),
            font: .systemFont(ofSize: 13),
            color: .labelColor,
            maximumLines: 3
        )
        window.contentView?.addSubview(comment)
        window.contentView?.addSubview(sidebar)

        window.contentView?.layoutSubtreeIfNeeded()
        comment.resetCursorRects()
        _ = comment.hitTest(NSPoint(x: 10, y: 10))
        sidebar.resetCursorRects()

        #expect(comment.textLayoutManager != nil)
        #expect(sidebar.textLayoutManager != nil)
    }

    /// 折叠到五行的文字（侧栏简介；动态卡片正文用评论文本视图）随滚动从可见区顶部一点点移出去再滚回来，排好的文字一直
    /// 在视图里：不会整段落到视图下方、只剩一块空白。
    ///
    /// 第四段占两行时五行在第四段就用完，第五段从没排过；修复前视图刚移出顶部时，交给 TextKit 2 的可见区落在视图底边
    /// 以下，整段文字被排到可见区起点，之后每次滚动再往下挪。
    @Test(arguments: ["侧栏简介", "动态正文"])
    @MainActor
    func collapsedTextStaysInsideTheViewWhenScrollingOutOfTheTop(view kind: String) throws {
        let text =
            "恐怖，AI自动设计程序，一镜到底，"
            + "大家来帮忙review一下，这个项目到底怎么样呢大家觉得？\n\n"
            + "项目地址见评论区置顶。\n"
            + "用到的工具：编辑器、终端、浏览器、录屏软件，以及一些自己写的脚本，整个过程没有剪辑，全部一镜到底录下来的，"
            + "中间遇到的问题也都原样保留在视频里，大家可以看看。\n"
            + String(repeating: "这里是很长的一段说明，介绍视频里每一步做了什么、为什么这样做、遇到了哪些问题。", count: 4)
        let width: CGFloat = 604
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        let document = FlippedView(frame: NSRect(x: 0, y: 0, width: 640, height: 4_000))
        scrollView.documentView = document
        window.contentView = scrollView

        let textView: NSTextView
        let height: CGFloat
        if kind == "侧栏简介" {
            let font = NSFont.preferredFont(forTextStyle: .callout)
            let sidebar = NativePlaybackSidebarReadOnlyTextView(font: font)
            sidebar.setText(
                NativePlaybackSidebarLinkedText(text: text, links: [], timestampLimits: nil),
                font: font,
                color: .labelColor,
                maximumLines: 5
            )
            textView = sidebar
            height = NativePlaybackSidebarTextLayout.height(
                text,
                width: width,
                font: font,
                maximumLines: 5
            )
        } else {
            let renderer = makeCommentTextRenderer()
            let content = CommentContent(message: text)
            let scope = NativePlaybackCommentTextScope(
                subject: .video(aid: 1),
                rootID: CommentID(rawValue: 1),
                revision: 1
            )
            let comment = NativePlaybackCommentTextView()
            comment.maximumLines = 5
            comment.setContent(content, renderer: renderer, scope: scope, onLayoutChange: {})
            textView = comment
            height =
                renderer.measurement(content, width: width, maximumLines: 5, scope: scope)
                .height
        }
        document.addSubview(textView)
        textView.frame = NSRect(x: 16, y: 100, width: width, height: height)
        window.orderFrontRegardless()
        window.displayIfNeeded()
        let manager = try #require(textView.textLayoutManager)

        func scroll(to y: CGFloat) {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        /// 已排好、带行的片段有没有起点落在视图高度之外的。
        func hasLineOutsideTheView() -> Bool {
            var outside = false
            manager.enumerateTextLayoutFragments(
                from: manager.documentRange.location,
                options: []
            ) {
                if $0.state == .layoutAvailable, !$0.textLineFragments.isEmpty,
                    $0.layoutFragmentFrame.minY >= height
                {
                    outside = true
                }
                return !outside
            }
            return outside
        }

        // 每步 8pt，与触控板滚动的步长同一量级；跨过视图底边移出可见区顶部的那几步才会触发。
        var firstMisplacedOffset: CGFloat?
        var y: CGFloat = 0
        while y < 300 {
            y += 8
            scroll(to: y)
            if firstMisplacedOffset == nil, hasLineOutsideTheView() { firstMisplacedOffset = y }
        }
        while y > 0 {
            y -= 8
            scroll(to: y)
        }
        #expect(firstMisplacedOffset == nil)
        #expect(!hasLineOutsideTheView())
    }
}

/// 与集合视图一致的自上而下坐标。
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
