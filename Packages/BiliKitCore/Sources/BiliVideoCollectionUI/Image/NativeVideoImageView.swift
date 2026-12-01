import CoreGraphics
import SwiftUI

/// 经卡片取图 port 显示一张图的 SwiftUI 视图：先同步查缓存，未命中再异步加载；地址变了重新取，取不到时是占位底色。
///
/// 给网格之外、仍用卡片图片的 SwiftUI 位置（搜索综合的置顶用户）。图只是装饰，不读屏；尺寸与裁切由调用方给出。
package struct NativeVideoImageView: View {
    private let url: URL?
    private let kind: NativeVideoCardImageKind
    private let imageLoader: any NativeVideoImageLoading
    @State private var image: CGImage?

    /// `url` 应已按用途换成缩略图地址（`BiliImageThumbnail`）。
    package init(
        url: URL?,
        kind: NativeVideoCardImageKind,
        imageLoader: any NativeVideoImageLoading
    ) {
        self.url = url
        self.kind = kind
        self.imageLoader = imageLoader
    }

    package var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            }
        }
        .accessibilityHidden(true)
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            if let cached = imageLoader.cachedImage(for: url, kind: kind) {
                image = cached
                return
            }
            // 换了地址先撤下旧图，不让上一张图停在新位置上等加载。
            image = nil
            image = await imageLoader.image(for: url, kind: kind)?.image
        }
    }
}
