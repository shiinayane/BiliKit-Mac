import AppKit
import BiliCommentsUI
import BiliModels

/// 一篇专栏排成的富文本：阅读栏的文本视图整篇显示它，文字可以跨段选择。
///
/// 文字段落经评论的正文渲染器（`NativePlaybackCommentTextRenderer`）渲染，表情、@ 与链接与评论同一外观与同一条链接路由；
/// 各段的链接序号拼接时顺延（`NativePlaybackTextLinks.shiftIndexes`），`linkTargets` 是整篇的目标。图片是固定尺寸的附件，
/// 链接值是 `picturePrefix` 加序号，点开交给图片预览。图片附件透明、只占位置，图由阅读栏盖在附件上的显示层显示
/// （`DynamicArticlePictureView`）；表情与图片都由阅读栏加载（`emoteLoads`、`pictures`）。
@MainActor
struct DynamicArticleDocument {
    /// 一张正文图片：附件在整篇里的字符位置、资源与显示尺寸。
    struct Picture {
        let characterIndex: Int
        let image: CommentImage
        let size: CGSize
    }

    static let picturePrefix = "bilikit-article-picture-"

    let attributedString: NSAttributedString
    let linkTargets: [CommentLinkTarget]
    /// 各段渲染出的待加载表情与链接图标。
    let emoteLoads: [NativePlaybackCommentTextRenderer.RenderedText]
    let pictures: [Picture]

    /// 点击时系统交回的链接值对应的正文图片序号；不是图片时为 nil。
    static func pictureIndex(for value: Any) -> Int? {
        guard let value = value as? String, value.hasPrefix(picturePrefix) else { return nil }
        return Int(value.dropFirst(picturePrefix.count))
    }
}

extension DynamicArticleDocument {
    /// 按正文字号与栏宽排出整篇；`title` 是正文给的标题（没有时用列表条目的标题），`byline` 是作者与时间一行。
    init(
        article: DynamicArticle,
        title: String?,
        byline: String,
        bodySize: CGFloat,
        column: CGFloat,
        rendering: DynamicCardRendering
    ) {
        var builder = Builder(
            articleID: article.id.rawValue,
            bodySize: bodySize,
            column: column,
            renderer: rendering.textRenderer
        )
        if let title = title ?? article.title {
            builder.appendPlain(
                title,
                font: .systemFont(ofSize: bodySize + G.titleSizeIncrease, weight: .bold)
            )
        }
        builder.appendPlain(
            byline,
            font: .systemFont(ofSize: G.bylineFontSize),
            color: .secondaryLabelColor,
            spacingAfter: G.bylineSpacing
        )
        for (index, block) in article.blocks.enumerated() {
            builder.append(block, index: index)
        }
        // 标题、作者行与列表序号不经评论渲染器，整篇再过一遍；已处理过的括号不变。
        NativePlaybackSidebarTextLayout.keepOpeningBracketsWhole(in: builder.output)
        attributedString = builder.output
        linkTargets = builder.linkTargets
        emoteLoads = builder.emoteLoads
        pictures = builder.pictures
    }
}

private typealias G = DynamicArticleGeometry

/// 逐块追加的排版状态；只在 `DynamicArticleDocument.init` 里用一次。
@MainActor
private struct Builder {
    let articleID: String
    let bodySize: CGFloat
    let column: CGFloat
    let renderer: NativePlaybackCommentTextRenderer
    var output = NSMutableAttributedString()
    var linkTargets: [CommentLinkTarget] = []
    var emoteLoads: [NativePlaybackCommentTextRenderer.RenderedText] = []
    var pictures: [DynamicArticleDocument.Picture] = []

    init(
        articleID: String,
        bodySize: CGFloat,
        column: CGFloat,
        renderer: NativePlaybackCommentTextRenderer
    ) {
        self.articleID = articleID
        self.bodySize = bodySize
        self.column = column
        self.renderer = renderer
    }

    private var bodyFont: NSFont { .systemFont(ofSize: bodySize) }

    mutating func append(_ block: DynamicArticleBlock, index: Int) {
        switch block {
        case .text(let text, let alignment):
            appendText(text, index: index, style: blockStyle(alignment: alignment))
        case .heading(let text):
            appendText(
                text,
                index: index,
                font: .systemFont(ofSize: bodySize + G.largeSizeIncrease, weight: .semibold),
                style: paragraphStyle(lineHeightMultiple: 1.3)
            )
        case .quote(let text):
            appendText(
                text,
                index: index,
                color: .secondaryLabelColor,
                style: blockStyle(indent: G.indentStep)
            )
        case .pictures(let images):
            for image in images { appendPicture(image) }
        case .divider:
            appendPlain(
                "\u{2014}\u{2014}\u{2014}",
                font: bodyFont,
                color: .tertiaryLabelColor,
                alignment: .center
            )
        case .list(let ordered, let items):
            for item in items { appendListItem(item, ordered: ordered, index: index) }
        case .code(let code):
            appendPlain(
                code,
                font: .monospacedSystemFont(ofSize: bodySize * G.codeFontScale, weight: .regular),
                background: .quaternaryLabelColor
            )
        case .browserOnly(let title):
            appendPlain(
                title.map { LibraryFeatureStrings.localized("「\($0)」在浏览器中查看") }
                    ?? LibraryFeatureStrings.localized("这里有一张卡片，在浏览器中查看"),
                font: .systemFont(ofSize: bodySize - G.smallSizeDecrease),
                color: .secondaryLabelColor
            )
        case .unsupported:
            appendPlain(
                LibraryFeatureStrings.localized("这一段暂时显示不了，可以在浏览器中查看"),
                font: .systemFont(ofSize: bodySize - G.smallSizeDecrease),
                color: .secondaryLabelColor
            )
        }
    }

    mutating func appendPlain(
        _ text: String,
        font: NSFont,
        color: NSColor = .labelColor,
        alignment: NSTextAlignment = .natural,
        background: NSColor? = nil,
        spacingAfter: CGFloat? = nil
    ) {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraphStyle(
                alignment: alignment,
                spacing: spacingAfter,
                lineHeightMultiple: font.pointSize > bodySize ? 1.25 : G.lineHeightMultiple
            )
        ]
        if let background { attributes[.backgroundColor] = background }
        output.append(NSAttributedString(string: text + "\n", attributes: attributes))
    }

    private mutating func appendText(
        _ text: DynamicArticleText,
        index: Int,
        font: NSFont? = nil,
        color: NSColor = .labelColor,
        style: NSParagraphStyle,
        prefix: NSAttributedString? = nil
    ) {
        let font = font ?? bodyFont
        let base: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        let rendered = renderer.render(
            text.content,
            scope: .article(id: articleID, paragraph: index),
            baseAttributes: base,
            styling: { attributed in
                for span in text.styles {
                    Self.apply(span, to: attributed, baseFont: font)
                }
            }
        )
        let paragraph = NSMutableAttributedString(attributedString: rendered.attributedString)
        NativePlaybackTextLinks.shiftIndexes(in: paragraph, by: linkTargets.count)
        if let prefix { output.append(prefix) }
        output.append(paragraph)
        output.append(NSAttributedString(string: "\n", attributes: base))
        linkTargets += rendered.linkTargets
        if !rendered.pendingAssets.isEmpty { emoteLoads.append(rendered) }
    }

    private mutating func appendListItem(_ item: DynamicArticleListItem, ordered: Bool, index: Int)
    {
        let indent = CGFloat(min(item.level, G.maximumListLevel) - 1) * G.indentStep
        let style = NSMutableParagraphStyle()
        style.setParagraphStyle(paragraphStyle(spacing: bodySize * 0.35))
        style.firstLineHeadIndent = indent
        style.headIndent = indent + G.listMarkerWidth
        style.tabStops = [NSTextTab(textAlignment: .left, location: indent + G.listMarkerWidth)]
        let marker = ordered ? "\(item.order ?? 1).\t" : "\u{2022}\t"
        appendText(
            item.text,
            index: index,
            style: style,
            prefix: NSAttributedString(
                string: marker,
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: bodySize, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .paragraphStyle: style
                ]
            )
        )
    }

    private mutating func appendPicture(_ image: CommentImage) {
        let size = G.pictureSize(
            pixelWidth: image.pixelWidth,
            pixelHeight: image.pixelHeight,
            column: column
        )
        let attachment = NSTextAttachment()
        attachment.allowsTextAttachmentView = false
        attachment.bounds = CGRect(origin: .zero, size: size)
        attachment.image = Self.transparentImage(size: size)
        let style = paragraphStyle(alignment: .center, lineHeightMultiple: 1)
        let picture = NSMutableAttributedString(attachment: attachment)
        picture.addAttributes(
            [
                .paragraphStyle: style,
                .link: "\(DynamicArticleDocument.picturePrefix)\(pictures.count)"
            ],
            range: NSRange(location: 0, length: picture.length)
        )
        picture.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: style]))
        pictures.append(.init(characterIndex: output.length, image: image, size: size))
        output.append(picture)
    }

    /// 文字、引用段落的样式：作者给的对齐与缩进。
    private func blockStyle(
        alignment: DynamicArticleAlignment = .natural,
        indent: CGFloat = 0
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.setParagraphStyle(
            paragraphStyle(
                alignment: {
                    switch alignment {
                    case .natural: .natural
                    case .center: .center
                    case .trailing: .right
                    }
                }()
            )
        )
        style.firstLineHeadIndent = indent
        style.headIndent = indent
        return style
    }

    private func paragraphStyle(
        alignment: NSTextAlignment = .natural,
        spacing: CGFloat? = nil,
        lineHeightMultiple: CGFloat = G.lineHeightMultiple
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = lineHeightMultiple
        style.paragraphSpacing = spacing ?? bodySize * G.paragraphSpacingRatio
        style.alignment = alignment
        style.lineBreakStrategy = .standard
        return style
    }

    /// 作者给的样式：字号档位、粗体（不低于底字的粗细）、斜体、删除线、下划线与颜色；范围越界的片段跳过。
    private static func apply(
        _ span: DynamicArticleStyleSpan,
        to attributed: NSMutableAttributedString,
        baseFont: NSFont
    ) {
        let range = NSRange(location: span.range.location, length: span.range.length)
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= attributed.length else {
            return
        }
        let style = span.style
        let size: CGFloat =
            switch style.size {
            case .small: baseFont.pointSize - G.smallSizeDecrease
            case .regular: baseFont.pointSize
            case .large: baseFont.pointSize + G.largeSizeIncrease
            case .extraLarge: baseFont.pointSize + G.extraLargeSizeIncrease
            }
        var font = NSFont.systemFont(
            ofSize: size,
            weight: style.isBold ? .semibold : baseFont.fontDescriptor.weight
        )
        if style.isItalic {
            font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        attributed.addAttribute(.font, value: font, range: range)
        if let color = style.color {
            attributed.addAttribute(.foregroundColor, value: Self.color(color), range: range)
        }
        if style.isStrikethrough {
            attributed.addAttribute(
                .strikethroughStyle,
                value: NSUnderlineStyle.single.rawValue,
                range: range
            )
        }
        if style.isUnderlined {
            attributed.addAttribute(
                .underlineStyle,
                value: NSUnderlineStyle.single.rawValue,
                range: range
            )
        }
    }

    /// 作者给的颜色按外观取浅色或深色值：动态颜色，切换外观时不必重排。
    private static func color(_ color: DynamicArticleColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let value = isDark ? (color.dark ?? color.light) : color.light
            return NSColor(
                srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: 1
            )
        }
    }

    /// 附件只占位置、不画任何东西：占位底色与图片都在阅读栏的显示层上。
    private static func transparentImage(size: CGSize) -> NSImage {
        NSImage(size: size, flipped: false) { _ in true }
    }
}

extension NSFontDescriptor {
    /// 字体的粗细；读不到时按常规。
    fileprivate var weight: NSFont.Weight {
        let traits = object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        return (traits?[.weight] as? CGFloat).map { NSFont.Weight($0) } ?? .regular
    }
}
