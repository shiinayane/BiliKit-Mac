import AppKit
import BiliCommentsUI
import BiliVideoCollectionUI

extension NSUserInterfaceItemIdentifier {
    /// 网格注册、取用 `DynamicCardCollectionItem` 的复用标识。
    static let dynamicCard = Self("library.dynamic-card")
}

/// 「全部」列表的卡片集合项，用 AppKit 的理由见 ARCHITECTURE「原生 AppKit 集合视图」。
///
/// 拥有作者头像的图片位与配置代次；内容区的封面图片位与图片格子的取图 Task 在卡片的子视图里，取消、释放与复位都由这里
/// 转达。不拥有图片管线、渲染资源（窗口级的 `DynamicCardRendering`）与悬停仲裁（`NativeVideoHoverTracker`）。离屏
/// （`invalidateImageRequests`）、复用与拆除（`invalidate`）时取消取图；`generation` 在换卡片与 `invalidate` 时递增，
/// 晚到的头像、封面与图片按复用身份比对后丢弃。
@MainActor
final class DynamicCardCollectionItem: NativeInteractiveCardItem, NativeGridCardItem {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier.dynamicCard

    private let card = DynamicCardView()
    private let avatarImage = NativeCardImageSlot(kind: .avatar)
    private var avatarURL: URL?
    private var reuseIdentity: NativeVideoReuseIdentity?
    private var generation: UInt64 = 0
    private var currentPresentation: DynamicCardPresentation?
    /// 放掉过正显示的图（被回收或保活摘下时视野外）：同一展示值再次配置时要补回头像、封面、图片与正文。
    private var releasedImages = false
    private var activation: ((String) -> Void)?
    private var hoverChanged: ((DynamicCardCollectionItem, Bool) -> Void)?

    override var interactiveCard: NativeInteractiveCardView { card }

    var representedCardID: String? { currentPresentation?.id }

    var displayedImages: [URL: CGImage] {
        var images = card.displayedContentImages
        if let displayed = avatarImage.displayedImage {
            images[displayed.url] = displayed.image
        }
        return images
    }

    /// 内容相同时只补发缺失的取图；换卡片时先取消旧请求、清掉旧图再配置。
    func configure(
        presentation: DynamicCardPresentation,
        context: DynamicCardContext,
        imagePipeline: any NativeVideoImageLoading,
        hoverChanged: @escaping (DynamicCardCollectionItem, Bool) -> Void,
        activation: @escaping (String) -> Void
    ) {
        self.activation = activation
        self.hoverChanged = hoverChanged
        representedObject = presentation.id
        let nextAvatarURL = presentation.author.avatar.flatMap(context.rendering.avatarURL(for:))
        if currentPresentation?.id != presentation.id {
            invalidateImageRequests()
            generation &+= 1
            avatarImage.clear()
            card.releaseImages()
        } else if avatarURL != nextAvatarURL {
            avatarImage.cancel()
            avatarImage.clear()
            card.setAvatar(nil, animated: false)
        }
        avatarURL = nextAvatarURL
        let identity = NativeVideoReuseIdentity(itemID: presentation.id, generation: generation)
        reuseIdentity = identity
        if currentPresentation != presentation || releasedImages {
            currentPresentation = presentation
            releasedImages = false
            card.configure(
                presentation: presentation,
                rendering: context.rendering,
                actions: context.actions,
                hoverDidChange: { [weak self] isHovered in
                    guard let self else { return }
                    self.hoverChanged?(self, isHovered)
                },
                activation: { [weak self] in
                    guard let id = self?.reuseIdentity?.itemID else { return }
                    self?.activation?(id)
                }
            )
        }
        let currentIdentity: @MainActor () -> NativeVideoReuseIdentity? = { [weak self] in
            self?.reuseIdentity
        }
        avatarImage.requestIfIdle(
            nextAvatarURL,
            identity: identity,
            currentIdentity: currentIdentity,
            pipeline: imagePipeline
        ) { [weak self] image, fadesIn in
            self?.card.setAvatar(image, animated: fadesIn)
        }
        card.requestImages(
            DynamicCardImageContext(
                identity: identity,
                currentIdentity: currentIdentity,
                pipeline: imagePipeline,
                rendering: context.rendering
            )
        )
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        invalidate()
    }

    func invalidateImageRequests() {
        avatarImage.cancel()
        card.cancelImageRequests()
    }

    func releaseDisplayedImages() {
        invalidateImageRequests()
        avatarImage.clear()
        card.releaseImages()
        releasedImages = true
    }

    func invalidate() {
        invalidateImageRequests()
        generation &+= 1
        currentPresentation = nil
        reuseIdentity = nil
        avatarURL = nil
        releasedImages = false
        avatarImage.clear()
        activation = nil
        representedObject = nil
        card.reset()
        hoverChanged = nil
    }
}
