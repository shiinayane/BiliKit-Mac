import BiliModels
import BiliNetworking
import Foundation

/// 动态主体（`module_dynamic.major`）：按 `type` 分派，认不出的类型给「在浏览器中打开」，不让整条动态失败。
///
/// 只认带 `itemOpusStyle` 时的形状：图文与专栏都是 `MAJOR_TYPE_OPUS`（见 `BiliAPIClient.dynamicFeedFeatures`），
/// 旧的 `MAJOR_TYPE_DRAW`／`MAJOR_TYPE_ARTICLE` 按认不出处理。
struct DynamicMajorPayload: Decodable, Sendable {
    let type: String
    let opus: DynamicOpusPayload?
    let archive: DynamicArchivePayload?
    let collection: DynamicArchivePayload?
    let titled: DynamicTitledPayload?
    let none: DynamicNonePayload?

    private enum CodingKeys: String, CodingKey {
        case type
        case opus
        case archive
        case collection = "ugc_season"
        case live
        case pgc
        case courses
        case music
        case common
        case upowerCommon = "upower_common"
        case none
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        opus = container.decodeLossyIfPresent(DynamicOpusPayload.self, forKey: .opus)
        archive = container.decodeLossyIfPresent(DynamicArchivePayload.self, forKey: .archive)
        collection = container.decodeLossyIfPresent(DynamicArchivePayload.self, forKey: .collection)
        none = container.decodeLossyIfPresent(DynamicNonePayload.self, forKey: .none)
        let titledKey: CodingKeys? =
            switch type {
            case "MAJOR_TYPE_LIVE": .live
            case "MAJOR_TYPE_PGC": .pgc
            case "MAJOR_TYPE_COURSES": .courses
            case "MAJOR_TYPE_MUSIC": .music
            case "MAJOR_TYPE_COMMON": .common
            case "MAJOR_TYPE_UPOWER_COMMON": .upowerCommon
            default: nil
            }
        titled = titledKey.flatMap {
            container.decodeLossyIfPresent(DynamicTitledPayload.self, forKey: $0)
        }
    }

    /// 动态已失效（原动态被作者删除等）。
    var isUnavailable: Bool { type == "MAJOR_TYPE_NONE" }

    /// 主体模型；`itemType` 是动态条目的 `type`，专栏只据它认出（与网页端、PiliPlus 一致）。
    func body(itemType: String) -> DynamicBody {
        let title = titled?.title.flatMap(Self.nonEmpty)
        switch type {
        case "MAJOR_TYPE_OPUS":
            let pictures = opus?.pictures() ?? []
            if itemType == "DYNAMIC_TYPE_ARTICLE" {
                return .article(covers: pictures)
            }
            return .pictures(pictures)
        case "MAJOR_TYPE_ARCHIVE":
            return archive?.video().map(DynamicBody.video) ?? .browserOnly(.other, title: nil)
        case "MAJOR_TYPE_UGC_SEASON":
            return collection?.video().map(DynamicBody.video) ?? .browserOnly(.other, title: nil)
        case "MAJOR_TYPE_LIVE", "MAJOR_TYPE_LIVE_RCMD":
            // `live_rcmd` 的直播间信息是一段 JSON 字符串，只为一个标题不再二次解析。
            return .browserOnly(.live, title: title)
        case "MAJOR_TYPE_PGC":
            return .browserOnly(.episode, title: title)
        case "MAJOR_TYPE_COURSES":
            return .browserOnly(.course, title: title)
        case "MAJOR_TYPE_MUSIC":
            return .browserOnly(.music, title: title)
        case "MAJOR_TYPE_UPOWER_COMMON":
            return .browserOnly(.paidContent, title: title)
        default:
            return .browserOnly(.other, title: title)
        }
    }

    private static func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// 图文与专栏主体：标题、摘要与图片（专栏时是封面）。
struct DynamicOpusPayload: Decodable, Sendable {
    let title: String?
    let summary: DynamicRichTextPayload?
    let rawPictures: [LossyDecodable<DynamicPicturePayload>]

    private enum CodingKeys: String, CodingKey {
        case title
        case summary
        case rawPictures = "pics"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = container.decodeLossyIfPresent(String.self, forKey: .title)
        summary = container.decodeLossyIfPresent(DynamicRichTextPayload.self, forKey: .summary)
        rawPictures =
            container.decodeLossyIfPresent(
                [LossyDecodable<DynamicPicturePayload>].self,
                forKey: .rawPictures
            ) ?? []
    }

    func pictures() -> [CommentImage] {
        DynamicPicturePayload.images(rawPictures)
    }
}

/// 一张图：地址与像素尺寸。
struct DynamicPicturePayload: Decodable, Sendable {
    let url: String
    let width: Int?
    let height: Int?

    /// 按接口顺序的图片（动态的图文与专栏正文共用）；地址不合规的图不占位（与评论图片不同，动态的图没有固定格数要留）。
    ///
    /// 资源引用与评论图片同一规则，来源由 `BiliCommentAssetResolver` 复核（见 SECURITY-MODEL §4）。
    static func images(_ payloads: [LossyDecodable<Self>]) -> [CommentImage] {
        payloads.enumerated().compactMap { position, payload in
            guard let payload = payload.value,
                let asset = commentAvatarReference(payload.url)
            else { return nil }
            return CommentImage(
                asset: asset,
                position: position,
                pixelWidth: payload.width.flatMap { $0 > 0 ? $0 : nil },
                pixelHeight: payload.height.flatMap { $0 > 0 ? $0 : nil }
            )
        }
    }
}

/// 视频主体（投稿视频与合集更新同形）：BV 号或 av 号、标题、封面、时长文字与「1.8万」式计数文字。
///
/// 合集更新只给 av 号，在本地换算成 BV 号；两者都不合规时映射不出视频。
struct DynamicArchivePayload: Decodable, Sendable {
    let bvid: String?
    let aid: String?
    let title: String
    let cover: String?
    let durationText: String?
    let stat: DynamicArchiveStatPayload?

    private enum CodingKeys: String, CodingKey {
        case bvid
        case aid
        case title
        case cover
        case durationText = "duration_text"
        case stat
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bvid = container.decodeLossyIfPresent(String.self, forKey: .bvid)
        aid = try? container.decodeIntegerText(forKey: .aid)
        title = try container.decode(String.self, forKey: .title)
        cover = container.decodeLossyIfPresent(String.self, forKey: .cover)
        durationText = container.decodeLossyIfPresent(String.self, forKey: .durationText)
        stat = container.decodeLossyIfPresent(DynamicArchiveStatPayload.self, forKey: .stat)
    }

    func video() -> DynamicVideo? {
        guard let bvid = Self.bvid(bvid: bvid, aid: aid) else { return nil }
        return DynamicVideo(
            bvid: bvid,
            title: title,
            coverURL: cover.flatMap(WebImageURL.parse),
            durationSeconds: durationText.flatMap(RemoteClockDuration.seconds),
            viewCount: stat?.play.flatMap(RemoteApproximateCount.value),
            danmakuCount: stat?.danmaku.flatMap(RemoteApproximateCount.value)
        )
    }

    /// 合规的 BV 号原样采用，否则由正整数 av 号换算；附加的视频卡也只给 av 号。
    static func bvid(bvid: String?, aid: String?) -> String? {
        if let bvid, BVID.isValid(bvid) { return bvid }
        return aid.flatMap { Int64(positiveDecimal: $0) }.flatMap(BiliVideoAID.bvid(fromAID:))
    }
}

/// 视频的播放与弹幕计数文字。
struct DynamicArchiveStatPayload: Decodable, Sendable {
    let play: String?
    let danmaku: String?

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        play = try? container.decodeIntegerText(forKey: .play)
        danmaku = try? container.decodeIntegerText(forKey: .danmaku)
    }

    private enum CodingKeys: String, CodingKey {
        case play
        case danmaku
    }
}

/// 只取标题的主体或附加卡片（直播、剧集、课程、音频、一般类型、充电、预约、游戏）。
struct DynamicTitledPayload: Decodable, Sendable {
    let title: String?
}

/// 失效主体的说明文字。
struct DynamicNonePayload: Decodable, Sendable {
    let tips: String?
}

/// 附加卡片（`module_dynamic.additional`）：视频卡在应用内播放，其余只给「在浏览器中打开」。
///
/// 认不出的类型同样给浏览器卡片，`ADDITIONAL_TYPE_NONE` 与视频卡映射不出视频时没有附加卡片。
struct DynamicAdditionalPayload: Decodable, Sendable {
    let type: String
    let video: DynamicAdditionalVideoPayload?
    let titled: DynamicTitledPayload?
    let commonSubtype: String?

    private enum CodingKeys: String, CodingKey {
        case type
        case video = "ugc"
        case reserve
        case common
    }

    private struct CommonSubtypePayload: Decodable {
        let subType: String?

        private enum CodingKeys: String, CodingKey {
            case subType = "sub_type"
        }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        video = container.decodeLossyIfPresent(DynamicAdditionalVideoPayload.self, forKey: .video)
        let titledKey: CodingKeys? =
            switch type {
            case "ADDITIONAL_TYPE_RESERVE": .reserve
            case "ADDITIONAL_TYPE_COMMON": .common
            default: nil
            }
        titled = titledKey.flatMap {
            container.decodeLossyIfPresent(DynamicTitledPayload.self, forKey: $0)
        }
        let common = container.decodeLossyIfPresent(CommonSubtypePayload.self, forKey: .common)
        commonSubtype = common?.subType
    }

    func model() -> DynamicAttachment? {
        let title = titled?.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let browserTitle = title?.isEmpty == false ? title : nil
        let kind: DynamicBrowserOnlyKind
        switch type {
        case "ADDITIONAL_TYPE_NONE":
            return nil
        case "ADDITIONAL_TYPE_UGC":
            return video?.video().map(DynamicAttachment.video)
        case "ADDITIONAL_TYPE_RESERVE": kind = .reservation
        case "ADDITIONAL_TYPE_GOODS": kind = .goods
        case "ADDITIONAL_TYPE_VOTE": kind = .vote
        case "ADDITIONAL_TYPE_MATCH": kind = .match
        case "ADDITIONAL_TYPE_UPOWER_LOTTERY": kind = .paidContent
        case "ADDITIONAL_TYPE_COMMON": kind = commonSubtype == "game" ? .game : .other
        default: kind = .other
        }
        return .browserOnly(kind, title: browserTitle)
    }
}

/// 附加的视频卡：av 号（`id_str`）、标题、封面与时长文字。
struct DynamicAdditionalVideoPayload: Decodable, Sendable {
    let aid: String?
    let title: String
    let cover: String?
    let duration: String?

    private enum CodingKeys: String, CodingKey {
        case aid = "id_str"
        case title
        case cover
        case duration
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        aid = try? container.decodeIntegerText(forKey: .aid)
        title = try container.decode(String.self, forKey: .title)
        cover = container.decodeLossyIfPresent(String.self, forKey: .cover)
        duration = container.decodeLossyIfPresent(String.self, forKey: .duration)
    }

    func video() -> DynamicVideo? {
        guard let bvid = DynamicArchivePayload.bvid(bvid: nil, aid: aid) else { return nil }
        return DynamicVideo(
            bvid: bvid,
            title: title,
            coverURL: cover.flatMap(WebImageURL.parse),
            durationSeconds: duration.flatMap(RemoteClockDuration.seconds)
        )
    }
}
