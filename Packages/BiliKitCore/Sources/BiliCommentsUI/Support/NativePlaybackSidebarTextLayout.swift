import AppKit

/// 侧栏文字的测量与段落样式：测量与显示共用同一段落样式（按词换行，限行时尾部截断），保证测出的高度与
/// 显示一致。
@MainActor
package enum NativePlaybackSidebarTextLayout {
    private static let measurer = NativePlaybackSidebarTextMeasurer()

    package static func height(
        _ text: String,
        width: CGFloat,
        font: NSFont,
        maximumLines: Int? = nil
    ) -> CGFloat {
        measurer.height(
            text,
            width: width,
            font: font,
            maximumLines: maximumLines
        )
    }

    package static func height(
        _ attributedText: NSAttributedString,
        width: CGFloat
    ) -> CGFloat {
        measurer.measure(attributedText, width: width, maximumLines: nil).height
    }

    /// 富文本在 `width` 下至多 `maximumLines` 行（nil 为不限）的高度与是否被截断。
    ///
    /// 限行时最后一行尾部截断（`truncatingLineBreakMode`），与 `NativePlaybackCommentTextView` 设了行数上限时的
    /// 文本容器同一设置。
    package static func measure(
        _ attributedText: NSAttributedString,
        width: CGFloat,
        maximumLines: Int?
    ) -> NativePlaybackCommentTextMeasurement {
        measurer.measure(attributedText, width: width, maximumLines: maximumLines)
    }

    /// 限行的文本容器在最后一行的截断方式；测量与文本视图共用。
    static let truncatingLineBreakMode = NSLineBreakMode.byTruncatingTail

    /// 不限行时的换行方式（评论、动态正文与侧栏文字）；测量、段落样式与文本容器共用。
    ///
    /// 按词而不按字：中文每个字之间本来都能换行，排出来与按字相同；英文单词、版本号与网址不从中间拆开（网址在 `/`
    /// 处断），系统的行首行尾规则也只在按词时生效，「，。？」不出现在行首、「《「」不留在行尾。超过一行宽的长词仍在
    /// 行内断开，不溢出。代价是英文多的段落右边缘参差。
    static let wrappingLineBreakMode = NSLineBreakMode.byWordWrapping

    static func singleLineWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    static var paragraphStyle: NSParagraphStyle {
        paragraphStyle(maximumLines: nil)
    }

    static func paragraphStyle(maximumLines: Int?) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = maximumLines == nil ? wrappingLineBreakMode : truncatingLineBreakMode
        return style
    }

    /// 纯文字的侧栏富文本：文本视图显示（`NativePlaybackSidebarReadOnlyTextView.setText`）与按字符串测高共用，
    /// 两边的换行一致。
    static func attributedText(
        _ text: String,
        font: NSFont,
        color: NSColor,
        maximumLines: Int?
    ) -> NSMutableAttributedString {
        let attributed = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraphStyle(maximumLines: maximumLines)
            ]
        )
        keepOpeningBracketsWhole(in: attributed)
        return attributed
    }

    /// 给开括号单独设 `kern` 为 0，系统就不在行首裁掉它前半个字宽。
    ///
    /// 依赖的系统行为（本机 macOS 27 实测，文档没写）：TextKit 1 会自动裁掉行首开括号前面的空白，而我们的文本容器
    /// 没有行片段内边距，被裁的字形画出去一截、盖住下一个字（「《上」叠在一起）。显式的 `kern` 让这个字形退出自动
    /// 调整；只设在括号上，中文与西文之间系统自动加的间距照常。显示文字的文本视图与测量都要经过这里（侧栏纯文字经
    /// `attributedText`，评论、动态与专栏正文经 `NativePlaybackCommentTextRenderer.render`），换行位置才一致。已经带
    /// `kern` 的字不动。
    package static func keepOpeningBracketsWhole(in text: NSMutableAttributedString) {
        let string = text.string as NSString
        for index in 0..<string.length where openingBrackets.contains(string.character(at: index)) {
            guard text.attribute(.kern, at: index, effectiveRange: nil) == nil else { continue }
            text.addAttribute(.kern, value: 0, range: NSRange(location: index, length: 1))
        }
    }

    /// 会被系统在行首裁掉前半宽的开括号与开引号。
    private static let openingBrackets = Set("《〈「『【〔〖〘〚（［｛“‘".utf16)
}

/// 复用同一套 TextKit 对象测量文字高度，不为每次测量新建；只在主线程使用。
@MainActor
private final class NativePlaybackSidebarTextMeasurer {
    private let storage = NSTextStorage()
    private let manager = NSLayoutManager()
    private let container = NSTextContainer(size: .zero)

    init() {
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        container.lineFragmentPadding = 0
    }

    func height(
        _ text: String,
        width: CGFloat,
        font: NSFont,
        maximumLines: Int?
    ) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        container.containerSize = NSSize(
            width: max(1, width),
            height: .greatestFiniteMagnitude
        )
        container.maximumNumberOfLines = maximumLines ?? 0
        container.lineBreakMode =
            maximumLines == nil
            ? NativePlaybackSidebarTextLayout.wrappingLineBreakMode
            : NativePlaybackSidebarTextLayout.truncatingLineBreakMode
        storage.setAttributedString(
            NativePlaybackSidebarTextLayout.attributedText(
                text,
                font: font,
                color: .labelColor,
                maximumLines: maximumLines
            )
        )
        manager.ensureLayout(for: container)
        return ceil(manager.usedRect(for: container).height)
    }

    /// 截断判断：排进容器的字形没有覆盖全部字形（后面的行被丢掉），或最后一行自己被尾部截断。
    func measure(
        _ attributedText: NSAttributedString,
        width: CGFloat,
        maximumLines: Int?
    ) -> NativePlaybackCommentTextMeasurement {
        guard attributedText.length > 0 else {
            return NativePlaybackCommentTextMeasurement(height: 0, isTruncated: false)
        }
        container.containerSize = NSSize(
            width: max(1, width),
            height: .greatestFiniteMagnitude
        )
        container.maximumNumberOfLines = maximumLines ?? 0
        container.lineBreakMode =
            maximumLines == nil
            ? NativePlaybackSidebarTextLayout.wrappingLineBreakMode
            : NativePlaybackSidebarTextLayout.truncatingLineBreakMode
        storage.setAttributedString(attributedText)
        manager.ensureLayout(for: container)
        let height = ceil(manager.usedRect(for: container).height)
        guard maximumLines != nil else {
            return NativePlaybackCommentTextMeasurement(height: height, isTruncated: false)
        }
        let laidOut = manager.glyphRange(for: container)
        let lastLineTruncation =
            laidOut.length > 0
            ? manager.truncatedGlyphRange(inLineFragmentForGlyphAt: NSMaxRange(laidOut) - 1)
            : NSRange(location: NSNotFound, length: 0)
        return NativePlaybackCommentTextMeasurement(
            height: height,
            isTruncated: NSMaxRange(laidOut) < manager.numberOfGlyphs
                || lastLineTruncation.location != NSNotFound
        )
    }
}
