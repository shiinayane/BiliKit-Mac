import AppKit
import BiliCommentsUI
import BiliModels
import BiliVideoCollectionUI
import Foundation
import Synchronization
import Testing

@testable import BiliLibraryFeature

/// 阅读栏按视野取图：打开长文时只请求视野附近的图，滚到哪里再请求哪里；取不到的图滚动时不反复重试。
@Suite
@MainActor
struct DynamicArticlePictureLoadingTests {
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
        Self.layOutWholeText(root)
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

    private static func layOutWholeText(_ root: DynamicArticleReaderRootView) {
        guard let layoutManager = root.textView.layoutManager,
            let container = root.textView.textContainer
        else { return }
        layoutManager.ensureLayout(for: container)
        root.textView.sizeToFit()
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
