import BiliApplication
import BiliCommentsUI
import BiliModels
import CoreGraphics
import Foundation

/// 动态卡片的窗口级渲染资源：评论的正文渲染器（正文高度缓存）、卡片排版的有界缓存，以及作者头像与图片格子的地址
/// 解析和取图。
///
/// 每个窗口一份，由 App 的窗口组装构造并交给 `DynamicFeedSession`；网格里的卡片、测高与 Feature 的网格包装都经同一个
/// 实例，测高与卡片排版因此读到同一份缓存（见 `DynamicCardLayout`）。拥有渲染器与排版缓存；不拥有图片管线（窗口关闭）、
/// 卡片与卡片的取图 Task（归集合项）。缓存里有上一账户的动态内容，账户变化与关窗时由会话 `reset()` 清空。只在主线程使用。
///
/// 刻意不给渲染器登记失败作用域（`retainFailureScopes`）：评论里加载失败的表情会改回原文，行高随之变化，而网格不知道哪张
/// 卡片要重测，卡片排出的高度会与网格给的框不一致；所以动态正文里加载失败的表情与链接图标一直是同样大小的占位。
@MainActor
public final class DynamicCardRendering {
    let imagePipeline: any VideoDetailImageLoading
    private let resolveURL: CommentAssetURLResolver
    let textRenderer: NativePlaybackCommentTextRenderer

    /// 排版缓存的键：卡片、宽度桶（半点精度，与播放侧栏的行高缓存相同）与是否显示全文；列表与详情页里的同一条
    /// 动态各占一项，来回切换时不互相顶掉。
    private struct LayoutKey: Hashable {
        let id: String
        let widthBucket: Int
        let showsFullText: Bool
    }

    /// 缓存的排版连同它所依据的输入：同一张卡片的内容变了（刷新后同 ID 的动态被编辑）就不再命中。
    private struct CachedLayout {
        let input: DynamicCardLayoutInput
        let layout: DynamicCardLayout
    }

    private let layouts = CostBoundedLRUCache<LayoutKey, CachedLayout>(limits: .dynamicCardLayouts)

    public init(
        imagePipeline: any VideoDetailImageLoading,
        resolveURL: @escaping CommentAssetURLResolver
    ) {
        self.imagePipeline = imagePipeline
        self.resolveURL = resolveURL
        textRenderer = NativePlaybackCommentTextRenderer(
            imagePipeline: imagePipeline,
            resolveURL: resolveURL
        )
    }

    /// 卡片在 `width` 下的排版；测高（`DynamicCardKind.measuredHeight`）与卡片视图的 `layout()` 都经这里。
    func layout(of presentation: DynamicCardPresentation, width: CGFloat) -> DynamicCardLayout {
        let key = LayoutKey(
            id: presentation.id,
            widthBucket: Int((width * 2).rounded()),
            showsFullText: presentation.layoutInput.showsFullText
        )
        if let cached = layouts.value(for: key), cached.input == presentation.layoutInput {
            return cached.layout
        }
        let layout = DynamicCardLayout.make(
            id: presentation.id,
            input: presentation.layoutInput,
            width: width,
            renderer: textRenderer
        )
        layouts.insert(CachedLayout(input: presentation.layoutInput, layout: layout), for: key)
        return layout
    }

    /// 作者头像的地址：按评论头像的同一像素框缩小，经网格的取图 port 以头像用途加载。
    func avatarURL(for reference: CommentAssetReference) -> URL? {
        resolveURL(reference, NativePlaybackCommentAssetSizing.pixelBox(for: .avatar))
    }

    /// 作者头像的图床原地址（不带像素框）：交给按各自尺寸追加缩略参数的界面（详情页侧栏的作者行）。
    func originalAvatarURL(for reference: CommentAssetReference) -> URL? {
        resolveURL(reference, nil)
    }

    /// 专栏正文图片的地址：按显示尺寸（点）乘屏幕倍率请求图床的缩小图。
    func articlePictureURL(for picture: CommentImage, size: CGSize, scale: CGFloat) -> URL? {
        resolveURL(
            picture.asset,
            CommentAssetPixelBox(
                width: Int((size.width * scale).rounded(.up)),
                height: Int((size.height * scale).rounded(.up))
            )
        )
    }

    /// 图片格子的地址：按格子能达到的最大尺寸请求图床的缩小图（`DynamicPictureCrop.requestBox`）。
    func pictureURL(for picture: CommentImage, pictureCount: Int) -> URL? {
        resolveURL(
            picture.asset,
            DynamicPictureCrop.requestBox(pixelSize: picture.pixelSize, pictureCount: pictureCount)
        )
    }

    /// 账户变化与关窗时由会话调用：丢掉排版缓存（含上一账户的动态内容）与正文高度缓存。
    func reset() {
        layouts.removeAll()
        textRenderer.removeAllFailures()
    }
}

extension CostBoundedLRUCacheLimits {
    /// 动态卡片排版缓存：每项成本记 1，最多 1024 项（卡片 × 宽度桶）。
    ///
    /// 一屏加上下准备区域约十几张卡片，拖动改宽度时每个宽度各占一项、最久未用的先淘汰；调小则滚回或回到旧宽度时更常
    /// 重新排版，调大只多占内存（每项是一份排版与它的输入）。
    static let dynamicCardLayouts = CostBoundedLRUCacheLimits(
        maximumItemCost: 1,
        maximumTotalCost: 1_024
    )
}
