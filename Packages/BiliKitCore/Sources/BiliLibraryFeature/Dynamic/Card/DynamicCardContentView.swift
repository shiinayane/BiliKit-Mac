import AppKit
import BiliCommentsUI
import BiliModels
import BiliVideoCollectionUI

/// 卡片里可点内容交给卡片的回调：作者空间、视频、链接、图片，以及与点卡片相同的「打开这条动态」（「全文」）。
@MainActor
struct DynamicCardContentActions {
    let openSpace: (VideoOwner) -> Void
    let openPlayback: (String) -> Void
    let openLink: (CommentLinkTarget) -> Void
    let openPictures: (NativePlaybackCommentPictureGallery) -> Void
    let activateCard: () -> Void
}

/// 一块内容区：标题、正文（至多 `maximumTextLines` 行，截断时带「全文」）、主体（图片、视频或「在浏览器中打开」）、
/// 转发框与附加卡片；动态本身与转发框里的原动态共用（原动态不再带转发框）。
///
/// `selectsText` 为 false（列表）时标题与正文只在链接上接收点按，其余交给卡片；为 true（详情页）时可以拖选文字。
///
/// 帧只取自卡片的 `DynamicContentLayout`，不自己测量。拥有子视图；正文的表情加载归文本视图，图片与封面的取图归各自的
/// 子视图，取消与释放由集合项经卡片转达。
@MainActor
final class DynamicCardContentView: NSView {
    nonisolated override var isFlipped: Bool { true }
    private let titleView = NativePlaybackSidebarReadOnlyTextView(
        font: DynamicCardGeometry.titleFont
    )
    private let textView = NativePlaybackCommentTextView()
    private let moreButton = NativePlaybackCommentFooterAction(font: DynamicCardGeometry.moreFont)
    private let bodyViews = DynamicCardEmbedViews()
    private let attachmentViews = DynamicCardEmbedViews()
    /// 只有动态本身的内容区会建出转发框；原动态的内容区一直为 nil。
    private var forwardView: DynamicCardForwardView?
    private var layoutValue: DynamicContentLayout?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        moreButton.restingColor = .linkColor
        moreButton.configure(symbolName: nil, title: LibraryFeatureStrings.localized("全文"))
        moreButton.setAccessibilityLabel(LibraryFeatureStrings.localized("全文"))
        for view in [titleView, textView, moreButton] { addSubview(view) }
        bodyViews.install(in: self)
        attachmentViews.install(in: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func configure(
        id: String,
        content: DynamicCardContent,
        forward: DynamicCardForward?,
        isForwardedOriginal: Bool,
        maximumTextLines: Int?,
        selectsText: Bool,
        rendering: DynamicCardRendering,
        locale: Locale,
        actions: DynamicCardContentActions
    ) {
        // 列表里标题不可选择、正文只接收链接：点它们与点卡片一样打开动态，可选择的文本视图还会在整块上显示 I 形光标。
        titleView.isSelectable = selectsText
        textView.hitsOnlyLinks = !selectsText
        titleView.isHidden = content.title == nil
        titleView.setText(
            NativePlaybackSidebarLinkedText(
                text: content.title ?? "",
                links: [],
                timestampLimits: nil
            ),
            font: DynamicCardGeometry.titleFont,
            color: .labelColor
        )
        textView.isHidden = content.text == nil
        // 与排版（`DynamicContentLayout`）同一个行数上限，排出的高度才与卡片给的框一致。
        textView.maximumLines = maximumTextLines
        textView.onOpenLink = actions.openLink
        if let text = content.text {
            // 渲染器不为动态正文记加载失败（见 `DynamicCardRendering`），失败的表情保持占位、行高不变，不必通知重测。
            textView.setContent(
                text,
                renderer: rendering.textRenderer,
                scope: DynamicContentLayout.textScope(
                    id: id,
                    isForwardedOriginal: isForwardedOriginal,
                    text: text
                ),
                onLayoutChange: {}
            )
        } else {
            textView.releaseTextStorage()
        }
        moreButton.onPress = actions.activateCard
        bodyViews.configure(content.body, locale: locale, actions: actions)
        attachmentViews.configure(content.attachment, locale: locale, actions: actions)
        if let forward {
            let view = forwardView ?? makeForwardView()
            view.isHidden = false
            view.configure(
                id: id,
                forward: forward,
                maximumTextLines: maximumTextLines,
                selectsText: selectsText,
                rendering: rendering,
                locale: locale,
                actions: actions
            )
        } else {
            forwardView?.isHidden = true
            forwardView?.reset()
        }
        needsLayout = true
    }

    /// 帧来自卡片的排版；没有的部分隐藏。
    func apply(_ layout: DynamicContentLayout) {
        layoutValue = layout
        frame = layout.frame
        titleView.frame = layout.title ?? .zero
        textView.frame = layout.text ?? .zero
        moreButton.isHidden = layout.more == nil
        if let more = layout.more {
            moreButton.frame = NSRect(
                x: more.minX,
                y: more.minY,
                width: moreButton.contentWidth,
                height: more.height
            )
        }
        bodyViews.apply(layout.body)
        attachmentViews.apply(layout.attachment)
        if let forward = layout.forward { forwardView?.apply(forward) }
    }

    override func layout() {
        super.layout()
        if let layoutValue { apply(layoutValue) }
    }

    func requestImages(_ context: DynamicCardImageContext) {
        bodyViews.requestImages(context)
        attachmentViews.requestImages(context)
        forwardView?.content.requestImages(context)
    }

    var displayedImages: [URL: CGImage] {
        var images = bodyViews.displayedImages.merging(attachmentViews.displayedImages) {
            first,
            _ in first
        }
        if let forwardView {
            images.merge(forwardView.content.displayedImages) { first, _ in first }
        }
        return images
    }

    func cancelImageRequests() {
        bodyViews.cancelImageRequests()
        attachmentViews.cancelImageRequests()
        forwardView?.content.cancelImageRequests()
    }

    /// 放掉图片、封面与正文里的表情；集合项再次配置时整块重新配置（`DynamicCardCollectionItem.releasedImages`）。
    func releaseImages() {
        bodyViews.releaseImages()
        attachmentViews.releaseImages()
        forwardView?.content.releaseImages()
        textView.releaseTextStorage()
    }

    func reset() {
        layoutValue = nil
        textView.reset()
        moreButton.onPress = nil
        bodyViews.reset()
        attachmentViews.reset()
        forwardView?.reset()
    }

    private func makeForwardView() -> DynamicCardForwardView {
        let view = DynamicCardForwardView()
        addSubview(view)
        forwardView = view
        return view
    }
}

/// 一个内嵌位置（主体或附加卡片）上的三种视图，同一时刻只显示与内容相符的一种；按需建出、留着复用。
@MainActor
private final class DynamicCardEmbedViews {
    private weak var host: NSView?
    private var pictures: DynamicCardPicturesView?
    private var video: DynamicCardVideoView?
    private var browserOnly: DynamicCardBrowserOnlyView?

    func install(in host: NSView) {
        self.host = host
    }

    func configure(_ embed: DynamicCardEmbed?, locale: Locale, actions: DynamicCardContentActions) {
        var shown: NSView?
        switch embed {
        case .pictures(let images):
            let view = pictures ?? install(DynamicCardPicturesView(), into: \.pictures)
            view.configure(images, locale: locale, onOpen: actions.openPictures)
            shown = view
        case .video(let value):
            let view = video ?? install(DynamicCardVideoView(), into: \.video)
            view.configure(value) { actions.openPlayback(value.bvid) }
            shown = view
        case .browserOnly(let text):
            let view = browserOnly ?? install(DynamicCardBrowserOnlyView(), into: \.browserOnly)
            view.configure(text: text)
            shown = view
        case nil:
            break
        }
        if let pictures, pictures !== shown { pictures.reset() }
        if let video, video !== shown { video.reset() }
        for view in [pictures, video, browserOnly].compactMap(\.self) as [NSView] {
            view.isHidden = view !== shown
        }
    }

    func apply(_ layout: DynamicEmbedLayout?) {
        switch layout {
        case .pictures(let frame, let pictureLayout):
            pictures?.frame = frame
            pictures?.apply(pictureLayout)
        case .video(let frame):
            video?.frame = frame
        case .browserOnly(let frame):
            browserOnly?.frame = frame
        case nil:
            break
        }
    }

    func requestImages(_ context: DynamicCardImageContext) {
        if pictures?.isHidden == false { pictures?.requestImages(context) }
        if video?.isHidden == false { video?.requestImage(context) }
    }

    var displayedImages: [URL: CGImage] {
        guard let displayed = video?.displayedImage else { return [:] }
        return [displayed.url: displayed.image]
    }

    func cancelImageRequests() {
        pictures?.cancelImageRequests()
        video?.cancelImageRequest()
    }

    func releaseImages() {
        pictures?.releaseImages()
        video?.releaseImage()
    }

    func reset() {
        pictures?.reset()
        video?.reset()
        pictures?.isHidden = true
        video?.isHidden = true
        browserOnly?.isHidden = true
    }

    private func install<View: NSView>(
        _ view: View,
        into keyPath: ReferenceWritableKeyPath<DynamicCardEmbedViews, View?>
    ) -> View {
        host?.addSubview(view)
        self[keyPath: keyPath] = view
        return view
    }
}

/// 被转发的原动态：灰底圆角框里是「@作者」一行（可点进空间）与原动态的内容区，或原动态失效的说明。
///
/// 整个框可点，打开原动态（按 ID 经正文链接的同一入口 `openLink(.dynamic)` 读出再进详情，原动态不带计数，不在本地拼
/// 条目）；框里自己接收点按的部分（「@作者」、图片、内嵌视频、链接，详情页里可选的文字）先于框本身，「全文」也打开原动态。
/// 原动态失效或接口没给 ID 时框不可点，点按落到卡片上。读屏把框读作「某人的原动态」按钮，里面的按钮照常可达。
@MainActor
final class DynamicCardForwardView: DynamicCardPressableView {
    private let authorButton = NativePlaybackCommentFooterAction(
        font: DynamicCardGeometry.forwardAuthorFont
    )
    private let messageView = NativePlaybackSidebarReadOnlyTextView(
        font: DynamicCardGeometry.forwardMessageFont,
        color: .secondaryLabelColor
    )
    let content = DynamicCardContentView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = DynamicCardGeometry.embedCornerRadius
        authorButton.restingColor = .linkColor
        for view in [authorButton, messageView, content] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor(for: effectiveAppearance)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func configure(
        id: String,
        forward: DynamicCardForward,
        maximumTextLines: Int?,
        selectsText: Bool,
        rendering: DynamicCardRendering,
        locale: Locale,
        actions: DynamicCardContentActions
    ) {
        messageView.isSelectable = selectsText
        switch forward {
        case .available(let originalID, let memberID, let name, let original):
            let openOriginal: (() -> Void)? = originalID.map { id in
                { actions.openLink(.dynamic(id)) }
            }
            onPress = openOriginal
            setAccessibilityElement(openOriginal != nil)
            setAccessibilityLabel(
                LibraryFeatureStrings.localized("\(name) 的原动态", locale: locale)
            )
            authorButton.isHidden = false
            messageView.isHidden = true
            content.isHidden = false
            authorButton.configure(symbolName: nil, title: "@\(name)")
            authorButton.setAccessibilityLabel(
                LibraryFeatureStrings.localized("\(name) 的空间", locale: locale)
            )
            // 原动态作者不是用户（剧集、合集更新）时没有空间可进，点它与点卡片一样打开动态。
            authorButton.onPress =
                memberID.map { id in
                    { actions.openSpace(VideoOwner(id: id, name: name, avatarURL: nil)) }
                } ?? actions.activateCard
            content.configure(
                id: id,
                content: original,
                forward: nil,
                isForwardedOriginal: true,
                maximumTextLines: maximumTextLines,
                selectsText: selectsText,
                rendering: rendering,
                locale: locale,
                actions: DynamicCardContentActions(
                    openSpace: actions.openSpace,
                    openPlayback: actions.openPlayback,
                    openLink: actions.openLink,
                    openPictures: actions.openPictures,
                    activateCard: openOriginal ?? actions.activateCard
                )
            )
        case .unavailable(let message):
            onPress = nil
            setAccessibilityElement(false)
            setAccessibilityLabel(nil)
            authorButton.isHidden = true
            authorButton.onPress = nil
            content.isHidden = true
            content.reset()
            messageView.isHidden = false
            messageView.setText(
                NativePlaybackSidebarLinkedText(text: message, links: [], timestampLimits: nil),
                font: DynamicCardGeometry.forwardMessageFont,
                color: .secondaryLabelColor
            )
        }
        needsLayout = true
    }

    func apply(_ layout: DynamicForwardLayout) {
        frame = layout.frame
        switch layout {
        case .available(_, let header, let nested):
            authorButton.frame = NSRect(
                x: header.minX,
                y: header.minY,
                width: min(header.width, authorButton.contentWidth),
                height: header.height
            )
            content.apply(nested)
        case .unavailable(_, let message):
            messageView.frame = message
        }
    }

    func reset() {
        onPress = nil
        authorButton.onPress = nil
        content.reset()
    }
}
