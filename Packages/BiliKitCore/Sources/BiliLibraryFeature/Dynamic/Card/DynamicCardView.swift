import AppKit
import BiliCommentsUI
import BiliModels
import BiliUI
import BiliVideoCollectionUI

/// 一张动态卡片：头部（头像、名字、「时间 · 动作」）、内容区与底栏（转发、评论、赞）。
///
/// 交互状态与读屏按钮语义在 `NativeInteractiveCardView`。用 AppKit 的理由见 ARCHITECTURE「原生 AppKit 集合视图」。
///
/// 帧只取自 `DynamicCardRendering.layout`（与网格测高同一份计算），不自己测量。不取图，头像由集合项设置，内容区的
/// 封面与图片由集合项经 `requestImages` 驱动。点按的去向由 `hitTest` 分派：头像、名字、链接、图片、内嵌视频、「全文」
/// 与底栏交给它们自己，其余落在卡片上，经集合视图的选择激活（打开这条动态）。不显示装扮；更多操作在卡片菜单里。
@MainActor
final class DynamicCardView: NativeInteractiveCardView {
    /// 卡片底色：悬停与按下的外观写在卡片自己的 layer 上（`NativeInteractiveSurface`），底色放在最下面的子视图里；
    /// 悬停底色因此被它盖住，只剩描边与按下的缩放。
    private let background = DynamicCardBackgroundView()
    private let avatarButton = DynamicCardAvatarButton()
    private let nameButton = NativePlaybackCommentFooterAction(font: DynamicCardGeometry.nameFont)
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let content = DynamicCardContentView()
    private let forwardAction = NativePlaybackCommentFooterAction(
        font: DynamicCardGeometry.footerFont
    )
    private let commentAction = NativePlaybackCommentFooterAction(
        font: DynamicCardGeometry.footerFont
    )
    private let likeAction = NativePlaybackCommentFooterAction(font: DynamicCardGeometry.footerFont)
    private var presentation: DynamicCardPresentation?
    private var rendering: DynamicCardRendering?

    override init(frame: NSRect) {
        super.init(frame: frame)
        background.setAccessibilityElement(false)
        addSubview(background)
        nameButton.restingColor = .labelColor
        subtitleLabel.font = DynamicCardGeometry.secondaryFont
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.setAccessibilityElement(false)
        // 转发在发动态与转发上线前一直禁用。
        forwardAction.isEnabled = false
        for view in [
            avatarButton, nameButton, subtitleLabel, content, forwardAction, commentAction,
            likeAction
        ] {
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        presentation: DynamicCardPresentation,
        rendering: DynamicCardRendering,
        actions: DynamicCardActions,
        hoverDidChange: @escaping (Bool) -> Void,
        activation: @escaping () -> Void
    ) {
        self.presentation = presentation
        self.rendering = rendering
        configureInteraction(hoverDidChange: hoverDidChange, activation: activation)
        let locale = InterfaceLocale.current
        let author = presentation.author
        let openAuthorSpace: (() -> Void)? = author.memberID.map { id in
            { actions.openSpace(VideoOwner(id: id, name: author.name, avatarURL: nil)) }
        }
        avatarButton.onPress = openAuthorSpace
        nameButton.configure(symbolName: nil, title: author.name)
        nameButton.restingColor = NativeMemberNameColor.color(isVIP: author.isVIP)
        // 剧集、合集更新的作者没有空间：名字与点卡片一样打开动态。
        nameButton.onPress = openAuthorSpace ?? activation
        nameButton.setAccessibilityLabel(
            author.memberID == nil
                ? author.name
                : LibraryFeatureStrings.localized("\(author.name) 的空间", locale: locale)
        )
        subtitleLabel.stringValue = author.subtitle
        content.configure(
            id: presentation.id,
            content: presentation.layoutInput.content,
            forward: presentation.layoutInput.forward,
            isForwardedOriginal: false,
            maximumTextLines: presentation.layoutInput.maximumTextLines,
            // 不能激活的卡片（详情页里那张）点正文不打开什么，文字改为可以拖选、复制。
            selectsText: !presentation.isActivatable,
            rendering: rendering,
            locale: locale,
            actions: DynamicCardContentActions(
                openSpace: actions.openSpace,
                openPlayback: actions.openPlayback,
                openLink: actions.openLink,
                openPictures: actions.openPictures,
                activateCard: activation
            )
        )
        let footer = presentation.footer
        forwardAction.configure(symbolName: "arrowshape.turn.up.right", title: footer.forwardTitle)
        forwardAction.setAccessibilityLabel(footer.forwardAccessibilityLabel)
        commentAction.configure(symbolName: "bubble.left", title: footer.commentTitle)
        commentAction.setAccessibilityLabel(footer.commentAccessibilityLabel)
        commentAction.onPress = activation
        likeAction.configure(
            symbolName: footer.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup",
            title: footer.likeTitle
        )
        // 已赞时实心并用强调色，与评论和播放页的点赞一致。
        likeAction.isActive = footer.isLiked
        likeAction.onPress = { actions.setLiked(presentation.likeTarget, !footer.isLiked) }
        likeAction.setAccessibilityLabel(footer.likeAccessibilityLabel)
        likeAction.setAccessibilityValue(
            footer.isLiked ? LibraryFeatureStrings.localized("已赞", locale: locale) : nil
        )
        setAccessibilityLabel(presentation.accessibilityLabel)
        updateAccessibilityValue()
        needsLayout = true
    }

    func setAvatar(_ image: CGImage?, animated: Bool) {
        avatarButton.setImage(image, animated: animated)
    }

    func requestImages(_ context: DynamicCardImageContext) {
        content.requestImages(context)
    }

    var displayedContentImages: [URL: CGImage] { content.displayedImages }

    func cancelImageRequests() {
        content.cancelImageRequests()
    }

    func releaseImages() {
        setAvatar(nil, animated: false)
        content.releaseImages()
    }

    override func resetContent() {
        presentation = nil
        rendering = nil
        avatarButton.onPress = nil
        nameButton.onPress = nil
        commentAction.onPress = nil
        likeAction.onPress = nil
        subtitleLabel.stringValue = ""
        setAvatar(nil, animated: false)
        content.reset()
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        background.layer?.cornerRadius = layer?.cornerRadius ?? 0
        guard let presentation, let rendering else { return }
        let layout = rendering.layout(of: presentation, width: bounds.width)
        avatarButton.frame = layout.avatar
        nameButton.frame = NSRect(
            x: layout.name.minX,
            y: layout.name.minY,
            width: min(layout.name.width, nameButton.contentWidth),
            height: layout.name.height
        )
        subtitleLabel.frame = layout.subtitle
        content.isHidden = layout.content.frame.height == 0
        content.apply(layout.content)
        for (index, action) in [forwardAction, commentAction, likeAction].enumerated() {
            action.hitPadding = DynamicCardGeometry.footerHitPadding
            action.frame = layout.footerActionFrame(at: index, contentWidth: action.contentWidth)
        }
    }

    /// 点按落在自己接收点按的子视图上（`DynamicCardPressableView.ownsClicks`）时交给它（转发框打开原动态），其余都落在
    /// 卡片上：列表里标题、正文的非链接处、原动态失效的转发框与「在浏览器中打开」卡片都是打开这条动态；详情页里标题与
    /// 正文可选择，点按归文字本身。
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        var view: NSView? = hit
        while let current = view, current !== self {
            if DynamicCardPressableView.ownsClicks(current) { return current }
            view = current.superview
        }
        return self
    }
}

/// 卡片底色：圆角与卡片的交互外观一致，颜色按外观解析后写进 layer。
@MainActor
private final class DynamicCardBackgroundView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor(for: effectiveAppearance)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// 头部的头像：圆形、缺图时是剪影占位；作者有空间时可点，读屏只经名字按钮进入空间（两处去向相同，不重复读）。
@MainActor
private final class DynamicCardAvatarButton: DynamicCardPressableView {
    private let image = NativeVideoLayerImageView(
        placeholderSystemSymbolName: NativeAvatarPlaceholder.systemSymbolName,
        placeholderTintColor: NativeAvatarPlaceholder.tintColor
    )

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
        image.setAccessibilityElement(false)
        addSubview(image)
    }

    func setImage(_ cgImage: CGImage?, animated: Bool) {
        image.setImage(cgImage, animated: animated)
    }

    override func layout() {
        super.layout()
        image.frame = bounds
        image.layer?.cornerRadius = bounds.width / 2
    }
}
