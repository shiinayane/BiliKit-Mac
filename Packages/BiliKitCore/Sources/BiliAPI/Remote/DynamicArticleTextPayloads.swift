import BiliModels
import Foundation

/// 专栏的一段文字：文本节点按顺序拼成评论正文模型，纯文字节点另记样式片段。
///
/// 节点三种：纯文字（`TEXT_NODE_TYPE_WORD`，带字号档位、粗斜体、删除线、下划线与颜色）、富文本（`TEXT_NODE_TYPE_RICH`，
/// 与动态正文的富文本节点同一形状、同一映射：表情、@、视频与外链，见 `DynamicRichTextNodePayload`）与公式
/// （`TEXT_NODE_TYPE_FORMULA`，显示 LaTeX 原文）。认不出的节点有文字时按纯文字显示。
struct DynamicArticleTextPayload: Decodable, Sendable {
    let nodes: [LossyDecodable<DynamicArticleTextNodePayload>]

    private enum CodingKeys: String, CodingKey {
        case nodes
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        nodes =
            container.decodeLossyIfPresent(
                [LossyDecodable<DynamicArticleTextNodePayload>].self,
                forKey: .nodes
            ) ?? []
    }

    func articleText() -> DynamicArticleText? {
        Self.articleText(from: nodes.compactMap(\.value))
    }

    /// 拼出的一段；去掉末尾空白后为空时为 nil（段落之间的间距由阅读栏给，接口常以换行结尾）。
    ///
    /// 范围都按 UTF-16 计；被末尾截掉的表情、链接与样式片段一并丢弃或截短。
    static func articleText(from nodes: [DynamicArticleTextNodePayload]) -> DynamicArticleText? {
        var message = ""
        var emotes: [CommentEmote] = []
        var links: [CommentLink] = []
        var styles: [DynamicArticleStyleSpan] = []
        for node in nodes {
            let location = (message as NSString).length
            switch node.kind {
            case .word(let text, let style):
                message += text
                let length = (text as NSString).length
                if length > 0, style != DynamicArticleTextStyle() {
                    styles.append(
                        DynamicArticleStyleSpan(
                            range: CommentTextRange(location: location, length: length),
                            style: style
                        )
                    )
                }
            case .rich(let rich):
                message += rich.text
                let range = CommentTextRange(
                    location: location,
                    length: (rich.text as NSString).length
                )
                switch rich.mapped(range: range) {
                case .emote(let emote): emotes.append(emote)
                case .link(let link): links.append(link)
                case .plain: break
                }
            case .plain(let text):
                message += text
            }
        }
        while let last = message.last, last.isWhitespace {
            message.removeLast()
        }
        guard !message.isEmpty else { return nil }
        let length = (message as NSString).length
        func fits(_ range: CommentTextRange) -> Bool { range.location + range.length <= length }
        return DynamicArticleText(
            content: CommentContent(
                message: message,
                emotes: emotes.filter { fits($0.range) },
                links: links.filter { fits($0.range) }
            ),
            styles: styles.compactMap { span in
                guard span.range.location < length else { return nil }
                let clipped = min(span.range.length, length - span.range.location)
                return DynamicArticleStyleSpan(
                    range: CommentTextRange(location: span.range.location, length: clipped),
                    style: span.style
                )
            }
        )
    }
}

/// 一个文本节点。
struct DynamicArticleTextNodePayload: Decodable, Sendable {
    enum Kind: Sendable {
        case word(String, DynamicArticleTextStyle)
        case rich(DynamicRichTextNodePayload)
        case plain(String)
    }

    let kind: Kind

    private enum CodingKeys: String, CodingKey {
        case type
        case word
        case rich
        case formula
    }

    private struct Formula: Decodable, Sendable {
        let latexContent: String?

        private enum CodingKeys: String, CodingKey {
            case latexContent = "latex_content"
        }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = container.decodeLossyIfPresent(String.self, forKey: .type)
        if type == "TEXT_NODE_TYPE_RICH",
            let rich = container.decodeLossyIfPresent(
                DynamicRichTextNodePayload.self,
                forKey: .rich
            )
        {
            kind = .rich(rich)
        } else if type == "TEXT_NODE_TYPE_FORMULA",
            let latex = container.decodeLossyIfPresent(Formula.self, forKey: .formula)?.latexContent
        {
            kind = .plain(latex)
        } else if let word = container.decodeLossyIfPresent(
            DynamicArticleWordPayload.self,
            forKey: .word
        ) {
            kind = .word(word.words, word.style)
        } else {
            throw BiliAPIError.decodingFailed
        }
    }
}

/// 纯文字节点：文字与样式。
///
/// 字号档位按 `font_level`（`small`／`regular`／`large`／`xLarge`）；没有档位时按 `font_size` 相对正文 17 的大小推断，
/// 新版专栏的标题有的只用字号表达（实测 20、22）。颜色取 `color`／`dark_color` 里的 `#RRGGBB`，可以包在
/// `var(--Ga9, #2F3238)` 里；`style.background` 不读（样本里都是与页面同色的渐变，网页上看不出）。
struct DynamicArticleWordPayload: Decodable, Sendable {
    let words: String
    let style: DynamicArticleTextStyle

    private enum CodingKeys: String, CodingKey {
        case words
        case fontLevel = "font_level"
        case fontSize = "font_size"
        case color
        case darkColor = "dark_color"
        case style
    }

    private struct Flags: Decodable, Sendable {
        let bold: Bool?
        let italic: Bool?
        let strikethrough: Bool?
        let underline: Bool?
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        words = try container.decode(String.self, forKey: .words)
        let flags = container.decodeLossyIfPresent(Flags.self, forKey: .style)
        let light = container.decodeLossyIfPresent(String.self, forKey: .color).flatMap(Self.rgb)
        let dark = container.decodeLossyIfPresent(String.self, forKey: .darkColor).flatMap(Self.rgb)
        style = DynamicArticleTextStyle(
            size: Self.size(
                level: container.decodeLossyIfPresent(String.self, forKey: .fontLevel),
                points: container.decodeLossyIfPresent(Double.self, forKey: .fontSize)
            ),
            isBold: flags?.bold == true,
            isItalic: flags?.italic == true,
            isStrikethrough: flags?.strikethrough == true,
            isUnderlined: flags?.underline == true,
            color: (light ?? dark).map {
                DynamicArticleColor(light: $0, dark: light == nil ? nil : dark)
            }
        )
    }

    private static func size(level: String?, points: Double?) -> DynamicArticleTextStyle.Size {
        switch level {
        case "small": return .small
        case "large": return .large
        case "xLarge": return .extraLarge
        case "regular": return .regular
        default:
            guard let points, points > 0 else { return .regular }
            if points >= 22 { return .extraLarge }
            if points >= 19 { return .large }
            if points <= 14 { return .small }
            return .regular
        }
    }

    /// `#RRGGBB`（可以包在 CSS 变量里）里的六位十六进制；其他写法为 nil，按系统文字色显示。
    static func rgb(_ raw: String) -> UInt32? {
        guard let hash = raw.firstIndex(of: "#") else { return nil }
        let digits = raw[raw.index(after: hash)...].prefix { $0.isHexDigit }
        guard digits.count == 6 else { return nil }
        return UInt32(digits, radix: 16)
    }
}
