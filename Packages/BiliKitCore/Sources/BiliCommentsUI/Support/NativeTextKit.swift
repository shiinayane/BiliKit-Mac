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
