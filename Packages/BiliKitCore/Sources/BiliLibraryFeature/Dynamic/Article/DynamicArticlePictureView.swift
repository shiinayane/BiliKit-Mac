import AppKit
import BiliVideoCollectionUI

/// 专栏正文里一张图片的显示层：盖在文本视图里这张图的附件上，占位底色与新图淡入同动态卡片的图片格子。
///
/// 附件本身透明、只占位置；排版、点按（附件的链接值）与读屏仍归文本视图，本视图不接收鼠标、不进读屏树。
/// 不取图：阅读栏控制器取到图后经 `show` 交来，位置也由控制器在排版完成后摆放。
/// 用 AppKit 的理由同阅读栏（见 `DynamicArticleReaderController`）：附件在 `NSTextView` 里，淡入要落在 layer 上。
@MainActor
final class DynamicArticlePictureView: NSView {
    private let imageLayer = CALayer()
    private let imageFade = NativeImageFadeAnimation(key: "dynamic-article-picture.fade")
    private var isShowingPlaceholder = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = DynamicCardGeometry.pictureCornerRadius
        layer?.masksToBounds = true
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(imageLayer)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // 点按与拖选都交给下面的文本视图：图片的点开走附件的链接值，拖选要能跨过图片。
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor =
            isShowingPlaceholder
            ? DynamicCardGeometry.picturePlaceholderColor.cgColor(for: effectiveAppearance)
            : NSColor.clear.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
        CATransaction.commit()
    }

    func show(_ image: CGImage, fadesIn: Bool) {
        imageLayer.contents = image
        let fades = imageFade.fadeIn(imageLayer, animated: fadesIn) { [weak self] in
            self?.isShowingPlaceholder = false
            self?.needsDisplay = true
        }
        if fades { needsDisplay = true }
    }
}
