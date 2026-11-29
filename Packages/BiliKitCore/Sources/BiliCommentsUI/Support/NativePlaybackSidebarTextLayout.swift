import AppKit

/// 侧栏文字的测量与段落样式：测量与显示共用同一段落样式（按字符换行，限行时尾部截断），保证测出的高度与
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

    static func singleLineWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    static var paragraphStyle: NSParagraphStyle {
        paragraphStyle(maximumLines: nil)
    }

    static func paragraphStyle(maximumLines: Int?) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = maximumLines == nil ? .byCharWrapping : .byTruncatingTail
        return style
    }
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
        container.lineBreakMode = maximumLines == nil ? .byCharWrapping : .byTruncatingTail
        storage.setAttributedString(
            NSAttributedString(
                string: text,
                attributes: [
                    .font: font,
                    .paragraphStyle: NativePlaybackSidebarTextLayout.paragraphStyle(
                        maximumLines: maximumLines
                    )
                ]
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
            ? .byCharWrapping : NativePlaybackSidebarTextLayout.truncatingLineBreakMode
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
