import BiliApplication
import BiliModels
import BiliUI
import BiliVideoCollectionUI
import Foundation

/// 「全部」列表里一张动态卡片唯一消费的展示值：已格式化的文字、正文模型、图片引用与读屏描述，由
/// `DynamicCardPresentation.init(item:)` 从 `DynamicItem` 映射。
///
/// 卡片 ID 是动态的 `id_str`。决定卡片高度的只有 `layoutInput`（正文、主体、附加卡片与转发）；头部的相对时间与底栏的
/// 计数随卡片缓存（`NativeGridCardCache`）每分钟重新生成，变了也不重新测高。
struct DynamicCardPresentation: NativeGridCardPresentation {
    let id: String
    let dynamicID: DynamicID
    let author: DynamicCardAuthor
    let layoutInput: DynamicCardLayoutInput
    let footer: DynamicCardFooter
    /// 点赞写入的目标：动态 ID，视频动态另带 BVID。
    let likeTarget: DynamicLikeTarget
    let accessibilityLabel: String
    /// 列表里的卡片都能激活（进入详情页，或在浏览器里打开）；详情页里的卡片就是打开的那条，不能再激活。
    let isActivatable: Bool
}

/// 头部的作者：名字、头像引用与「时间 · 动作」一行；`memberID` 为 nil（剧集、合集更新）时头像与名字不可点。
struct DynamicCardAuthor: Equatable, Sendable {
    let memberID: Int64?
    let name: String
    /// 名字按大会员配色（`NativeMemberNameColor`）。
    let isVIP: Bool
    let avatar: CommentAssetReference?
    let subtitle: String
}

/// 决定卡片高度的全部输入：动态本身的内容、被转发的原动态与是否显示全文；测高缓存按它核对（`DynamicCardRendering`）。
struct DynamicCardLayoutInput: Equatable, Sendable {
    let content: DynamicCardContent
    let forward: DynamicCardForward?
    /// 详情页里显示全文：正文与原动态的正文都不截断，没有「全文」。
    let showsFullText: Bool

    /// 正文的行数上限；显示全文时为 nil。
    var maximumTextLines: Int? {
        showsFullText ? nil : DynamicCardGeometry.maximumTextLines
    }
}

/// 动态本身与被转发的原动态共用的内容：标题、正文、主体与附加卡片。
struct DynamicCardContent: Equatable, Sendable {
    let title: String?
    /// 正文；空文本为 nil。
    let text: CommentContent?
    /// 图片（专栏是封面）、内嵌视频或「在浏览器中打开」卡片；纯文字为 nil。
    let body: DynamicCardEmbed?
    /// 正文下方的附加卡片，只会是视频或「在浏览器中打开」。
    let attachment: DynamicCardEmbed?
}

/// 正文下方的一块内嵌内容。
enum DynamicCardEmbed: Equatable, Sendable {
    case pictures([CommentImage])
    case video(DynamicCardVideo)
    /// 应用里不展示的内容（直播、剧集、商品等）：一行「种类 · 标题 · 在浏览器中打开」。
    case browserOnly(text: String)
}

/// 内嵌视频卡：点开在应用内播放 `bvid`。
struct DynamicCardVideo: Equatable, Sendable {
    let bvid: String
    let title: String
    /// 封面的缩略图地址（`BiliImageThumbnail` 的视频封面尺寸），经网格的取图 port 加载。
    let coverURL: URL?
    let durationText: String?
    let viewCountText: String?
    let danmakuCountText: String?
    let accessibilityLabel: String
}

/// 被转发的原动态；`originalID` 是原动态的 ID（接口没给时为 nil，转发框点了与点卡片相同）。
enum DynamicCardForward: Equatable, Sendable {
    case available(
        originalID: DynamicID?,
        authorMemberID: Int64?,
        authorName: String,
        content: DynamicCardContent
    )
    /// 原动态已失效；`message` 是接口给的说明，没有时用本地的缺省文案。
    case unavailable(message: String)
}

/// 底栏三项的文字与读屏标签：没有计数时显示操作名。
struct DynamicCardFooter: Equatable, Sendable {
    let forwardTitle: String
    let forwardAccessibilityLabel: String
    let commentTitle: String
    let commentAccessibilityLabel: String
    let likeTitle: String
    let likeAccessibilityLabel: String
    let isLiked: Bool
}

extension DynamicCardPresentation {
    /// 按 `locale` 格式化时间、计数与文案；`now` 决定相对时间。
    ///
    /// `isDetail` 是详情页里的那张：显示全文、不能激活。
    init(
        item: DynamicItem,
        isDetail: Bool = false,
        now: Date = .now,
        locale: Locale = InterfaceLocale.current
    ) {
        let author = item.content.author
        let published = author.publishedAt.map {
            VideoMetadataFormatting.commentDate($0, relativeTo: now, locale: locale)
        }
        let content = DynamicCardContent(item.content, locale: locale)
        let forward = item.forward.map { DynamicCardForward($0, locale: locale) }
        let footer = DynamicCardFooter(item.stats, locale: locale)
        id = item.id.rawValue
        dynamicID = item.id
        self.author = DynamicCardAuthor(
            memberID: author.memberID,
            name: author.name,
            isVIP: author.isVIP,
            avatar: author.avatar,
            // 置顶的那条时间可能早于后面的，标出来免得像排错了顺序。
            subtitle: [
                item.isPinned ? LibraryFeatureStrings.localized("置顶", locale: locale) : nil,
                published,
                author.action
            ].compactMap(\.self).joined(separator: " · ")
        )
        layoutInput = DynamicCardLayoutInput(
            content: content,
            forward: forward,
            showsFullText: isDetail
        )
        isActivatable = !isDetail
        self.footer = footer
        let videoBVID: String? =
            if case .video(let video) = item.content.body { video.bvid } else { nil }
        likeTarget = DynamicLikeTarget(id: item.id, videoBVID: videoBVID)
        accessibilityLabel = ListFormatter.localizedString(
            byJoining: [author.name, published, author.action].compactMap(\.self)
                + content.spokenParts(locale: locale)
                + (forward?.spokenParts(locale: locale) ?? [])
                + [footer.commentAccessibilityLabel, footer.likeAccessibilityLabel]
        )
    }
}

extension DynamicCardContent {
    init(_ content: DynamicContent, locale: Locale) {
        title = content.title.flatMap { $0.isEmpty ? nil : $0 }
        text = content.text.flatMap { $0.message.isEmpty ? nil : $0 }
        switch content.body {
        case .pictures(let pictures), .article(let pictures):
            body = pictures.isEmpty ? nil : .pictures(pictures)
        case .video(let video):
            body = .video(DynamicCardVideo(video, locale: locale))
        case .browserOnly(let kind, let title):
            body = .browserOnly(
                text: DynamicCardEmbed.browserOnlyText(kind, title: title, locale: locale)
            )
        }
        switch content.attachment {
        case .video(let video):
            attachment = .video(DynamicCardVideo(video, locale: locale))
        case .browserOnly(let kind, let title):
            attachment = .browserOnly(
                text: DynamicCardEmbed.browserOnlyText(kind, title: title, locale: locale)
            )
        case nil:
            attachment = nil
        }
    }

    /// 读屏描述里的内容部分：标题或正文（正文超过 `spokenTextLimit` 时截短），再是主体与附加卡片。
    func spokenParts(locale: Locale) -> [String] {
        let message = text.map { String($0.message.prefix(Self.spokenTextLimit)) }
        return [title, message].compactMap(\.self)
            + [body, attachment].compactMap { $0?.spokenDescription(locale: locale) }
    }

    /// 读屏描述里正文的字数上限：卡片标签只用来认出是哪条动态，长文读完要很久；全文在打开的动态里读。
    private static let spokenTextLimit = 140
}

extension DynamicCardEmbed {
    fileprivate func spokenDescription(locale: Locale) -> String {
        switch self {
        case .pictures(let pictures):
            LibraryFeatureStrings.localized("\(pictures.count) 张图片", locale: locale)
        case .video(let video):
            video.accessibilityLabel
        case .browserOnly(let text):
            text
        }
    }

    /// 「种类 · 标题 · 在浏览器中打开」；没有标题时省掉中间一段。
    static func browserOnlyText(
        _ kind: DynamicBrowserOnlyKind,
        title: String?,
        locale: Locale
    ) -> String {
        [
            kind.localizedTitle(locale: locale),
            title.flatMap { $0.isEmpty ? nil : $0 },
            LibraryFeatureStrings.localized("在浏览器中打开", locale: locale)
        ].compactMap(\.self).joined(separator: " · ")
    }
}

extension DynamicBrowserOnlyKind {
    func localizedTitle(locale: Locale) -> String {
        switch self {
        case .live: LibraryFeatureStrings.localized("直播", locale: locale)
        case .episode: LibraryFeatureStrings.localized("剧集", locale: locale)
        case .course: LibraryFeatureStrings.localized("课程", locale: locale)
        case .music: LibraryFeatureStrings.localized("音频", locale: locale)
        case .reservation: LibraryFeatureStrings.localized("预约", locale: locale)
        case .goods: LibraryFeatureStrings.localized("商品", locale: locale)
        case .vote: LibraryFeatureStrings.localized("投票", locale: locale)
        case .game: LibraryFeatureStrings.localized("游戏", locale: locale)
        case .match: LibraryFeatureStrings.localized("赛事", locale: locale)
        case .paidContent: LibraryFeatureStrings.localized("充电专属", locale: locale)
        case .other: LibraryFeatureStrings.localized("其他内容", locale: locale)
        }
    }
}

extension DynamicCardVideo {
    /// 计数与时长的写法与「视频」列表的卡片相同（`DynamicVideoCard`）。
    init(_ video: DynamicVideo, locale: Locale) {
        bvid = video.bvid
        title = video.title
        coverURL = BiliImageThumbnail.url(video.coverURL, size: .videoCover)
        durationText = video.durationSeconds.map {
            VideoDurationFormatting.string(seconds: $0, locale: locale)
        }
        let viewCount = video.viewCount.map {
            VideoMetadataFormatting.compactCount($0, locale: locale)
        }
        let danmakuCount = video.danmakuCount.map {
            VideoMetadataFormatting.compactCount($0, locale: locale)
        }
        viewCountText = viewCount
        danmakuCountText = danmakuCount
        accessibilityLabel = ListFormatter.localizedString(
            byJoining: [
                LibraryFeatureStrings.localized("视频：\(video.title)", locale: locale),
                viewCount.map {
                    VideoMetadataFormatting.viewCountText(compactText: $0, locale: locale)
                },
                danmakuCount.map {
                    VideoMetadataFormatting.danmakuCountText(compactText: $0, locale: locale)
                },
                video.durationSeconds.map {
                    VideoCardAccessibilityText.duration(seconds: $0, locale: locale)
                }
            ].compactMap(\.self)
        )
    }
}

extension DynamicCardForward {
    init(_ forward: DynamicForward, locale: Locale) {
        switch forward {
        case .available(let originalID, let content, _):
            self = .available(
                originalID: originalID,
                authorMemberID: content.author.memberID,
                authorName: content.author.name,
                content: DynamicCardContent(content, locale: locale)
            )
        case .unavailable(let message):
            self = .unavailable(
                message: message.flatMap { $0.isEmpty ? nil : $0 }
                    ?? LibraryFeatureStrings.localized("原动态已失效", locale: locale)
            )
        }
    }

    fileprivate func spokenParts(locale: Locale) -> [String] {
        switch self {
        case .available(_, _, let authorName, let content):
            [LibraryFeatureStrings.localized("转发了 \(authorName) 的动态", locale: locale)]
                + content.spokenParts(locale: locale)
        case .unavailable(let message):
            [message]
        }
    }
}

extension DynamicCardFooter {
    init(_ stats: DynamicStats, locale: Locale) {
        func count(_ value: Int64) -> String? {
            value > 0 ? VideoMetadataFormatting.compactCount(value, locale: locale) : nil
        }
        let forwardName = LibraryFeatureStrings.localized("转发", locale: locale)
        let commentName = LibraryFeatureStrings.localized("评论", locale: locale)
        let likeName = LibraryFeatureStrings.localized("赞", locale: locale)
        forwardTitle = count(stats.forwardCount) ?? forwardName
        commentTitle = count(stats.commentCount) ?? commentName
        likeTitle = count(stats.likeCount) ?? likeName
        forwardAccessibilityLabel =
            count(stats.forwardCount).map {
                LibraryFeatureStrings.localized("转发 \($0)", locale: locale)
            } ?? forwardName
        commentAccessibilityLabel =
            count(stats.commentCount).map {
                LibraryFeatureStrings.localized("评论 \($0)", locale: locale)
            } ?? commentName
        likeAccessibilityLabel =
            count(stats.likeCount).map {
                LibraryFeatureStrings.localized("赞 \($0)", locale: locale)
            } ?? likeName
        isLiked = stats.viewerLiked
    }
}
