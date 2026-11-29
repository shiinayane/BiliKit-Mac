import AppKit
import BiliCommentsUI
import BiliModels
import BiliVideoCollectionUI

/// 动态的图片区：按 `DynamicPictureLayout` 排格子，点开时把这条动态的全部图片交给 `onOpen`（App 打开评论图片预览），
/// 关闭预览后焦点只在格子仍显示同一张图时交还。
///
/// 格子按需建出、留着复用；各格子自己拥有取图 Task。动图只显示第一帧。
@MainActor
final class DynamicCardPicturesView: NSView {
    nonisolated override var isFlipped: Bool { true }
    private var tiles: [DynamicPictureTileView] = []
    private var pictures: [CommentImage] = []
    private var onOpen: ((NativePlaybackCommentPictureGallery) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func configure(
        _ pictures: [CommentImage],
        locale: Locale,
        onOpen: @escaping (NativePlaybackCommentPictureGallery) -> Void
    ) {
        self.pictures = pictures
        self.onOpen = onOpen
        while tiles.count < pictures.count {
            let tile = DynamicPictureTileView()
            addSubview(tile)
            tiles.append(tile)
        }
        for (index, tile) in tiles.enumerated() {
            guard pictures.indices.contains(index) else {
                tile.isHidden = true
                tile.reset()
                continue
            }
            tile.isHidden = false
            tile.configure(
                pictures[index],
                accessibilityLabel: LibraryFeatureStrings.localized(
                    "查看第 \(index + 1) 张图片",
                    locale: locale
                ),
                onPress: { [weak self] in self?.open(at: index) }
            )
        }
        setAccessibilityElement(!pictures.isEmpty)
        setAccessibilityRole(.group)
        setAccessibilityLabel(
            LibraryFeatureStrings.localized("\(pictures.count) 张图片", locale: locale)
        )
    }

    /// 排版来自卡片的 `DynamicCardLayout`，格子的帧与长图标记都只取它。
    func apply(_ layout: DynamicPictureLayout) {
        for (index, tile) in layout.tiles.enumerated() where tiles.indices.contains(index) {
            tiles[index].frame = tile.frame
            tiles[index].isLongPicture = tile.isLongPicture
        }
    }

    func requestImages(_ context: DynamicCardImageContext) {
        for (index, tile) in tiles.enumerated() where pictures.indices.contains(index) {
            tile.requestImage(context, pictureCount: pictures.count)
        }
    }

    func cancelImageRequests() {
        for tile in tiles { tile.cancelImageRequest() }
    }

    func releaseImages() {
        for tile in tiles { tile.releaseImage() }
    }

    func reset() {
        pictures = []
        onOpen = nil
        for tile in tiles {
            tile.isHidden = true
            tile.reset()
        }
        setAccessibilityElement(false)
        setAccessibilityLabel(nil)
    }

    private func open(at index: Int) {
        guard tiles.indices.contains(index), pictures.indices.contains(index) else { return }
        let source = tiles[index]
        let reference = pictures[index].asset
        onOpen?(
            NativePlaybackCommentPictureGallery(
                references: pictures.map(\.asset),
                selectedIndex: index,
                sourceWindow: { [weak source] in source?.window },
                restoreFocus: { [weak source] in
                    guard let source, source.represents(reference), let window = source.window
                    else { return }
                    window.makeFirstResponder(source)
                }
            )
        )
    }
}

/// 一个图片格子：按格子比例裁出要显示的那块（长图取顶部，`DynamicPictureCrop`）铺满格子，长图带「长图」角标。
///
/// 拥有取图 Task 与代次 `imageGeneration`：每次换图、释放或复位时递增并取消在途请求；到达的图只在代次未变、且集合项的
/// 复用身份仍是发起时的那一个时显示。新到的图按 `fadesIn` 经共用的 `NativeImageFadeAnimation` 淡入。
@MainActor
final class DynamicPictureTileView: DynamicCardPressableView {
    private let imageLayer = CALayer()
    private let badge = NSTextField(labelWithString: "")
    private let imageFade = NativeImageFadeAnimation(key: "dynamic-card-picture.fade")
    private var picture: CommentImage?
    /// 原图（缩小图）与当前格子尺寸下裁好的那块；格子尺寸变了重新裁。
    private var loadedImage: CGImage?
    private var croppedForSize: CGSize?
    private var imageGeneration: UInt64 = 0
    private var imageTask: Task<Void, Never>?
    private var isShowingPlaceholder = true
    /// 「查看第 N 张图片」；长图另在后面读出「长图」。
    private var baseAccessibilityLabel: String?

    var isLongPicture = false {
        didSet {
            guard isLongPicture != oldValue else { return }
            badge.isHidden = !isLongPicture
            croppedForSize = nil
            updateAccessibilityLabel()
            needsLayout = true
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = DynamicCardGeometry.pictureCornerRadius
        layer?.masksToBounds = true
        imageLayer.contentsGravity = .resize
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(imageLayer)
        badge.stringValue = LibraryFeatureStrings.localized("长图")
        badge.font = .systemFont(ofSize: DynamicCardGeometry.longBadgeFontSize, weight: .semibold)
        badge.textColor = .white
        badge.alignment = .center
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        badge.layer?.cornerRadius = 3
        badge.isHidden = true
        badge.setAccessibilityElement(false)
        addSubview(badge)
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor =
            isShowingPlaceholder
            ? NSColor.secondaryLabelColor.withDynamicAlpha(0.06).cgColor(for: effectiveAppearance)
            : NSColor.clear.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func configure(
        _ picture: CommentImage,
        accessibilityLabel: String,
        onPress: @escaping () -> Void
    ) {
        if self.picture != picture {
            releaseImage()
        }
        self.picture = picture
        self.onPress = onPress
        baseAccessibilityLabel = accessibilityLabel
        updateAccessibilityLabel()
    }

    private func updateAccessibilityLabel() {
        guard let baseAccessibilityLabel else { return setAccessibilityLabel(nil) }
        setAccessibilityLabel(
            isLongPicture
                ? ListFormatter.localizedString(
                    byJoining: [baseAccessibilityLabel, LibraryFeatureStrings.localized("长图")]
                )
                : baseAccessibilityLabel
        )
    }

    func represents(_ reference: CommentAssetReference) -> Bool {
        picture?.asset == reference && !isHidden
    }

    /// 已有图或在途时不重复发起；缓存命中当帧上图。
    func requestImage(_ context: DynamicCardImageContext, pictureCount: Int) {
        guard loadedImage == nil, imageTask == nil, let picture,
            let url = context.rendering.pictureURL(for: picture, pictureCount: pictureCount)
        else { return }
        let pipeline = context.rendering.imagePipeline
        if let cached = pipeline.cachedImage(for: url, purpose: .commentPicture) {
            show(cached, fadesIn: false)
            return
        }
        let generation = imageGeneration
        let identity = context.identity
        let currentIdentity = context.currentIdentity
        imageTask = Task { [weak self] in
            let result = await pipeline.image(for: url, purpose: .commentPicture)
            guard let self, !Task.isCancelled, self.imageGeneration == generation,
                currentIdentity() == identity
            else { return }
            self.imageTask = nil
            guard let result else { return }
            self.show(result.image, fadesIn: result.fadesIn)
        }
    }

    func cancelImageRequest() {
        imageGeneration &+= 1
        imageTask?.cancel()
        imageTask = nil
    }

    func releaseImage() {
        cancelImageRequest()
        imageFade.cancel(on: imageLayer)
        loadedImage = nil
        croppedForSize = nil
        imageLayer.contents = nil
        isShowingPlaceholder = true
        needsDisplay = true
    }

    func reset() {
        releaseImage()
        picture = nil
        onPress = nil
        baseAccessibilityLabel = nil
        setAccessibilityLabel(nil)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
        CATransaction.commit()
        if croppedForSize != bounds.size { applyCrop() }
        let size = badge.fittingSize
        let inset = DynamicCardGeometry.longBadgeInset
        let width = ceil(size.width) + DynamicCardGeometry.longBadgePadding * 2
        badge.frame = NSRect(
            x: max(0, bounds.width - inset - width),
            y: max(0, bounds.height - inset - size.height),
            width: width,
            height: ceil(size.height)
        )
    }

    private func show(_ image: CGImage, fadesIn: Bool) {
        loadedImage = image
        croppedForSize = nil
        applyCrop()
        let fades = imageFade.fadeIn(imageLayer, animated: fadesIn) { [weak self] in
            self?.isShowingPlaceholder = false
            self?.needsDisplay = true
        }
        if fades { needsDisplay = true }
    }

    /// 按当前格子尺寸裁出要显示的那块；还没有尺寸时等 `layout()`。
    private func applyCrop() {
        guard let loadedImage, bounds.width > 0, bounds.height > 0 else { return }
        let visible = DynamicPictureCrop.visibleRect(
            imagePixelSize: CGSize(width: loadedImage.width, height: loadedImage.height),
            tileSize: bounds.size,
            isLongPicture: isLongPicture
        )
        imageLayer.contents = loadedImage.cropping(to: visible) ?? loadedImage
        croppedForSize = bounds.size
    }
}
