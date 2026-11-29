import BiliApplication
import BiliModels
import Foundation

/// `opus/detail` 的 `data`：新版正文在 `item.modules` 里；旧版专栏只回 `fallback`（正文是网页 HTML），映射为
/// `.legacyFormat`。
///
/// 模块与段落逐个宽松解码：单个模块或段落形状不对只丢掉它（段落类型认不出时是 `.unsupported`），不让整篇失败。
struct DynamicArticlePayload: Decodable, Sendable {
    let item: DynamicArticleItemPayload?
    let hasFallback: Bool

    private enum CodingKeys: String, CodingKey {
        case item
        case fallback
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        item = container.decodeLossyIfPresent(DynamicArticleItemPayload.self, forKey: .item)
        hasFallback =
            container.contains(.fallback)
            && (try? container.decodeNil(forKey: .fallback)) == false
    }

    /// 请求的是 `id` 这条；有正文模块时是新版正文，没有而接口给了回退时是旧格式，两者都没有时按解码失败。
    func reading(id: DynamicID) throws -> DynamicArticleReading {
        if let item, let paragraphs = item.paragraphs {
            return .article(
                DynamicArticle(
                    id: id,
                    title: item.title,
                    blocks: paragraphs.compactMap { $0.value?.block() }
                )
            )
        }
        if hasFallback || item?.hasFallback == true { return .legacyFormat }
        throw BiliAPIError.decodingFailed
    }
}

/// `data.item`：模块数组里取标题与正文；`fallback` 非零时同样表示只有旧格式。
struct DynamicArticleItemPayload: Decodable, Sendable {
    let title: String?
    /// 正文模块的段落；没有正文模块时为 nil。
    let paragraphs: [LossyDecodable<DynamicArticleParagraphPayload>]?
    let hasFallback: Bool

    private enum CodingKeys: String, CodingKey {
        case modules
        case fallback
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let modules =
            container.decodeLossyIfPresent(
                [LossyDecodable<DynamicArticleModulePayload>].self,
                forKey: .modules
            )?.compactMap(\.value) ?? []
        title = modules.lazy.compactMap(\.title).first
        paragraphs = modules.lazy.compactMap(\.paragraphs).first
        hasFallback =
            (container.decodeLossyIfPresent(FlexibleInt64.self, forKey: .fallback)?.value ?? 0) != 0
    }
}

/// 一个模块：只认标题（`MODULE_TYPE_TITLE`）与正文（`MODULE_TYPE_CONTENT`），其余模块（作者、统计、合集等）不读。
struct DynamicArticleModulePayload: Decodable, Sendable {
    let title: String?
    let paragraphs: [LossyDecodable<DynamicArticleParagraphPayload>]?

    private enum CodingKeys: String, CodingKey {
        case type = "module_type"
        case title = "module_title"
        case content = "module_content"
    }

    private struct Title: Decodable, Sendable {
        let text: String?
    }

    private struct Content: Decodable, Sendable {
        let paragraphs: [LossyDecodable<DynamicArticleParagraphPayload>]?
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch container.decodeLossyIfPresent(String.self, forKey: .type) {
        case "MODULE_TYPE_TITLE":
            let text = container.decodeLossyIfPresent(Title.self, forKey: .title)?.text?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            title = text?.isEmpty == false ? text : nil
            paragraphs = nil
        case "MODULE_TYPE_CONTENT":
            title = nil
            paragraphs =
                container.decodeLossyIfPresent(Content.self, forKey: .content)?.paragraphs ?? []
        default:
            title = nil
            paragraphs = nil
        }
    }
}

/// 一个段落：按 `para_type` 分派（1 文本、2 图片、3 分割线、4 引用、5 列表、6 链接卡片、7 代码、8 标题）。
///
/// 对齐方式在新版里写在 `format.align`、文档里写在顶层 `align`，两处都读（0 左、1 居中、2 右）。
struct DynamicArticleParagraphPayload: Decodable, Sendable {
    let type: Int?
    let alignment: Int?
    let text: DynamicArticleTextPayload?
    let heading: DynamicArticleTextPayload?
    let pictures: [LossyDecodable<DynamicPicturePayload>]
    let list: DynamicArticleListPayload?
    let linkCardTitle: String?
    let code: String?

    private enum CodingKeys: String, CodingKey {
        case type = "para_type"
        case align
        case format
        case text
        case heading
        case pic
        case list
        case linkCard = "link_card"
        case code
    }

    private struct Format: Decodable, Sendable {
        let align: Int?
    }

    private struct Pictures: Decodable, Sendable {
        let pics: [LossyDecodable<DynamicPicturePayload>]?
    }

    private struct Code: Decodable, Sendable {
        let content: String?
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = container.decodeLossyIfPresent(Int.self, forKey: .type)
        alignment =
            container.decodeLossyIfPresent(Format.self, forKey: .format)?.align
            ?? container.decodeLossyIfPresent(Int.self, forKey: .align)
        text = container.decodeLossyIfPresent(DynamicArticleTextPayload.self, forKey: .text)
        heading = container.decodeLossyIfPresent(DynamicArticleTextPayload.self, forKey: .heading)
        pictures = container.decodeLossyIfPresent(Pictures.self, forKey: .pic)?.pics ?? []
        list = container.decodeLossyIfPresent(DynamicArticleListPayload.self, forKey: .list)
        linkCardTitle =
            container.decodeLossyIfPresent(DynamicArticleLinkCardPayload.self, forKey: .linkCard)?
            .title
        code = container.decodeLossyIfPresent(Code.self, forKey: .code)?.content
    }

    /// 映射出的块；内容为空的文本、图片与列表段落不出块，认不出的类型是 `.unsupported`。
    func block() -> DynamicArticleBlock? {
        switch type {
        case 1:
            return text?.articleText().map { .text($0, alignment: Self.alignment(alignment)) }
        case 2:
            let images = DynamicPicturePayload.images(pictures)
            return images.isEmpty ? nil : .pictures(images)
        case 3:
            return .divider
        case 4:
            return text?.articleText().map(DynamicArticleBlock.quote)
        case 5:
            return list?.block()
        case 6:
            return .browserOnly(title: linkCardTitle)
        case 7:
            return code.flatMap { $0.isEmpty ? nil : .code($0) }
        case 8:
            return (heading ?? text)?.articleText().map(DynamicArticleBlock.heading)
        default:
            return .unsupported
        }
    }

    private static func alignment(_ raw: Int?) -> DynamicArticleAlignment {
        switch raw {
        case 1: .center
        case 2: .trailing
        default: .natural
        }
    }
}

/// 列表：`style` 1 是有序、2 是无序，每项带缩进级别、序号与文本节点。
struct DynamicArticleListPayload: Decodable, Sendable {
    let style: Int?
    let items: [LossyDecodable<Item>]

    struct Item: Decodable, Sendable {
        let level: Int?
        let order: Int?
        let nodes: [LossyDecodable<DynamicArticleTextNodePayload>]?
    }

    private enum CodingKeys: String, CodingKey {
        case style
        case items
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        style = container.decodeLossyIfPresent(Int.self, forKey: .style)
        items = container.decodeLossyIfPresent([LossyDecodable<Item>].self, forKey: .items) ?? []
    }

    func block() -> DynamicArticleBlock? {
        let mapped = items.compactMap { item -> DynamicArticleListItem? in
            guard let item = item.value,
                let text = DynamicArticleTextPayload.articleText(
                    from: item.nodes?.compactMap(\.value) ?? []
                )
            else { return nil }
            return DynamicArticleListItem(
                level: max(1, item.level ?? 1),
                order: item.order.flatMap { $0 > 0 ? $0 : nil },
                text: text
            )
        }
        return mapped.isEmpty ? nil : .list(ordered: style == 1, items: mapped)
    }
}

/// 链接卡片只取一个标题，阅读栏把它显示成「在浏览器中打开」的一行；不取卡片里的跳转地址与封面。
struct DynamicArticleLinkCardPayload: Decodable, Sendable {
    let title: String?

    private struct Card: Decodable, Sendable {
        let ugc: Titled?
        let common: Titled?
        let opus: Titled?
        let vote: Titled?
        let live: Titled?
        let music: Titled?
        let reserve: Titled?
        let match: Titled?
        let goods: Goods?
    }

    private struct Titled: Decodable, Sendable {
        let title: String?
    }

    private struct Goods: Decodable, Sendable {
        let headText: String?

        private enum CodingKeys: String, CodingKey {
            case headText = "head_text"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case card
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let card = container.decodeLossyIfPresent(Card.self, forKey: .card)
        let candidates: [String?] = [
            card?.ugc?.title, card?.opus?.title, card?.vote?.title, card?.common?.title,
            card?.live?.title, card?.music?.title, card?.reserve?.title, card?.match?.title,
            card?.goods?.headText
        ]
        title = candidates.lazy.compactMap {
            $0?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.first { !$0.isEmpty }
    }
}
