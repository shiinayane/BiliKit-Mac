import AppKit
import BiliApplication
import BiliModels

/// 只读侧栏文字与其中的链接；时间戳是否可点取决于 `timestampLimits`。
package struct NativePlaybackSidebarLinkedText: Equatable {
    package let text: String
    package let links: [CommentLink]
    package let timestampLimits: TimestampSeekLimits?

    package init(text: String, links: [CommentLink], timestampLimits: TimestampSeekLimits?) {
        self.text = text
        self.links = links
        self.timestampLimits = timestampLimits
    }
}

/// 侧栏里只读、可选中的文字（TextKit 2，见 `NativeTextKit`）；链接点击经 `onOpenLink` 交出，与评论正文同一套链接值。
@MainActor
package final class NativePlaybackSidebarReadOnlyTextView: NSTextView, NSTextViewDelegate {
    package var onOpenLink: ((CommentLinkTarget) -> Void)?
    private var linkTargets: [CommentLinkTarget] = []

    package init(font: NSFont, color: NSColor = .labelColor) {
        let container = NativeTextKit.makeContainer(
            size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        )
        container.widthTracksTextView = true
        container.heightTracksTextView = false
        super.init(frame: .zero, textContainer: container)
        drawsBackground = false
        isEditable = false
        isSelectable = true
        isRichText = true
        isHorizontallyResizable = false
        isVerticallyResizable = false
        textContainerInset = .zero
        delegate = self
        NativePlaybackTextLinks.configure(self)
        typingAttributes = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: NativePlaybackSidebarTextLayout.paragraphStyle
        ]
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        nil
    }

    package override func layout() {
        textContainer?.containerSize = NSSize(
            width: max(1, bounds.width),
            height: CGFloat.greatestFiniteMagnitude
        )
        super.layout()
    }

    /// 可见区只取视图自身范围，见 `NativeTextKit.viewportBounds(_:clippedTo:)`。
    package override func viewportBounds(
        for textViewportLayoutController: NSTextViewportLayoutController
    ) -> CGRect {
        NativeTextKit.viewportBounds(
            super.viewportBounds(for: textViewportLayoutController),
            clippedTo: bounds
        )
    }

    /// 链接只改颜色、不改字形，行高测量用纯文字即可。
    package func setText(
        _ text: NativePlaybackSidebarLinkedText,
        font: NSFont,
        color: NSColor,
        maximumLines: Int? = nil
    ) {
        let previousSelections = selectedRanges
        textContainer?.maximumNumberOfLines = maximumLines ?? 0
        textContainer?.lineBreakMode =
            maximumLines == nil
            ? NativePlaybackSidebarTextLayout.wrappingLineBreakMode
            : NativePlaybackSidebarTextLayout.truncatingLineBreakMode
        let attributed = NativePlaybackSidebarTextLayout.attributedText(
            text.text,
            font: font,
            color: color
        )
        let applied = NativePlaybackTextLinks.apply(
            text.links,
            to: attributed,
            timestampLimits: text.timestampLimits
        )
        linkTargets = applied.targets
        textStorage?.setAttributedString(attributed)
        selectedRanges = Self.clampedSelections(
            previousSelections,
            textLength: attributed.length
        )
    }

    package func textView(
        _ textView: NSTextView,
        clickedOnLink link: Any,
        at charIndex: Int
    ) -> Bool {
        if let target = NativePlaybackTextLinks.target(for: link, in: linkTargets) {
            onOpenLink?(target)
        }
        return true
    }

    static func clampedSelections(
        _ selections: [NSValue],
        textLength: Int
    ) -> [NSValue] {
        selections.map { value in
            let range = value.rangeValue
            let location = min(range.location, textLength)
            return NSValue(
                range: NSRange(
                    location: location,
                    length: min(range.length, textLength - location)
                )
            )
        }
    }
}
