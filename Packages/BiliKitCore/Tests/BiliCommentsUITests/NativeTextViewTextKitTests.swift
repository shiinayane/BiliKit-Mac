import AppKit
import BiliModels
import Testing

@testable import BiliCommentsUI

/// 正文与侧栏的文本视图一直走 TextKit 2：设内容、排版、算手形指针与点按判断都不会让视图退回 TextKit 1（退回后测量与显示
/// 各走一套排版，测出的高度不再是显示的高度）。
@Suite(.timeLimit(.minutes(1)))
struct NativeTextViewTextKitTests: PlaybackSidebarFixtures {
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
}
