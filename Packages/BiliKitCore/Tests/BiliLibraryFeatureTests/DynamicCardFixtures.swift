import AppKit
import BiliCommentsUI
import BiliModels
import BiliVideoCollectionUI
import Foundation
import Testing

@testable import BiliLibraryFeature

/// 本 target 唯一的取图替身：两个 port 都不命中缓存、加载都返回 nil，卡片只显示占位。
struct StubDynamicImageLoader: VideoDetailImageLoading, NativeVideoImageLoading {
    func cachedImage(for url: URL, purpose: VideoDetailImagePurpose) -> CGImage? { nil }
    func cachedAnimation(for url: URL, purpose: VideoDetailImagePurpose) -> NativeAnimatedImage? {
        nil
    }
    func image(for url: URL, purpose: VideoDetailImagePurpose) async -> VideoDetailImage? { nil }
    func originalData(for url: URL, purpose: VideoDetailImagePurpose) async -> Data? { nil }
    func cachedImage(for url: URL, kind: NativeVideoCardImageKind) -> CGImage? { nil }
    func image(for url: URL, kind: NativeVideoCardImageKind) async -> NativeVideoCardImage? { nil }
}

/// 动态卡片测试的内容：各种正文、图片、内嵌与转发的组合，每张都有作者与计数。
enum DynamicCardFixture: String, CaseIterable, CustomTestStringConvertible {
    case shortText
    case longText
    case singlePicture
    case singleLongPicture
    case twoPictures
    case fourPictures
    case ninePictures
    case forwardWithVideo
    case deletedForward
    case browserOnly
    case articleWithAttachment

    var testDescription: String { rawValue }

    func item() throws -> DynamicItem {
        let author = DynamicAuthor(
            memberID: 42,
            name: "动态作者",
            action: "投稿了视频",
            publishedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let content: DynamicContent
        var forward: DynamicForward?
        switch self {
        case .shortText:
            content = DynamicContent(
                author: author,
                text: Self.text("今天天气不错。"),
                body: .pictures([])
            )
        case .longText:
            content = DynamicContent(author: author, text: Self.longMessage, body: .pictures([]))
        case .singlePicture:
            content = DynamicContent(
                author: author,
                text: Self.text("一张图"),
                body: .pictures([Self.picture(width: 1_200, height: 800)])
            )
        case .singleLongPicture:
            content = DynamicContent(
                author: author,
                body: .pictures([Self.picture(width: 600, height: 6_000)])
            )
        case .twoPictures:
            content = DynamicContent(author: author, body: .pictures(Self.pictures(2)))
        case .fourPictures:
            content = DynamicContent(
                author: author,
                text: Self.text("四张"),
                body: .pictures(Self.pictures(4))
            )
        case .ninePictures:
            content = DynamicContent(author: author, body: .pictures(Self.pictures(9)))
        case .forwardWithVideo:
            content = DynamicContent(author: author, text: Self.text("转发一下"), body: .pictures([]))
            forward = .available(
                id: DynamicID(rawValue: "77"),
                content: DynamicContent(
                    author: DynamicAuthor(memberID: 7, name: "原作者"),
                    text: Self.longMessage,
                    body: .video(
                        DynamicVideo(
                            bvid: "BV1Fixture",
                            title: "一个视频的标题，可能很长很长很长很长很长很长很长",
                            durationSeconds: 125,
                            viewCount: 12_000,
                            danmakuCount: 300
                        )
                    )
                ),
                commentSubject: nil
            )
        case .deletedForward:
            content = DynamicContent(author: author, text: Self.text("原动态没了"), body: .pictures([]))
            forward = .unavailable(message: "源动态已被作者删除")
        case .browserOnly:
            content = DynamicContent(
                author: author,
                text: Self.text("直播中"),
                body: .browserOnly(.live, title: "晚间直播")
            )
        case .articleWithAttachment:
            content = DynamicContent(
                author: author,
                title: "一篇专栏的标题",
                text: Self.text("专栏的摘要文字，一两行。"),
                body: .article(covers: [Self.picture(width: 800, height: 450)]),
                attachment: .browserOnly(.reservation, title: "预约")
            )
        }
        return DynamicItem(
            id: try #require(DynamicID(rawValue: "100\(Self.allCases.firstIndex(of: self) ?? 0)")),
            content: content,
            forward: forward,
            stats: DynamicStats(
                forwardCount: 3,
                commentCount: 12,
                likeCount: 1_234,
                viewerLiked: true
            )
        )
    }

    /// 远超 6 行的正文。
    static var longMessage: CommentContent {
        text(String(repeating: "这是一段很长的动态正文，用来检查截断。", count: 40))
    }

    static func text(_ message: String) -> CommentContent {
        CommentContent(message: message)
    }

    static func picture(width: Int, height: Int) -> CommentImage {
        CommentImage(
            asset: fixtureAsset(),
            pixelWidth: width,
            pixelHeight: height
        )
    }

    static func pictures(_ count: Int) -> [CommentImage] {
        (0..<count).map {
            CommentImage(asset: fixtureAsset(), position: $0, pixelWidth: 800, pixelHeight: 800)
        }
    }

    /// 每次指向不同的 `example.invalid` 地址；解析器替身不解析它。
    private static func fixtureAsset() -> CommentAssetReference {
        guard let url = URL(string: "https://example.invalid/dynamic/\(UUID().uuidString)") else {
            preconditionFailure("fixture 地址必须合法")
        }
        return CommentAssetReference(remoteURL: url)
    }
}

/// 卡片测试共用的渲染资源：图片都不解析，正文渲染器照常工作。
@MainActor
func makeDynamicCardRendering() -> DynamicCardRendering {
    DynamicCardRendering(imagePipeline: StubDynamicImageLoader(), resolveURL: { _, _ in nil })
}
