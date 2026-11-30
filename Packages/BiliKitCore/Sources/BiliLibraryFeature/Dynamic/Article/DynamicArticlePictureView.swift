import AppKit
import BiliCommentsUI
import BiliVideoCollectionUI

/// 专栏正文里一张图片的显示层：盖在文本视图里这张图的附件上，占位底色与新图淡入同动态卡片的图片格子。
///
/// 附件本身透明、只占位置；排版、点按（附件的链接值）与读屏仍归文本视图，本视图不接收鼠标、不进读屏树。
/// 不取图：阅读栏控制器取到图后经 `show` 交来、离开视野很远时经 `clear` 撤掉，位置也由控制器在排版完成后摆放。动图
/// 交给评论共用的 `NativeAnimatedImagePlayback`：只在本视图真正可见时逐帧播放，离开视野、窗口被遮住或开启「减少动态
/// 效果」时停在第一帧。
/// 用 AppKit 的理由同阅读栏（见 `DynamicArticleReaderController`）：附件在 `NSTextView` 里，淡入要落在 layer 上。
@MainActor
final class DynamicArticlePictureView: NSView {
    private let imageLayer = CALayer()
    private let imageFade = NativeImageFadeAnimation(key: "dynamic-article-picture.fade")
    private var isShowingPlaceholder = true
    /// 当前图片的第一帧；动图停下时换回它。
    private var firstFrame: CGImage?
    private lazy var playback = NativeAnimatedImagePlayback(
        host: self,
        onFrame: { [weak self] frame in self?.setContents(frame) },
        onRestoreFirstFrame: { [weak self] in
            guard let self, let firstFrame = self.firstFrame else { return }
            self.setContents(firstFrame)
        }
    )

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
        // 尺寸与位置确定后才有可见区域：重新判断能否播放动图。
        defer { playback.hostVisibilityDidChange() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        playback.hostVisibilityDidChange()
    }

    override func viewDidHide() {
        super.viewDidHide()
        playback.hostVisibilityDidChange()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        playback.hostVisibilityDidChange()
    }

    /// 是否已经显示着一张图（含淡入中）。
    var hasImage: Bool {
        firstFrame != nil
    }

    func show(_ image: CGImage, animation: NativeAnimatedImage?, fadesIn: Bool) {
        firstFrame = image
        setContents(image)
        playback.play(animation)
        let fades = imageFade.fadeIn(imageLayer, animated: fadesIn) { [weak self] in
            self?.isShowingPlaceholder = false
            self?.needsDisplay = true
        }
        if fades { needsDisplay = true }
    }

    /// 撤掉图片、停下动图、放回占位底色，释放解码后的图；回到视野附近时控制器重新取图（缓存命中当帧上图）。
    func clear() {
        playback.stop()
        firstFrame = nil
        imageFade.cancel(on: imageLayer)
        setContents(nil)
        isShowingPlaceholder = true
        needsDisplay = true
    }

    private func setContents(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = image
        CATransaction.commit()
    }
}
