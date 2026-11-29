import BiliApplication
import BiliModels
import BiliVideoCollectionUI
import Foundation
import Testing

@testable import BiliLibraryFeature

/// 动态的视频卡片：卡片 ID 是视频的 BV 号（选中即播放它），封面上有能解析出的播放、弹幕数与时长，页脚是作者与发布
/// 时间，不显示头像；主体不是视频的动态没有卡片。
struct DynamicVideoCardTests {
    private static let locale = Locale(identifier: "zh-Hans")

    @Test
    func videoBodyBecomesAPlayableCardKeyedByBVID() throws {
        let item = DynamicItem(
            id: try #require(DynamicID(rawValue: "1001")),
            content: DynamicContent(
                author: DynamicAuthor(
                    memberID: 7,
                    name: "动态作者",
                    publishedAt: Date(timeIntervalSince1970: 1_700_000_000)
                ),
                body: .video(
                    DynamicVideo(
                        bvid: "BV1DynCard",
                        title: "动态里的视频",
                        durationSeconds: 125,
                        viewCount: 18_000,
                        danmakuCount: 300
                    )
                )
            ),
            stats: DynamicStats(forwardCount: 0, commentCount: 0, likeCount: 0, viewerLiked: false)
        )

        let card = try #require(DynamicVideoCard.presentation(item, locale: Self.locale))

        #expect(card.id == "BV1DynCard")
        #expect(card.isActivatable)
        #expect(card.title == "动态里的视频")
        #expect(card.coverMetrics.map(\.systemImage) == ["play.fill", "text.bubble.fill"])
        #expect(card.coverTrailingText == "2:05")
        #expect(card.footerLeadingText == "动态作者")
        #expect(card.footerTrailingText != nil)
        #expect(!card.showsAvatar)
        #expect(card.avatarURL == nil)
    }

    /// 认不出的计数、没有的时长与发布时间都不显示，不写成 0。
    @Test
    func missingCountsDurationAndTimeAreOmitted() throws {
        let card = try #require(
            DynamicVideoCard.presentation(
                try dynamicItem(id: "1002", bvid: "BV1DynBare"),
                locale: Self.locale
            )
        )

        #expect(card.coverMetrics.isEmpty)
        #expect(card.coverTrailingText == nil)
        #expect(card.footerTrailingText == nil)
    }

    @Test(arguments: [
        DynamicBody.pictures([]),
        .article(covers: []),
        .browserOnly(.live, title: "直播间")
    ])
    func nonVideoBodyHasNoCard(body: DynamicBody) throws {
        let item = DynamicItem(
            id: try #require(DynamicID(rawValue: "1003")),
            content: DynamicContent(author: DynamicAuthor(memberID: 7, name: "动态作者"), body: body),
            stats: DynamicStats(forwardCount: 0, commentCount: 0, likeCount: 0, viewerLiked: false)
        )

        #expect(DynamicVideoCard.presentation(item, locale: Self.locale) == nil)
    }
}
