import BiliModels
import Foundation

/// 动态正文与摘要（`desc`、`opus.summary`）：富文本节点按顺序拼成正文，表情、@ 与链接映射为评论正文的同一模型。
///
/// 节点只按自己的类型取舍，单个节点异常只让它退回纯文字：
/// - 表情换图，资源引用与评论表情同一规则（来源由 `BiliCommentAssetResolver` 复核，见 SECURITY-MODEL §4）；
/// - @ 只认正整数 MID，与评论里的 @ 走同一个空间入口；
/// - 视频节点先认 `rid` 里的 BV 号，其余带 `jump_url` 的节点（话题、网页、专栏、商品、看图等）按评论外链的同一分类
///   （`CommentRemoteLink`），站内视频与空间在应用内打开，其他只在用户点击后经公开 HTTPS 复核交给系统；
/// - 抽奖、投票等没有地址的节点与认不出的类型显示原文。
///
/// 不再对纯文字节点做评论那样的纯文字识别：B 站已把网址与视频标成节点，而识别出的时间戳在动态里没有可跳的视频。
struct DynamicRichTextPayload: Decodable, Sendable {
    let nodes: [DynamicRichTextNodePayload]
    let text: String?

    private enum CodingKeys: String, CodingKey {
        case nodes = "rich_text_nodes"
        case text
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        nodes =
            container.decodeLossyIfPresent(
                [LossyDecodable<DynamicRichTextNodePayload>].self,
                forKey: .nodes
            )?.compactMap(\.value) ?? []
        text = container.decodeLossyIfPresent(String.self, forKey: .text)
    }

    /// 正文模型；拼出的文字去掉末尾空白后为空时为 nil。
    ///
    /// 接口正文常以换行结尾，末尾空白不占行；被截掉的表情与链接一并丢弃。
    func content() -> CommentContent? {
        var message = ""
        var emotes: [CommentEmote] = []
        var links: [CommentLink] = []
        if nodes.isEmpty {
            message = text ?? ""
        }
        for node in nodes {
            let location = (message as NSString).length
            message += node.text
            let range = CommentTextRange(location: location, length: (node.text as NSString).length)
            switch node.mapped(range: range) {
            case .emote(let emote): emotes.append(emote)
            case .link(let link): links.append(link)
            case .plain: break
            }
        }
        while let last = message.last, last.isWhitespace {
            message.removeLast()
        }
        guard !message.isEmpty else { return nil }
        let length = (message as NSString).length
        return CommentContent(
            message: message,
            emotes: emotes.filter { $0.range.location + $0.range.length <= length },
            links: links.filter { $0.range.location + $0.range.length <= length }
        )
    }
}

/// 一个富文本节点：显示文字与按类型取用的 `rid`、`jump_url` 与表情。
///
/// 显示文字取 `text`（网页链接显示为「网页链接」、视频显示为标题），不取 `orig_text`（原始网址）。
struct DynamicRichTextNodePayload: Decodable, Sendable {
    let type: String
    let text: String
    let rid: String?
    let jumpURL: String?
    let emoji: DynamicEmojiPayload?

    private enum CodingKeys: String, CodingKey {
        case type
        case text
        case origText = "orig_text"
        case rid
        case jumpURL = "jump_url"
        case emoji
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = container.decodeLossyIfPresent(String.self, forKey: .type) ?? ""
        let display = container.decodeLossyIfPresent(String.self, forKey: .text)
        text = try display ?? container.decode(String.self, forKey: .origText)
        rid = container.decodeLossyIfPresent(String.self, forKey: .rid)
        jumpURL = container.decodeLossyIfPresent(String.self, forKey: .jumpURL)
        emoji = container.decodeLossyIfPresent(DynamicEmojiPayload.self, forKey: .emoji)
    }

    enum Mapped {
        case plain
        case emote(CommentEmote)
        case link(CommentLink)
    }

    func mapped(range: CommentTextRange) -> Mapped {
        guard range.length > 0 else { return .plain }
        switch type {
        case "RICH_TEXT_NODE_TYPE_TEXT":
            return .plain
        case "RICH_TEXT_NODE_TYPE_EMOJI":
            guard let emoji, let asset = commentAvatarReference(emoji.iconURL) else {
                return .plain
            }
            let size: CommentEmoteSize =
                switch emoji.size {
                case 1: .standard
                case 2: .large
                default: .unknown
                }
            return .emote(CommentEmote(text: text, range: range, asset: asset, size: size))
        case "RICH_TEXT_NODE_TYPE_AT":
            guard let rid, Int64(positiveDecimal: rid) != nil else { return .plain }
            // 节点文字带着 @ 后面的空格；链接只覆盖「@昵称」。
            let mention = text.trimmingCharacters(in: .whitespaces)
            let author = CommentAuthor(
                id: CommentAuthorID(rawValue: rid),
                name: String(mention.drop(while: { $0 == "@" }))
            )
            let linkRange = CommentTextRange(
                location: range.location,
                length: (mention as NSString).length
            )
            return .link(CommentLink(range: linkRange, target: .member(author)))
        default:
            if type == "RICH_TEXT_NODE_TYPE_BV", let rid, BVID.isValid(rid) {
                let target = CommentLinkTarget.video(bvid: rid, page: nil, startSeconds: nil)
                return .link(CommentLink(range: range, target: target))
            }
            guard let target = CommentRemoteLink.target(jumpURL) else { return .plain }
            return .link(CommentLink(range: range, target: target))
        }
    }
}

/// 表情节点的图片地址与规格：1 为普通、2 为大表情，其他值按未知处理（评论正文据此保留原文）。
struct DynamicEmojiPayload: Decodable, Sendable {
    let iconURL: String
    let size: Int?

    private enum CodingKeys: String, CodingKey {
        case iconURL = "icon_url"
        case size
    }
}
