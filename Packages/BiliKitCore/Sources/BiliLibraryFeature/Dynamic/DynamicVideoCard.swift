import BiliModels
import BiliUI
import BiliVideoCollectionUI
import Foundation

/// 动态页「视频」列表的卡片：主体是视频的动态映射为视频卡片，卡片 ID 是 BVID，选中即播放这个视频。
///
/// 封面上是播放与弹幕数（接口给的文字认不出时省略）和时长，页脚左侧作者名（有空间的作者可点，打开空间）、右侧发布时间（与首页、空间投稿同一写法，
/// `VideoMetadataFormatting.publishedDate`）。不显示头像：作者头像是只有 BiliAPI 的解析器能转成地址的
/// `CommentAssetReference`（见 SECURITY-MODEL §4），视频卡片不拿解析器。主体不是视频的动态没有卡片：「视频」列表只返回
/// 视频主体，其他主体只在「全部」列表里出现。同一个视频可能出现在两条动态里（列表按动态 ID 去重），网格按卡片 ID
/// 只留第一张（`NativeCardContents`）。无状态。
enum DynamicVideoCard {
    static func presentation(
        _ item: DynamicItem,
        locale: Locale = InterfaceLocale.current
    ) -> NativeVideoCardPresentation? {
        guard case .video(let video) = item.content.body else { return nil }
        let author = item.content.author
        let viewCount = video.viewCount.map {
            VideoMetadataFormatting.compactCount($0, locale: locale)
        }
        let danmakuCount = video.danmakuCount.map {
            VideoMetadataFormatting.compactCount($0, locale: locale)
        }
        let published = author.publishedAt.map {
            VideoMetadataFormatting.publishedDate($0, locale: locale)
        }
        let metrics = [
            viewCount.map { NativeVideoCardMetric(text: $0, systemImage: "play.fill") },
            danmakuCount.map { NativeVideoCardMetric(text: $0, systemImage: "text.bubble.fill") }
        ].compactMap(\.self)
        let spoken = [
            video.title,
            author.name,
            viewCount.map {
                VideoMetadataFormatting.viewCountText(compactText: $0, locale: locale)
            },
            danmakuCount.map {
                VideoMetadataFormatting.danmakuCountText(compactText: $0, locale: locale)
            },
            video.durationSeconds.map {
                VideoCardAccessibilityText.duration(seconds: $0, locale: locale)
            },
            published
        ].compactMap(\.self)
        return NativeVideoCardPresentation(
            id: video.bvid,
            title: video.title,
            coverURL: BiliImageThumbnail.url(video.coverURL, size: .videoCover),
            avatarURL: nil,
            showsAvatar: false,
            coverMetrics: metrics,
            coverTrailingText: video.durationSeconds.map {
                VideoDurationFormatting.string(seconds: $0, locale: locale)
            },
            footerLeadingText: author.name,
            footerTrailingText: published,
            accessibilityLabel: ListFormatter.localizedString(byJoining: spoken),
            owner: author.memberID.map { NativeVideoCardOwner(memberID: $0, name: author.name) }
        )
    }
}
