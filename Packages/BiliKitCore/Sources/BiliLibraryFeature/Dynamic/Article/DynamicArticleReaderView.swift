import AppKit
import BiliApplication
import BiliCommentsUI
import BiliModels
import BiliUI
import SwiftUI

/// 动态详情页上专栏的主区：读取中转圈，读到后是阅读栏，旧格式与失败给出说明与「在浏览器中打开」（失败可重试时另有重试）。
///
/// 只读 `model` 的正文状态；读取与重试归 `DynamicDetailModel`。作者与时间一行、标题的回退取自列表条目。
struct DynamicArticleDetailContent: View {
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    let model: DynamicDetailModel
    let item: DynamicItem
    let bodyFontSize: CGFloat
    let onOpenLink: (CommentLinkTarget) -> Void
    let onOpenPictures: (NativePlaybackCommentPictureGallery) -> Void

    var body: some View {
        switch model.article {
        case .idle, .loading:
            loading
        case .loaded(let article):
            reader(article)
        case .legacyFormat:
            legacyFormat
        case .failed(let error):
            failure(error)
        }
    }

    private var loading: some View {
        ProgressView()
            .controlSize(.large)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel(LibraryFeatureStrings.localized("正在加载专栏", locale: locale))
            .revealsAfterLoadingDelay()
    }

    private var legacyFormat: some View {
        unavailable(
            title: LibraryFeatureStrings.localized("这篇专栏是旧版格式", locale: locale),
            message: LibraryFeatureStrings.localized(
                "旧版专栏的正文只能在浏览器中阅读。",
                locale: locale
            ),
            retry: nil
        )
    }

    private func failure(_ error: ContentApplicationError) -> some View {
        let retry: (() -> Void)? = error.isRetryable ? { model.retryArticle() } : nil
        return unavailable(
            title: LibraryFeatureStrings.localized("无法加载专栏", locale: locale),
            message: ContentFailureText.message(for: error, locale: locale),
            retry: retry
        )
    }

    private func reader(_ article: DynamicArticle) -> some View {
        DynamicArticleReader(
            inputs: DynamicArticleReaderController.Inputs(
                article: article,
                title: article.title ?? item.content.title,
                byline: byline,
                bodySize: bodyFontSize
            ),
            rendering: model.rendering,
            onOpenLink: onOpenLink,
            onOpenPictures: onOpenPictures
        )
        .ignoresSafeArea(.container, edges: .top)
    }

    private var byline: String {
        let author = item.content.author
        let published = author.publishedAt.map {
            VideoMetadataFormatting.commentDate($0, relativeTo: .now, locale: locale)
        }
        return [author.name, published].compactMap(\.self).joined(separator: " · ")
    }

    private func unavailable(title: String, message: String, retry: (() -> Void)?) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "doc.richtext")
        } description: {
            Text(message)
        } actions: {
            if let retry {
                Button(LibraryFeatureStrings.localized("重试", locale: locale), action: retry)
            }
            if let url = item.id.webPageURL {
                Button(LibraryFeatureStrings.localized("在浏览器中打开", locale: locale)) {
                    openURL(url)
                }
            }
        }
    }
}

/// 把阅读栏控制器挂进 SwiftUI：控制器作为 coordinator 随视图创建，`dismantleNSView` 时 `tearDown`（取消图片加载）。
private struct DynamicArticleReader: NSViewRepresentable {
    let inputs: DynamicArticleReaderController.Inputs
    let rendering: DynamicCardRendering
    let onOpenLink: (CommentLinkTarget) -> Void
    let onOpenPictures: (NativePlaybackCommentPictureGallery) -> Void

    func makeCoordinator() -> DynamicArticleReaderController {
        DynamicArticleReaderController(rendering: rendering)
    }

    func makeNSView(context: Context) -> DynamicArticleReaderRootView {
        context.coordinator.update(inputs, onOpenLink: onOpenLink, onOpenPictures: onOpenPictures)
        return context.coordinator.rootView
    }

    func updateNSView(_ view: DynamicArticleReaderRootView, context: Context) {
        context.coordinator.update(inputs, onOpenLink: onOpenLink, onOpenPictures: onOpenPictures)
    }

    static func dismantleNSView(
        _ view: DynamicArticleReaderRootView,
        coordinator: DynamicArticleReaderController
    ) {
        coordinator.tearDown()
    }
}
