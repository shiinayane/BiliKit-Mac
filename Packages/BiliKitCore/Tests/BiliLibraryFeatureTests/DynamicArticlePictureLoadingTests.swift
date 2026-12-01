import AppKit
import BiliCommentsUI
import BiliModels
import BiliVideoCollectionUI
import Foundation
import Synchronization
import Testing

@testable import BiliLibraryFeature

/// 阅读栏的排版与按视野取图：排完即是整篇的高度（改字号后按它恢复位置），文本视图一直走 TextKit 2；打开长文时只请求
/// 视野附近的图，滚到哪里再请求哪里；取不到的图滚动时不反复重试。
@Suite
@MainActor
struct DynamicArticlePictureLoadingTests {
    /// 排完整篇后文本视图立刻是排版的高度：TextKit 2 的 `sizeToFit` 要到下一轮布局才改高度，紧接着的锚点恢复会按旧高度
    /// 夹住可滚动的范围（依赖的系统行为，本机 macOS 27 实测）。
    @Test
    func theReaderIsAsTallAsItsLayoutRightAfterLayingOut() throws {
        let rendering = DynamicCardRendering(
            imagePipeline: RecordingArticleImageLoader(),
            resolveURL: { reference, _ in reference.remoteURL }
        )
        let article = DynamicArticle(
            id: try #require(DynamicID(rawValue: "1")),
            title: nil,
            blocks: (0..<12).map { index in
                .text(
                    DynamicArticleText(
                        content: CommentContent(
                            message: String(repeating: "第\(index)段专栏正文，撑出比视口高得多的文章。", count: 8)
                        ),
                        styles: []
                    ),
                    alignment: .natural
                )
            }
        )
        let controller = DynamicArticleReaderController(rendering: rendering)
        let root = controller.rootView
        root.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        root.layoutSubtreeIfNeeded()

        controller.update(
            DynamicArticleReaderController.Inputs(
                article: article,
                title: nil,
                byline: "作者",
                bodySize: DynamicArticleGeometry.defaultBodyFontSize
            ),
            onOpenLink: { _ in },
            onOpenPictures: { _ in }
        )

        let layoutManager = try #require(root.textView.textLayoutManager)
        let laidOut =
            ceil(layoutManager.usageBoundsForTextContainer.height)
            + root.textView.textContainerInset.height * 2
        #expect(laidOut > root.scrollView.contentSize.height)
        #expect(root.textView.frame.height == laidOut)
        controller.tearDown()
    }

    @Test
    func picturesLoadAroundTheViewportAndFailuresAreNotRetriedOnScroll() async throws {
        let loader = RecordingArticleImageLoader()
        let rendering = DynamicCardRendering(
            imagePipeline: loader,
            resolveURL: { reference, _ in reference.remoteURL }
        )
        let pictures = (0..<30).map { _ in DynamicCardFixture.picture(width: 1_200, height: 800) }
        let article = DynamicArticle(
            id: try #require(DynamicID(rawValue: "1")),
            title: nil,
            blocks: pictures.map { .pictures([$0]) }
        )
        let controller = DynamicArticleReaderController(rendering: rendering)
        let root = controller.rootView
        root.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        root.layoutSubtreeIfNeeded()

        controller.update(
            DynamicArticleReaderController.Inputs(
                article: article,
                title: nil,
                byline: "作者",
                bodySize: DynamicArticleGeometry.defaultBodyFontSize
            ),
            onOpenLink: { _ in },
            onOpenPictures: { _ in }
        )
        await Self.settle()
        let opened = loader.requested
        let firstURL = try #require(opened.first)

        #expect(!opened.isEmpty)
        #expect(opened.count < pictures.count)

        Self.scroll(root, toY: root.textView.frame.height)
        await Self.settle()
        let lastPicture = try #require(pictures.last)
        #expect(loader.requested.contains(lastPicture.assetURL))

        Self.scroll(root, toY: 0)
        await Self.settle()
        #expect(loader.requested.filter { $0 == firstURL }.count == 1)
        controller.tearDown()
    }

    private static func scroll(_ root: DynamicArticleReaderRootView, toY y: CGFloat) {
        root.scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        root.scrollView.reflectScrolledClipView(root.scrollView.contentView)
    }

    private static func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }
}

extension CommentImage {
    fileprivate var assetURL: URL { asset.remoteURL }
}

/// 记录请求过的地址、一律取不到图的取图替身。
private final class RecordingArticleImageLoader: VideoDetailImageLoading {
    private let urls = Mutex<[URL]>([])

    var requested: [URL] { urls.withLock { $0 } }

    func cachedImage(for url: URL, purpose: VideoDetailImagePurpose) -> CGImage? { nil }
    func cachedAnimation(for url: URL, purpose: VideoDetailImagePurpose) -> NativeAnimatedImage? {
        nil
    }
    func image(for url: URL, purpose: VideoDetailImagePurpose) async -> VideoDetailImage? {
        urls.withLock { $0.append(url) }
        return nil
    }
    func originalData(for url: URL, purpose: VideoDetailImagePurpose) async -> Data? { nil }
}
