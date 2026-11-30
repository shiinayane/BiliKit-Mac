import AppKit
import BiliVideoCollectionUI

/// 动态卡片的唯一几何来源：卡片排版（`DynamicCardLayout`）、卡片视图与网格的列宽都只取这里的值。
enum DynamicCardGeometry {
    /// 阅读文字的宽度：卡片正文、标题与内嵌内容都排在这个宽度里；将来的专栏长文阅读栏也用同一宽度，两处读起来一样宽。
    ///
    /// 608 让 14pt 中文一行约 43 字，接近舒适阅读的上限；调大则长句更难换行回看，调小则同样的正文更早截断。
    static let readingTextWidth: CGFloat = 608
    static let cardPadding: CGFloat = 16
    /// 卡片的最大宽度：阅读宽度加两侧内边距；窄窗口时单列随视口收窄，不铺满宽窗口。
    static var maximumCardWidth: CGFloat { readingTextWidth + cardPadding * 2 }

    static let avatarSide: CGFloat = 40
    static let avatarTextSpacing: CGFloat = 12
    /// 名字与「时间 · 动作」两行的顶边（相对头像顶边）与行高；两行合起来与头像等高。
    static let nameTop: CGFloat = 2
    static let nameHeight: CGFloat = 18
    static let subtitleTop: CGFloat = 22
    static let subtitleHeight: CGFloat = 16
    /// 头部、正文各段、底栏之间的间距。
    static let sectionSpacing: CGFloat = 10

    /// 正文最多显示的行数，超过时截断并给「全文」；不原地展开，全文在动态页里看。
    ///
    /// 6 行（14pt 正文约 130pt 高）让一屏能看到两三条动态；调大则长文动态占满一屏，调小则短动态也常被截断。
    static let maximumTextLines = 6
    /// 「全文」与正文末行的间距与行高。
    static let moreSpacing: CGFloat = 2
    static let moreHeight: CGFloat = 18

    static let pictureGap: CGFloat = 4
    static let pictureCornerRadius: CGFloat = 6
    /// 图片还没到时的底色：卡片的图片格子与专栏正文的图片共用。
    static var picturePlaceholderColor: NSColor { .secondaryLabelColor.withDynamicAlpha(0.06) }
    /// 单张图片放进的方框边长：按原比例缩进 280×280，不放大到正文宽度，与官方客户端的小图观感一致。
    static let singlePictureBox: CGFloat = 280
    /// 高宽比超过它的图算长图：按这个比例裁出顶部并标「长图」，不把整张长图排进卡片。
    static let longPictureRatio: CGFloat = 2.6
    /// 多张图片九宫格里每格的最大边长；调大则四张图的两列格子过大，调小则三列在宽卡片里显得零碎。
    static let gridTileMaximum: CGFloat = 200
    /// 「长图」角标距格子右下角的边距、左右内边距与字号。
    static let longBadgeInset: CGFloat = 4
    static let longBadgePadding: CGFloat = 4
    static let longBadgeFontSize: CGFloat = 10

    /// 内嵌视频卡：16:9 封面宽 200、高 113，标题与数据排在封面右侧。
    static let videoCoverWidth: CGFloat = 200
    static let videoHeight: CGFloat = 113
    static let videoTextInset: CGFloat = 12
    static let videoTitleLines = 2
    static let videoStatsHeight: CGFloat = 18
    static let videoBadgeInset: CGFloat = 6
    static let embedCornerRadius: CGFloat = 8

    /// 被转发的原动态所在的灰底圆角框：内边距、作者一行的行高与它到原动态正文的间距。
    static let forwardPadding: CGFloat = 12
    static let forwardHeaderHeight: CGFloat = 18
    static let forwardHeaderSpacing: CGFloat = 6

    /// 「在浏览器中打开」卡片（直播、剧集、商品等）的高度与左右内边距。
    static let browserOnlyHeight: CGFloat = 36
    static let browserOnlyInset: CGFloat = 12

    /// 底栏三列的行高，也是三项操作的点击区高度；与评论元信息一行的点击区相当。
    static let footerHeight: CGFloat = 24
    /// 底栏每项操作左右向外延伸的点击区宽度。
    static let footerHitPadding: CGFloat = 8
    static let footerColumnCount = 3

    static var nameFont: NSFont { .systemFont(ofSize: 13, weight: .semibold) }
    static var secondaryFont: NSFont { .systemFont(ofSize: 12) }
    static var titleFont: NSFont { .systemFont(ofSize: 15, weight: .semibold) }
    static var moreFont: NSFont { .systemFont(ofSize: 13, weight: .medium) }
    static var videoTitleFont: NSFont { .systemFont(ofSize: 14, weight: .medium) }
    static var forwardAuthorFont: NSFont { .systemFont(ofSize: 13, weight: .medium) }
    static var forwardMessageFont: NSFont { .systemFont(ofSize: 13) }
    static var footerFont: NSFont { .preferredFont(forTextStyle: .callout) }
}
