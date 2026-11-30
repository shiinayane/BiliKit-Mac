import Foundation

/// 一篇专栏（长文）的正文：标题与按顺序的段落块，由 `opus/detail` 按动态 ID 读出。
///
/// 作者、时间与评论区不在这里：它们取自列表里的那条动态（`DynamicItem`），详情页侧栏也读那一份。
public struct DynamicArticle: Sendable, Equatable {
    public let id: DynamicID
    public let title: String?
    public let blocks: [DynamicArticleBlock]

    public init(id: DynamicID, title: String?, blocks: [DynamicArticleBlock]) {
        self.id = id
        self.title = title
        self.blocks = blocks
    }
}

/// 正文里的一块。
///
/// 认不出的段落类型是 `.unsupported`（阅读栏显示一行提示），不让整篇读取失败。
public enum DynamicArticleBlock: Sendable, Equatable {
    case text(DynamicArticleText, alignment: DynamicArticleAlignment)
    case heading(DynamicArticleText)
    case quote(DynamicArticleText)
    /// 一组图片，按接口顺序；地址不合规的图不占位。
    case pictures([CommentImage])
    case divider
    case list(ordered: Bool, items: [DynamicArticleListItem])
    /// 代码块：原文，按等宽字体显示。
    case code(String)
    /// 应用里不展示的卡片（投票、商品、直播、视频卡等）：接口给的标题（没有时为 nil），阅读栏显示一行说明。
    case browserOnly(title: String?)
    case unsupported
}

public enum DynamicArticleAlignment: Sendable, Equatable {
    case natural
    case center
    case trailing
}

/// 一段文字：评论正文的同一模型（文字、表情与链接，渲染与链接路由都与评论相同），加上各片文字的样式。
///
/// `styles` 的范围按 UTF-16 计、落在 `content.message` 里，彼此不重叠；没有覆盖到的文字（链接、表情、公式）按正文默认样式。
public struct DynamicArticleText: Sendable, Equatable {
    public let content: CommentContent
    public let styles: [DynamicArticleStyleSpan]

    public init(content: CommentContent, styles: [DynamicArticleStyleSpan]) {
        self.content = content
        self.styles = styles
    }
}

public struct DynamicArticleStyleSpan: Sendable, Equatable {
    public let range: CommentTextRange
    public let style: DynamicArticleTextStyle

    public init(range: CommentTextRange, style: DynamicArticleTextStyle) {
        self.range = range
        self.style = style
    }
}

/// 一片文字的样式；字号是相对正文的档位，正文字号由阅读栏决定（用户可调）。
public struct DynamicArticleTextStyle: Sendable, Equatable {
    public enum Size: Sendable, Equatable {
        case small
        case regular
        case large
        case extraLarge
    }

    public let size: Size
    public let isBold: Bool
    public let isItalic: Bool
    public let isStrikethrough: Bool
    public let isUnderlined: Bool
    /// 作者给的文字颜色；没有时用系统文字色。
    public let color: DynamicArticleColor?

    public init(
        size: Size = .regular,
        isBold: Bool = false,
        isItalic: Bool = false,
        isStrikethrough: Bool = false,
        isUnderlined: Bool = false,
        color: DynamicArticleColor? = nil
    ) {
        self.size = size
        self.isBold = isBold
        self.isItalic = isItalic
        self.isStrikethrough = isStrikethrough
        self.isUnderlined = isUnderlined
        self.color = color
    }
}

/// 作者给的文字颜色：浅色外观与深色外观各一个 sRGB 值（`0xRRGGBB`）；接口没给深色值时深色外观也用浅色值。
public struct DynamicArticleColor: Sendable, Equatable {
    public let light: UInt32
    public let dark: UInt32?

    public init(light: UInt32, dark: UInt32?) {
        self.light = light
        self.dark = dark
    }
}

/// 列表的一项：缩进级别（从 1 起）、有序列表的序号与文字。
public struct DynamicArticleListItem: Sendable, Equatable {
    public let level: Int
    public let order: Int?
    public let text: DynamicArticleText

    public init(level: Int, order: Int?, text: DynamicArticleText) {
        self.level = level
        self.order = order
        self.text = text
    }
}
