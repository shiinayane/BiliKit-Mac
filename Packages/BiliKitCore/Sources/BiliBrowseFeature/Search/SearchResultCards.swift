import BiliApplication
import BiliModels
import BiliUI
import BiliVideoCollectionUI
import Foundation

/// 专栏搜索结果到原生视频卡片的映射：封面上是阅读数与点赞数，右下角「专栏」，底部是作者与发布日期；接口不给作者头像，
/// 所以不显示头像位。
enum SearchArticleCard {
    static func presentation(
        _ article: SearchArticle,
        locale: Locale = InterfaceLocale.current
    ) -> NativeVideoCardPresentation {
        let kind = BrowseFeatureStrings.localized("专栏", locale: locale)
        let date = VideoMetadataFormatting.publishedDate(article.publishedAt, locale: locale)
        let views = VideoMetadataFormatting.compactCount(article.viewCount, locale: locale)
        let likes = VideoMetadataFormatting.compactCount(article.likeCount, locale: locale)
        let author = article.authorName.isEmpty ? nil : article.authorName
        return NativeVideoCardPresentation(
            id: article.id,
            title: article.title,
            coverURL: BiliImageThumbnail.url(article.coverURL, size: .videoCover),
            avatarURL: nil,
            showsAvatar: false,
            coverMetrics: [
                NativeVideoCardMetric(text: views, systemImage: "eye.fill"),
                NativeVideoCardMetric(text: likes, systemImage: "hand.thumbsup.fill")
            ],
            coverTrailingText: kind,
            footerLeadingText: [author, date].compactMap(\.self).joined(separator: " · "),
            accessibilityLabel: ListFormatter.localizedString(
                byJoining: [
                    article.title,
                    kind,
                    author,
                    BrowseFeatureStrings.localized("阅读 \(views)", locale: locale),
                    BrowseFeatureStrings.localized("点赞 \(likes)", locale: locale),
                    date
                ].compactMap(\.self)
            )
        )
    }
}

/// 用户搜索结果（与综合的置顶用户）的文字：人物卡片的展示值与名字下面那一行。
enum SearchUserCard {
    static func presentation(
        _ user: SearchUser,
        locale: Locale = InterfaceLocale.current
    ) -> NativePersonCardPresentation {
        NativePersonCardPresentation(
            id: user.id,
            name: UploaderProfileUseCase.singleLine(user.owner.name) ?? "",
            avatarURL: user.owner.avatarURL,
            // 搜索结果不给大会员状态，名字按普通配色。
            isVIP: false,
            subtitle: subtitle(user, locale: locale)
        )
    }

    /// 粉丝数，后面是认证说明（比签名更能说明这是谁），没有认证时是签名；都规整成一行。
    static func subtitle(_ user: SearchUser, locale: Locale = InterfaceLocale.current) -> String {
        let fans = BrowseFeatureStrings.localized(
            "\(VideoMetadataFormatting.compactCount(user.fanCount, locale: locale))粉丝",
            locale: locale
        )
        let detail =
            UploaderProfileUseCase.singleLine(user.officialDescription)
            ?? UploaderProfileUseCase.singleLine(user.signature)
        return detail.map { "\(fans) · \($0)" } ?? fans
    }
}
