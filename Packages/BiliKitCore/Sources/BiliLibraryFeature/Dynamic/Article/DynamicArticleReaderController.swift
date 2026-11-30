import AppKit
import BiliCommentsUI
import BiliModels
import BiliVideoCollectionUI

/// 专栏阅读栏的 AppKit 部分：一个只读、可选择的 `NSTextView` 整篇显示 `DynamicArticleDocument`，栏宽限在阅读宽度、在视口里居中。
///
/// 用 AppKit 而不用 SwiftUI `Text`：长文要跨段选择、复制，图片与表情是附件，链接要走评论的链接路由（理由同
/// ARCHITECTURE「原生 AppKit 集合视图」里评论正文的 `NSTextView`）。
///
/// 拥有滚动视图、文本视图、盖在图片附件上的显示层（`pictureViews`）、表情的加载 Task（`loads`）、图片的加载 Task
/// （`pictureLoads`，按图片序号）与滚动观察。每次重排（换文章、改字号、栏宽变化）先取消在途加载、撤下旧显示层，再按新
/// 文档建显示层；显示层的位置在文本排版完成时（布局管理器的 delegate 回调，含拖动改窗口大小时的重新折行）按附件所在的
/// 字形摆放。图片按视野取（`updatePictureLoads`，摆放后与滚动时）：长文一打开就把全部图片一起下载会互相抢带宽，首屏的
/// 图反而晚到，专栏里的动图一张就有一两 MiB；离开视野很远的图撤下以释放解码后的图，回来时重新取（缓存命中当帧上图）。`tearDown` 由 SwiftUI 包装在拆除时调用一次，取消
/// 加载、清掉回调与 delegate，之后的 `update` 直接返回。只在主线程使用。改字号或栏宽时按视野顶端的那个字恢复位置：同一篇的
/// 文字不变，只是排版变了。
@MainActor
final class DynamicArticleReaderController: NSObject, NSTextViewDelegate, NSLayoutManagerDelegate {
    /// 一次排版的输入；相同时 `update` 不重排。
    struct Inputs: Equatable {
        let article: DynamicArticle
        let title: String?
        let byline: String
        let bodySize: CGFloat
    }

    let rootView = DynamicArticleReaderRootView()
    private let rendering: DynamicCardRendering
    private var inputs: Inputs?
    /// 排版时用的栏宽；视口变宽变窄跨过它时重排（图片按栏宽定尺寸）。
    private var laidOutColumn: CGFloat?
    private var document: DynamicArticleDocument?
    /// 与 `document.pictures` 一一对应。
    private var pictureViews: [DynamicArticlePictureView] = []
    private var loads: [Task<Void, Never>] = []
    private var pictureLoads: [Int: Task<Void, Never>] = [:]
    /// 这一次排版里没取到的图（序号）：滚动时不反复重试，重排（改字号、栏宽、换文章）时清空。
    private var failedPictures: Set<Int> = []
    private var scrollObservers = NativeVideoNotificationObservers()
    private var onOpenLink: ((CommentLinkTarget) -> Void)?
    private var onOpenPictures: ((NativePlaybackCommentPictureGallery) -> Void)?
    private var isTornDown = false

    init(rendering: DynamicCardRendering) {
        self.rendering = rendering
        super.init()
        rootView.textView.delegate = self
        rootView.textView.layoutManager?.delegate = self
        rootView.viewportDidChange = { [weak self] in self?.viewportDidChange() }
        rootView.scrollView.contentView.postsBoundsChangedNotifications = true
        scrollObservers.observeScrolling(of: rootView.scrollView) { [weak self] in
            self?.updatePictureLoads()
        }
    }

    func update(
        _ inputs: Inputs,
        onOpenLink: @escaping (CommentLinkTarget) -> Void,
        onOpenPictures: @escaping (NativePlaybackCommentPictureGallery) -> Void
    ) {
        guard !isTornDown else { return }
        self.onOpenLink = onOpenLink
        self.onOpenPictures = onOpenPictures
        guard inputs != self.inputs else { return }
        let isSameArticle = self.inputs?.article.id == inputs.article.id
        self.inputs = inputs
        layOut(keepingPosition: isSameArticle)
        if !isSameArticle { rootView.scrollToTop() }
    }

    func tearDown() {
        isTornDown = true
        scrollObservers.removeAll()
        cancelLoads()
        onOpenLink = nil
        onOpenPictures = nil
        rootView.viewportDidChange = nil
        rootView.textView.delegate = nil
        rootView.textView.layoutManager?.delegate = nil
    }

    /// 视口尺寸变了：边距随时更新；栏宽变了且不在拖动改大小时重排。
    ///
    /// 拖动中每帧重排图片会卡，松手后再排；还没排过（挂上时视口还没有宽度）时不等松手，有了宽度就排。
    private func viewportDidChange() {
        guard !isTornDown, inputs != nil, let column else { return }
        rootView.applyInsets(column: column)
        // 只变高（放大窗口、全屏）时不重排，新露出的图在这里开始加载。
        updatePictureLoads()
        guard laidOutColumn != column, document == nil || !rootView.inLiveResize else { return }
        layOut(keepingPosition: document != nil)
    }

    /// 此刻的栏宽：不超过阅读宽度，窄窗口时两侧各留 `minimumSideInset`；视口还没有宽度时为 nil。
    private var column: CGFloat? {
        let available = rootView.scrollView.contentSize.width - G.minimumSideInset * 2
        guard available >= 1 else { return nil }
        return min(G.columnWidth, available)
    }

    /// 按此刻的栏宽排整篇；视口还没有宽度时不排（图片会按 1pt 栏宽定尺寸），等 `viewportDidChange` 有了宽度再排。
    private func layOut(keepingPosition: Bool) {
        guard let inputs, let column else { return }
        let anchor = keepingPosition ? rootView.captureAnchor() : nil
        cancelLoads()
        for view in pictureViews { view.removeFromSuperview() }
        let document = DynamicArticleDocument(
            article: inputs.article,
            title: inputs.title,
            byline: inputs.byline,
            bodySize: inputs.bodySize,
            column: column,
            rendering: rendering
        )
        self.document = document
        laidOutColumn = column
        rootView.applyInsets(column: column)
        pictureViews = document.pictures.map { picture in
            let view = DynamicArticlePictureView(frame: CGRect(origin: .zero, size: picture.size))
            view.isHidden = true
            rootView.textView.addSubview(view)
            return view
        }
        rootView.textView.textStorage?.setAttributedString(document.attributedString)
        if let anchor { rootView.restore(anchor) }
        positionPictures()
        startLoads(document)
    }

    private func startLoads(_ document: DynamicArticleDocument) {
        let renderer = rendering.textRenderer
        for rendered in document.emoteLoads {
            for pending in rendered.pendingAssets {
                loads.append(
                    Task { [weak self] in
                        guard let image = await renderer.load(pending), !Task.isCancelled,
                            let self
                        else { return }
                        renderer.apply(image, to: rendered.attachments[pending.reference] ?? [])
                        self.rootView.redrawText()
                    }
                )
            }
        }
    }

    /// 按视野取图：视野上下各 `pictureLoadMargin` 屏以内、已经摆好的图开始加载；离开 `pictureReleaseMargin` 屏以外的
    /// 取消在途加载并撤图。
    private func updatePictureLoads() {
        guard !isTornDown, let document else { return }
        let visible = rootView.textView.visibleRect
        guard !visible.isEmpty else { return }
        let loadRect = visible.insetBy(dx: 0, dy: -visible.height * G.pictureLoadMargin)
        let keepRect = visible.insetBy(dx: 0, dy: -visible.height * G.pictureReleaseMargin)
        let scale = rootView.window?.backingScaleFactor ?? 2
        for (index, (picture, view)) in zip(document.pictures, pictureViews).enumerated()
        where !view.isHidden {
            if view.frame.intersects(loadRect) {
                guard !view.hasImage, pictureLoads[index] == nil, !failedPictures.contains(index),
                    let url = rendering.articlePictureURL(
                        for: picture.image,
                        size: picture.size,
                        scale: scale
                    )
                else { continue }
                loadPicture(at: index, url: url, into: view)
            } else if !view.frame.intersects(keepRect) {
                pictureLoads.removeValue(forKey: index)?.cancel()
                if view.hasImage { view.clear() }
            }
        }
    }

    private func loadPicture(at index: Int, url: URL, into view: DynamicArticlePictureView) {
        let pipeline = rendering.imagePipeline
        // 缓存命中（改字号、栏宽后重排，或回到视野附近）当帧上图、不淡入，与卡片的图片格子一致。
        if let cached = pipeline.cachedImage(for: url, purpose: .articlePicture) {
            view.show(
                cached,
                animation: pipeline.cachedAnimation(for: url, purpose: .articlePicture),
                fadesIn: false
            )
            return
        }
        pictureLoads[index] = Task { [weak self, weak view] in
            let result = await pipeline.image(for: url, purpose: .articlePicture)
            // 被取消的是重排或撤图：这一格已经交给新的加载或不再需要，不动登记。
            guard !Task.isCancelled, let self else { return }
            self.pictureLoads[index] = nil
            guard let result else {
                self.failedPictures.insert(index)
                return
            }
            guard let view else { return }
            view.show(result.image, animation: result.animation, fadesIn: result.fadesIn)
        }
    }

    nonisolated func layoutManager(
        _ layoutManager: NSLayoutManager,
        didCompleteLayoutFor textContainer: NSTextContainer?,
        atEnd layoutFinishedFlag: Bool
    ) {
        MainActor.assumeIsolated { positionPictures() }
    }

    /// 把每张图的显示层摆到它的附件上；附件还没排到（长文按需排版）时先藏起来，排到后的回调再摆。
    ///
    /// 摆好后按视野取图。
    ///
    /// 附件的底边落在行的基线上（附件 `bounds.origin` 为零），所以顶边是基线减去图高。
    private func positionPictures() {
        guard let document, let layoutManager = rootView.textView.layoutManager else { return }
        let laidOut = layoutManager.firstUnlaidCharacterIndex()
        let origin = rootView.textView.textContainerOrigin
        for (picture, view) in zip(document.pictures, pictureViews) {
            guard picture.characterIndex < laidOut else {
                view.isHidden = true
                continue
            }
            let glyph = layoutManager.glyphIndexForCharacter(at: picture.characterIndex)
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let baseline = layoutManager.location(forGlyphAt: glyph)
            view.frame = CGRect(
                x: origin.x + line.minX + baseline.x,
                y: origin.y + line.minY + baseline.y - picture.size.height,
                width: picture.size.width,
                height: picture.size.height
            )
            view.isHidden = false
        }
        updatePictureLoads()
    }

    private func cancelLoads() {
        for load in loads { load.cancel() }
        loads.removeAll()
        for load in pictureLoads.values { load.cancel() }
        pictureLoads.removeAll()
        failedPictures.removeAll()
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let document else { return false }
        if let index = DynamicArticleDocument.pictureIndex(for: link) {
            openPicture(at: index, in: document)
            return true
        }
        guard let target = NativePlaybackTextLinks.target(for: link, in: document.linkTargets)
        else {
            return false
        }
        onOpenLink?(target)
        return true
    }

    private func openPicture(at index: Int, in document: DynamicArticleDocument) {
        guard document.pictures.indices.contains(index) else { return }
        let textView = rootView.textView
        onOpenPictures?(
            NativePlaybackCommentPictureGallery(
                references: document.pictures.map(\.image.asset),
                selectedIndex: index,
                sourceWindow: { [weak textView] in textView?.window },
                restoreFocus: { [weak textView] in textView?.window?.makeFirstResponder(textView) }
            )
        )
    }
}

private typealias G = DynamicArticleGeometry

/// 阅读栏的根视图：滚动视图与里面的文本视图；布局后把视口变化告诉控制器。
@MainActor
final class DynamicArticleReaderRootView: NSView {
    let scrollView = NSScrollView()
    let textView = NSTextView()
    var viewportDidChange: (() -> Void)?
    private var lastViewportSize: CGSize?

    /// 视野顶端的那个字与它到视野顶边的距离，改排版后据此恢复。
    struct Anchor {
        let characterIndex: Int
        let offset: CGFloat
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 0
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        NativePlaybackTextLinks.configure(textView)
        scrollView.documentView = textView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = true
        addSubview(scrollView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layout() {
        scrollView.frame = bounds
        super.layout()
        let size = scrollView.contentSize
        guard size != lastViewportSize else { return }
        lastViewportSize = size
        viewportDidChange?()
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        viewportDidChange?()
    }

    func applyInsets(column: CGFloat) {
        let side = max(G.minimumSideInset, floor((scrollView.contentSize.width - column) / 2))
        let inset = NSSize(width: side, height: G.topInset)
        guard textView.textContainerInset != inset else { return }
        textView.textContainerInset = inset
    }

    func scrollToTop() {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: -scrollView.contentInsets.top))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func redrawText() {
        textView.layoutManager?.invalidateDisplay(
            forCharacterRange: NSRange(location: 0, length: textView.textStorage?.length ?? 0)
        )
        textView.needsDisplay = true
    }

    func captureAnchor() -> Anchor? {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer,
            (textView.textStorage?.length ?? 0) > 0
        else { return nil }
        let visible = scrollView.contentView.bounds
        let origin = textView.textContainerOrigin
        let top = max(0, visible.minY + scrollView.contentInsets.top - origin.y)
        let glyph = layoutManager.glyphIndex(for: NSPoint(x: 0, y: top), in: container)
        let rect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return Anchor(
            characterIndex: layoutManager.characterIndexForGlyph(at: glyph),
            offset: rect.minY + origin.y - (visible.minY + scrollView.contentInsets.top)
        )
    }

    func restore(_ anchor: Anchor) {
        guard let layoutManager = textView.layoutManager, let container = textView.textContainer,
            let length = textView.textStorage?.length, length > 0
        else { return }
        layoutManager.ensureLayout(for: container)
        textView.sizeToFit()
        let glyph = layoutManager.glyphIndexForCharacter(at: min(anchor.characterIndex, length - 1))
        let rect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let y =
            rect.minY + textView.textContainerOrigin.y - anchor.offset
            - scrollView.contentInsets.top
        let maximum = max(
            -scrollView.contentInsets.top,
            textView.frame.height - scrollView.contentSize.height
        )
        scrollView.contentView.scroll(
            to: NSPoint(x: 0, y: min(max(-scrollView.contentInsets.top, y), maximum))
        )
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}
