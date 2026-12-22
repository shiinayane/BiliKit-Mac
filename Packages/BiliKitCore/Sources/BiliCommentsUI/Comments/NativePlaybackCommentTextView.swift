import AppKit
import BiliModels

/// 评论正文：可选择、不可编辑的 `NSTextView`（TextKit 2，见 `NativeTextKit`），显示渲染器给出的富文本，点击链接（含链接前的
/// 图标附件）交给 `onOpenLink`。
///
/// 拥有表情与链接图标的加载 Task 与它的代次 `renderGeneration`：每次渲染或释放时递增并取消在途加载；加载结果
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
            // 改容器的行数上限不保证让 TextKit 2 重排已有的内容（只换行数、不换文字的情形，如动态详情与列表复用卡片）。
            if let textLayoutManager {
                textLayoutManager.invalidateLayout(for: textLayoutManager.documentRange)
            }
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
    // 仅保留本次正文未完成的附件。首次绘制前复查一次，复用或释放时丢弃，避免滚动重绘反复查缓存。
    private var pendingAttachments:
        [NativePlaybackCommentTextRenderer.PendingAsset: [NSTextAttachment]] = [:]
    private var checkBeforeDrawing = false

    private var linkTargets: [CommentLinkTarget] = []

    package init() {
        let container = NativeTextKit.makeContainer()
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

    /// 可见区只取视图自身范围，见 `NativeTextKit.viewportBounds(_:clippedTo:)`。
    package override func viewportBounds(
        for textViewportLayoutController: NSTextViewportLayoutController
    ) -> CGRect {
        NativeTextKit.viewportBounds(
            super.viewportBounds(for: textViewportLayoutController),
            clippedTo: bounds
        )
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
        for rect in linkFrames() {
            addCursorRect(rect, cursor: .pointingHand)
        }
    }

    /// `point` 在父视图坐标里；落在某段链接（含链接前的图标）的排版框内时为 true。
    private func hasLink(atSuperviewPoint point: NSPoint) -> Bool {
        let local = convert(point, from: superview)
        return linkFrames().contains { $0.contains(local) }
    }

    /// 各段链接的排版框（本视图坐标）；点按判断与手形指针共用这一份，两者落在同一片区域。
    private func linkFrames() -> [CGRect] {
        guard let textLayoutManager, let textStorage, textStorage.length > 0 else { return [] }
        let origin = textContainerOrigin
        var frames: [CGRect] = []
        textStorage.enumerateAttribute(
            .link,
            in: NSRange(location: 0, length: textStorage.length)
        ) { value, range, _ in
            guard value != nil else { return }
            frames += NativeTextKit.segmentFrames(for: range, in: textLayoutManager)
                .map { $0.offsetBy(dx: origin.x, dy: origin.y) }
        }
        return frames
    }

    package func setContent(
        _ content: CommentContent,
        renderer: NativePlaybackCommentTextRenderer,
        scope: NativePlaybackCommentTextScope,
        onLayoutChange: @escaping () -> Void
    ) {
        self.content = content
        self.renderer = renderer
        self.scope = scope
        self.onLayoutChange = onLayoutChange
        applyContent()
    }

    package override func viewWillDraw() {
        defer { super.viewWillDraw() }
        guard checkBeforeDrawing, let renderer, !visibleRect.isEmpty else { return }
        checkBeforeDrawing = false
        let previousCount = pendingAttachments.count
        for (asset, attachments) in pendingAttachments
        where renderer.applyCached(asset, to: attachments) {
            pendingAttachments[asset] = nil
        }
        guard pendingAttachments.count < previousCount else { return }
        if pendingAttachments.isEmpty {
            renderTask?.cancel()
            renderTask = nil
        }
        invalidateAttachmentLayout()
    }

    // 附件换了图、尺寸不变：只设 needsDisplay 不一定重画附件，先让排版失效（TextKit 2 实测）。
    private func invalidateAttachmentLayout() {
        if let textLayoutManager {
            textLayoutManager.invalidateLayout(for: textLayoutManager.documentRange)
        }
    }

    private func applyContent() {
        guard let content, let renderer, let scope else { return }
        cancelLoads()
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
        guard let renderer, let scheduledScope = scope,
            !rendered.pendingAssets.isEmpty
        else { return }
        for asset in rendered.pendingAssets {
            pendingAttachments[asset] = rendered.attachments[asset.reference] ?? []
        }
        checkBeforeDrawing = true
        let generation = renderGeneration
        let assets = rendered.pendingAssets
        renderTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let results = await withTaskGroup(
                of: (
                    NativePlaybackCommentTextRenderer.PendingAsset,
                    VideoDetailImage?
                ).self
            ) { group in
                for pending in assets {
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

            self.checkBeforeDrawing = false
            var hasFailure = false
            for (pending, result) in results {
                // 同一条正文可能只有部分表情赶上首帧，迟到的结果不能覆盖它们或将其标为失败。
                guard let attachments = self.pendingAttachments.removeValue(forKey: pending) else {
                    continue
                }
                if let result {
                    renderer.apply(result, to: attachments)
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
                invalidateAttachmentLayout()
                needsDisplay = true
            }
        }
    }

    private func cancelLoads() {
        renderGeneration &+= 1
        renderTask?.cancel()
        renderTask = nil
        pendingAttachments.removeAll()
        checkBeforeDrawing = false
    }

    package func releaseTextStorage() {
        cancelLoads()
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
