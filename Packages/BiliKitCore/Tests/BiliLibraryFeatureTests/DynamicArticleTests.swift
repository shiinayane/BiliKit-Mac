import AppKit
import BiliApplication
import BiliCommentsUI
import BiliModels
import Testing

@testable import BiliLibraryFeature

/// 固定专栏阅读栏的契约。
///
/// 打开专栏按动态 ID 读一次正文；换成另一篇后前一篇迟到的结果不显示，同一篇重开不重读，关闭后回到空闲；读到正文的那一篇
/// 按 cv 号记入观看历史一次。排出的整篇里，
/// 每段的链接都指向自己那一段的目标（拼接时序号顺延），作者的样式落在对应文字上，图片按序号打开、不超过栏宽，极端的
/// 像素尺寸也排出有限的大小。
@Suite
@MainActor
struct DynamicArticleTests {
    @Test
    func aStaleArticleIsDroppedAndTheSameArticleIsNotReloaded() async throws {
        let second = try Self.article(id: "2", blocks: [])
        let repository = DynamicArticleRepositoryStub(
            results: ["1": .article(try Self.article(id: "1", blocks: [])), "2": .article(second)],
            suspendedIDs: ["1"]
        )
        var reported: [Int64] = []
        let model = DynamicDetailModel(
            comments: PlaybackCommentsViewModel(
                useCase: CommentUseCase(repository: CommentRepositoryStub())
            ),
            rendering: makeDynamicCardRendering(),
            articleUseCase: DynamicArticleUseCase(repository: repository),
            reportArticleRead: { reported.append($0) }
        )

        model.open(try Self.item(id: "1"))
        try await repository.waitUntilCallCount(1)
        model.open(try Self.item(id: "2"))
        try await repository.waitUntilReturnCount(1)
        await repository.release("1")
        try await repository.waitUntilReturnCount(2)
        await Self.settle()

        #expect(model.article == .loaded(second))
        model.open(try Self.item(id: "2"))
        await Self.settle()
        #expect(await repository.requestedIDs == ["1", "2"])
        // 读到正文的那一篇按 cv 号记入观看历史一次；被丢弃的旧结果与重开同一篇都不记。
        #expect(reported == [2])

        model.close()
        #expect(model.article == .idle)
    }

    /// 接口给的像素尺寸不可信：极窄或极长的比例也排出至少 1 点宽、高宽比有上限的图，换算请求像素时不溢出。
    @Test(arguments: [(1, Int.max), (2, Int.max), (Int.max, 1), (1, 1)])
    func extremePictureSizesStayDrawable(pixelWidth: Int, pixelHeight: Int) {
        let size = DynamicArticleGeometry.pictureSize(
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            column: 608
        )

        #expect(size.width >= 1 && size.width <= 608)
        #expect(size.height >= 1)
        #expect(size.height <= size.width * DynamicArticleGeometry.maximumPictureAspectRatio)
    }

    @Test
    func eachParagraphsLinkOpensItsOwnTargetAndStylesLandOnTheirText() throws {
        let first = CommentLinkTarget.video(bvid: "BV1First", page: nil, startSeconds: nil)
        let second = CommentLinkTarget.video(bvid: "BV1Second", page: nil, startSeconds: nil)
        let article = try Self.article(
            id: "1",
            blocks: [
                .text(Self.text("看第一个", link: (1, 3), first), alignment: .natural),
                .pictures([DynamicCardFixture.picture(width: 2_000, height: 1_000)]),
                .text(
                    Self.text(
                        "粗体第二个",
                        link: (2, 3),
                        second,
                        styles: [
                            DynamicArticleStyleSpan(
                                range: CommentTextRange(location: 0, length: 2),
                                style: DynamicArticleTextStyle(isBold: true)
                            )
                        ]
                    ),
                    alignment: .natural
                )
            ]
        )

        let document = DynamicArticleDocument(
            article: article,
            title: "标题",
            byline: "作者",
            bodySize: 17,
            column: 608,
            rendering: makeDynamicCardRendering()
        )

        let string = document.attributedString
        let text = string.string as NSString
        let secondLink = string.attribute(
            .link,
            at: text.range(of: "第二个").location,
            effectiveRange: nil
        )
        #expect(
            NativePlaybackTextLinks.target(for: secondLink as Any, in: document.linkTargets)
                == second
        )
        let firstLink = string.attribute(
            .link,
            at: text.range(of: "第一个").location,
            effectiveRange: nil
        )
        #expect(
            NativePlaybackTextLinks.target(for: firstLink as Any, in: document.linkTargets) == first
        )

        let bold = try #require(
            string.attribute(.font, at: text.range(of: "粗体").location, effectiveRange: nil)
                as? NSFont
        )
        #expect(
            NSFontManager.shared.weight(of: bold)
                > NSFontManager.shared.weight(of: .systemFont(ofSize: 17))
        )

        #expect(document.pictures.map(\.size.width) == [608])
        var pictureIndexes: [Int] = []
        string.enumerateAttribute(
            .attachment,
            in: NSRange(location: 0, length: string.length)
        ) { value, range, _ in
            guard value != nil,
                let link = string.attribute(.link, at: range.location, effectiveRange: nil)
            else { return }
            if let index = DynamicArticleDocument.pictureIndex(for: link) {
                pictureIndexes.append(index)
            }
        }
        #expect(pictureIndexes == [0])
    }

    private static func text(
        _ message: String,
        link: (location: Int, length: Int),
        _ target: CommentLinkTarget,
        styles: [DynamicArticleStyleSpan] = []
    ) -> DynamicArticleText {
        DynamicArticleText(
            content: CommentContent(
                message: message,
                links: [
                    CommentLink(
                        range: CommentTextRange(location: link.location, length: link.length),
                        target: target
                    )
                ]
            ),
            styles: styles
        )
    }

    private static func article(id: String, blocks: [DynamicArticleBlock]) throws -> DynamicArticle
    {
        DynamicArticle(id: try #require(DynamicID(rawValue: id)), title: nil, blocks: blocks)
    }

    private static func item(id: String) throws -> DynamicItem {
        DynamicItem(
            id: try #require(DynamicID(rawValue: id)),
            content: DynamicContent(
                author: DynamicAuthor(memberID: 1, name: "作者"),
                title: "专栏",
                body: .article(covers: [])
            ),
            stats: DynamicStats(forwardCount: 0, commentCount: 0, likeCount: 0, viewerLiked: false),
            commentSubject: CommentSubjectIdentity(type: 12, oid: try #require(Int64(id)))
        )
    }

    /// 让模型在主线程上写回读取结果：读取 Task 返回后还要回到主 actor 才写状态。
    private static func settle() async {
        for _ in 0..<10 { await Task.yield() }
    }
}
