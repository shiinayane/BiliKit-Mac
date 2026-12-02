import AppKit

/// 侧栏、评论、动态与专栏文字共用的 TextKit 2 小工具：建一套文本对象，在 `NSRange` 与 `NSTextRange` 之间换算，取一段
/// 文字的排版框。
///
/// 不碰 `NSTextView.layoutManager`：访问它会让文本视图不可逆地退回 TextKit 1（系统行为，文档写明）。
@MainActor
package enum NativeTextKit {
    /// 一个新的文本容器，已经挂上自己的内容存储与布局管理器；行片段没有内边距。
    package static func makeContainer(size: NSSize = .zero) -> NSTextContainer {
        let contentStorage = NSTextContentStorage()
        let layoutManager = NSTextLayoutManager()
        contentStorage.addTextLayoutManager(layoutManager)
        let container = NSTextContainer(size: size)
        container.lineFragmentPadding = 0
        layoutManager.textContainer = container
        return container
    }

    /// 嵌在滚动内容里的文本视图交给 TextKit 2 的可见区：系统给的可见区只取 `bounds` 里露出的部分，完全没露出时为空。
    ///
    /// 评论正文与侧栏只读文字由 `viewportBounds(for:)` 调用。这些视图自己不滚动，高度就是排版高度；系统默认的可见区不按
    /// 视图自身裁剪，视图从滚动视图顶部移出去时它落在视图底边以下却不为空。限行后排不到的尾段只有估算位置，TextKit 2 会把
    /// 整段文字排到这块可见区的起点、之后每次滚动再往下挪，视图里只剩空白，直到排版失效（改宽、换内容）才恢复（本机
    /// macOS 27 实测，文档没写）。
    package static func viewportBounds(_ proposed: CGRect, clippedTo bounds: CGRect) -> CGRect {
        let shown = proposed.intersection(bounds)
        return shown.isNull ? .zero : shown
    }

    /// `range`（UTF-16 偏移）对应的文本范围；越界时为 nil。
    package static func textRange(
        _ range: NSRange,
        in layoutManager: NSTextLayoutManager
    ) -> NSTextRange? {
        guard let content = layoutManager.textContentManager else { return nil }
        let documentStart = content.documentRange.location
        guard
            let start = content.location(documentStart, offsetBy: range.location),
            let end = content.location(start, offsetBy: range.length)
        else { return nil }
        return NSTextRange(location: start, end: end)
    }

    /// 文本位置的 UTF-16 偏移。
    package static func offset(
        of location: any NSTextLocation,
        in layoutManager: NSTextLayoutManager
    ) -> Int? {
        guard let content = layoutManager.textContentManager else { return nil }
        return content.offset(from: content.documentRange.location, to: location)
    }

    /// `range` 的各段排版框（容器坐标），按需排版；跨行的文字每行一个框。
    package static func segmentFrames(
        for range: NSRange,
        in layoutManager: NSTextLayoutManager
    ) -> [CGRect] {
        guard let textRange = textRange(range, in: layoutManager) else { return [] }
        var frames: [CGRect] = []
        layoutManager.enumerateTextSegments(
            in: textRange,
            type: .standard,
            options: []
        ) { _, frame, _, _ in
            if !frame.isEmpty { frames.append(frame) }
            return true
        }
        return frames
    }

    /// 整篇排完后的总行数。
    package static func lineCount(in layoutManager: NSTextLayoutManager) -> Int {
        var count = 0
        layoutManager.enumerateTextLayoutFragments(
            from: layoutManager.documentRange.location,
            options: [.ensuresLayout]
        ) { fragment in
            count += fragment.textLineFragments.count
            return true
        }
        return count
    }
}
