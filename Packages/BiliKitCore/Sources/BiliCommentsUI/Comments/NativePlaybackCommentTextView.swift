import AppKit
import BiliModels

/// 评论正文：可选择、不可编辑的 `NSTextView`，显示渲染器给出的富文本，点击链接（含链接前的图标附件）交给
/// `onOpenLink`。
///
/// 拥有表情与链接图标的加载 Task 与它的代次 `renderGeneration`：每次设置内容或释放时递增并取消在途加载；加载结果
/// 只在代次与渲染作用域都仍相同时写回附件。有附件加载失败时重新渲染（失败的改回原文）并通知行高变化。
///
/// 动态卡片（BiliLibraryFeature）也用它显示正文：`maximumLines` 限制行数（测量经渲染器的 `measurement`，同一行数上限），
/// `hitsOnlyLinks` 让链接以外的点按落到下面的卡片上（点卡片正文打开动态，不选择文字）。
@MainActor
package final class NativePlaybackCommentTextView: NSTextView, NSTextViewDelegate {
    package var onOpenLink: ((CommentLinkTarget) -> Void)?
    /// 至多显示的行数，最后一行尾部截断；nil 为不限（评论）。
    package var maximumLines: Int? {
        didSet {
            guard maximumLines != oldValue, let textContainer else { return }
            textContainer.maximumNumberOfLines = maximumLines ?? 0
            textContainer.lineBreakMode =
                maximumLines == nil
                ? NativePlaybackSidebarTextLayout.wrappingLineBreakMode
                : NativePlaybackSidebarTextLayout.truncatingLineBreakMode
        }
    }
    /// 为 true 时只有链接（含链接前的图标）接收鼠标，其余位置的点按交给下面的视图；评论正文为 false，可以选择文字。
    package var hitsOnlyLinks = false {
        didSet {
            guard hitsOnlyLinks != oldValue else { return }
            window?.invalidateCursorRects(for: self)
            if hitsOnlyLinks { selectedRanges = [NSValue(range: NSRange(location: 0, length: 0))] }
        }
    }
    private var content: CommentContent?
    private var renderer: NativePlaybackCommentTextRenderer?
    private var scope: NativePlaybackCommentTextScope?
    private var onLayoutChange: (() -> Void)?
    private var renderGeneration: UInt64 = 0
    private var renderTask: Task<Void, Never>?
    private var linkTargets: [CommentLinkTarget] = []

    package init() {
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: .zero)
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        container.heightTracksTextView = false
        super.init(frame: .zero, textContainer: container)
        delegate = self
        drawsBackground = false
        isEditable = false
        isSelectable = true
        isRichText = true
        isHorizontallyResizable = false
        isVerticallyResizable = false
        textContainerInset = .zero
        NativePlaybackTextLinks.configure(self)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { nil }

    package override func layout() {
        textContainer?.containerSize = NSSize(
            width: max(1, bounds.width),
            height: .greatestFiniteMagnitude
        )
        super.layout()
    }

    package override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        guard hitsOnlyLinks else { return hit }
        return hasLink(atSuperviewPoint: point) ? hit : nil
    }

    /// 只接收链接的点按时，指针也只在链接上变成手形：可选择的文本视图默认给整块加 I 形光标，而这里点正文是打开卡片、
    /// 不是选择文字。
    package override func resetCursorRects() {
        guard hitsOnlyLinks else { return super.resetCursorRects() }
        guard let layoutManager, let textContainer, let textStorage else { return }
        let origin = textContainerOrigin
        textStorage.enumerateAttribute(
            .link,
            in: NSRange(location: 0, length: textStorage.length)
        ) { value, range, _ in
            guard value != nil else { return }
            let glyphs = layoutManager.glyphRange(
                forCharacterRange: range,
                actualCharacterRange: nil
            )
            layoutManager.enumerateEnclosingRects(
                forGlyphRange: glyphs,
                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                in: textContainer
            ) { rect, _ in
                self.addCursorRect(rect.offsetBy(dx: origin.x, dy: origin.y), cursor: .pointingHand)
            }
        }
    }

    /// `point` 在父视图坐标里；落在某个字形的排版框内且那个字符带链接时为 true。
    private func hasLink(atSuperviewPoint point: NSPoint) -> Bool {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0
        else { return false }
        let local = convert(point, from: superview)
        let location = NSPoint(
            x: local.x - textContainerOrigin.x,
            y: local.y - textContainerOrigin.y
        )
        var fraction: CGFloat = 0
        let glyph = layoutManager.glyphIndex(
            for: location,
            in: textContainer,
            fractionOfDistanceThroughGlyph: &fraction
        )
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyph, length: 1),
            in: textContainer
        )
        guard glyphRect.contains(location) else { return false }
        let character = layoutManager.characterIndexForGlyph(at: glyph)
        guard character < textStorage.length else { return false }
        return textStorage.attribute(.link, at: character, effectiveRange: nil) != nil
    }

    package func setContent(
        _ content: CommentContent,
        renderer: NativePlaybackCommentTextRenderer,
        scope: NativePlaybackCommentTextScope,
        onLayoutChange: @escaping () -> Void
    ) {
        renderGeneration &+= 1
        renderTask?.cancel()
        self.content = content
        self.renderer = renderer
        self.scope = scope
        self.onLayoutChange = onLayoutChange
        applyContent()
    }

    private func applyContent() {
        guard let content, let renderer, let scope else { return }
        let previousSelections = selectedRanges
        let rendered = renderer.render(content, scope: scope)
        textStorage?.setAttributedString(rendered.attributedString)
        linkTargets = rendered.linkTargets
        selectedRanges = NativePlaybackSidebarReadOnlyTextView.clampedSelections(
            previousSelections,
            textLength: rendered.attributedString.length
        )
        setAccessibilityLabel(rendered.accessibilityText)
        if hitsOnlyLinks { window?.invalidateCursorRects(for: self) }
        scheduleLoads(rendered)
    }

    private func scheduleLoads(
        _ rendered: NativePlaybackCommentTextRenderer.RenderedText
    ) {
        renderTask?.cancel()
        guard let renderer, let scheduledScope = scope,
            !rendered.pendingAssets.isEmpty
        else {
            renderTask = nil
            return
        }
        let generation = renderGeneration
        renderTask = Task { [weak self] in
            let results = await withTaskGroup(
                of: (
                    NativePlaybackCommentTextRenderer.PendingAsset,
                    VideoDetailImage?
                ).self
            ) { group in
                for pending in rendered.pendingAssets {
                    group.addTask {
                        (pending, await renderer.load(pending))
                    }
                }
                var values:
                    [(
                        NativePlaybackCommentTextRenderer.PendingAsset,
                        VideoDetailImage?
                    )] = []
                for await value in group { values.append(value) }
                return values
            }
            guard !Task.isCancelled,
                let self,
                generation == self.renderGeneration,
                self.scope == scheduledScope
            else { return }

            var hasFailure = false
            for (pending, result) in results {
                if let result {
                    renderer.apply(
                        result,
                        to: rendered.attachments[pending.reference] ?? []
                    )
                } else if renderer.markUnavailable(
                    pending.reference,
                    in: scheduledScope
                ) {
                    hasFailure = true
                }
            }
            if hasFailure {
                applyContent()
                onLayoutChange?()
            } else {
                layoutManager?.invalidateDisplay(
                    forCharacterRange: NSRange(
                        location: 0,
                        length: textStorage?.length ?? 0
                    )
                )
                needsDisplay = true
            }
        }
    }

    package func releaseTextStorage() {
        renderGeneration &+= 1
        renderTask?.cancel()
        renderTask = nil
        content = nil
        renderer = nil
        scope = nil
        onLayoutChange = nil
        linkTargets.removeAll(keepingCapacity: false)
        textStorage?.setAttributedString(NSAttributedString(string: ""))
    }

    package func reset() {
        onOpenLink = nil
        releaseTextStorage()
    }

    package func textView(
        _ textView: NSTextView,
        clickedOnLink link: Any,
        at charIndex: Int
    ) -> Bool {
        guard let target = NativePlaybackTextLinks.target(for: link, in: linkTargets) else {
            return true
        }
        onOpenLink?(target)
        return true
    }

    /// 链接前的图标是图片附件，点它时系统走附件点击而不是链接点击；读出同一个链接值，与点标题走同一条路径。
    package func textView(
        _ textView: NSTextView,
        clickedOn cell: any NSTextAttachmentCellProtocol,
        in cellFrame: NSRect,
        at charIndex: Int
    ) {
        guard let textStorage, charIndex >= 0, charIndex < textStorage.length,
            let link = textStorage.attribute(.link, at: charIndex, effectiveRange: nil)
        else { return }
        _ = self.textView(textView, clickedOnLink: link, at: charIndex)
    }
}
