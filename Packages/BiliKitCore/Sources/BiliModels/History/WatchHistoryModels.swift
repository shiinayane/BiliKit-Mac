import Foundation

/// 观看这条历史时所用的设备。
public enum WatchHistoryDevice: Sendable, Equatable {
    case phone
    case pad
    case web
    case tv
}

/// 观看历史页工具栏的分类：全部、视频与专栏（服务端另有直播一类，不做）。
public enum WatchHistoryFilter: Sendable, Hashable, CaseIterable {
    case all
    case video
    case article
}

/// 观看历史的读取条件：分类与搜索关键词（空串表示不搜索，按时间列出）。
///
/// 关键词由会话规范化后放进来；adapter 按它是否为空决定列出还是搜索。
public struct WatchHistoryQuery: Sendable, Hashable {
    public let filter: WatchHistoryFilter
    public let keyword: String

    public init(filter: WatchHistoryFilter = .all, keyword: String = "") {
        self.filter = filter
        self.keyword = keyword
    }
}

/// 一条历史在应用里能打开成什么。
public enum WatchHistoryContent: Sendable, Equatable {
    /// 稿件：`progressSeconds` 不超过时长，接口用负数表示已看完时取整段时长。
    ///
    /// `firstPageCID` 是第一个分 P 的 CID，只作提前请求播放清单的提示（见 docs/ARCHITECTURE.md「播放页布局」）：历史里
    /// 的 CID 是上次看到的那一 P，只在那一 P 是第一个分 P 时给出，其余为 nil。
    case video(bvid: String, progressSeconds: Int, durationSeconds: Int, firstPageCID: Int64?)
    /// 专栏：按 cv 号查出动态 ID 后在阅读栏打开。
    case article(cv: Int64)
    /// 应用里打不开的条目（番剧、课程、直播等），显示为标明原因的不可用卡片。
    case unavailable(LibraryItemUnavailability)
}

/// 观看历史（`/x/web-interface/history/cursor` 与 `history/search`）里的一条，由 BiliAPI 的
/// `WatchHistoryItemPayload` 映射产生。
///
/// `id` 在一份列表里唯一，用于分页去重与卡片身份：稿件是 BV 号，专栏是 `cv` 加 cv 号，其他是业务类型加接口给的 ID。
/// 只有稿件的 `id` 是合法 BV 号，卡片菜单的视频写操作据此只出现在视频卡片上。
public struct WatchHistoryItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let coverURL: URL?
    /// 作者；番剧等没有作者的条目为 nil。
    public let owner: VideoOwner?
    public let viewedAt: Date
    /// 接口未给出或无法识别时为 nil。
    public let device: WatchHistoryDevice?
    public let content: WatchHistoryContent

    public init(
        id: String,
        title: String,
        coverURL: URL?,
        owner: VideoOwner?,
        viewedAt: Date,
        device: WatchHistoryDevice? = nil,
        content: WatchHistoryContent
    ) {
        self.id = id
        self.title = title
        self.coverURL = coverURL
        self.owner = owner
        self.viewedAt = viewedAt
        self.device = device
        self.content = content
    }

    /// 稿件的 BV 号；其他条目为 nil。
    public var bvid: String? {
        if case .video(let bvid, _, _, _) = content { bvid } else { nil }
    }

    /// 稿件第一个分 P 的 CID 提示；其他条目为 nil。
    public var firstPageCID: Int64? {
        if case .video(_, _, _, let cid) = content { cid } else { nil }
    }
}
