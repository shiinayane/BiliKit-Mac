import BiliApplication
import BiliModels
import BiliNetworking
import Foundation

/// 观看历史的列出与搜索、读过的专栏记入历史，与观看进度写入（heartbeat）。
extension BiliAPIClient {
    /// 历史接口一页可请求的最大条数，超出按无效请求在发请求前拒绝。
    ///
    /// 调大前要先确认接口仍按请求的条数返回，否则“本页条数少于每页条数即到底”的判断会提前停止翻页。
    private static let maximumWatchHistoryPageSize = 30

    /// 观看历史的一页：关键词为空时按时间列出 `query` 的分类（`history/cursor`，沿接口给的游标翻页），不为空时在这个
    /// 分类里搜索（`history/search`，按页码翻页，服务端一页的条数固定，`pageSize` 只校验范围）。
    ///
    /// continuation 只在产生它的那种读取里有效：两种令牌的编码键不同，拿错的、损坏的与超长的关键词都在发请求前按无效
    /// 请求失败。
    public func watchHistory(
        _ query: WatchHistoryQuery = WatchHistoryQuery(),
        after continuation: WatchHistoryContinuation? = nil,
        pageSize: Int
    ) async throws -> WatchHistoryPage {
        guard (1...Self.maximumWatchHistoryPageSize).contains(pageSize) else {
            throw BiliAPIError.invalidRequest
        }
        if query.keyword.isEmpty {
            return try await listWatchHistory(query.filter, after: continuation, pageSize: pageSize)
        }
        return try await searchWatchHistory(query, after: continuation)
    }

    private func listWatchHistory(
        _ filter: WatchHistoryFilter,
        after continuation: WatchHistoryContinuation?,
        pageSize: Int
    ) async throws -> WatchHistoryPage {
        let cursor: WatchHistoryCursorPayload
        if let continuation {
            cursor = try WatchHistoryCursorPayload(continuation)
        } else {
            cursor = .initial
        }
        // `type` 是网页历史的分页：all（全部）、archive（视频）、article（专栏）；行按 `business` 映射，「全部」里的番剧等
        // 是不可用条目。
        let payload: WatchHistoryPayload = try await get(
            url: try endpoint(
                path: BiliAccountReadPath.watchHistory,
                queryItems: [
                    URLQueryItem(name: "type", value: Self.watchHistoryCategory(filter)),
                    URLQueryItem(name: "max", value: String(cursor.maximum)),
                    URLQueryItem(name: "view_at", value: String(cursor.viewedAt)),
                    URLQueryItem(name: "business", value: cursor.business),
                    URLQueryItem(name: "ps", value: String(pageSize))
                ]
            ),
            referer: Self.watchHistoryReferer,
            access: .accountRead(missingCredential: .fail)
        )
        return try payload.model(pageSize: pageSize)
    }

    private func searchWatchHistory(
        _ query: WatchHistoryQuery,
        after continuation: WatchHistoryContinuation?
    ) async throws -> WatchHistoryPage {
        guard SearchText.normalized(query.keyword) == query.keyword,
            SearchText.isWithinLimit(query.keyword)
        else {
            throw BiliAPIError.invalidRequest
        }
        let page = try continuation.map { try WatchHistorySearchPosition($0).page } ?? 1
        // 关键词按 RFC 3986 unreserved 编码：`queryItems` 会保留 `+`，被服务端当成空格。
        guard
            let encodedQuery = URLQueryUnreservedEncoding.query([
                ("pn", String(page)),
                ("keyword", query.keyword),
                ("business", Self.watchHistoryCategory(query.filter))
            ])
        else {
            throw BiliAPIError.invalidRequest
        }
        let payload: WatchHistorySearchPayload = try await get(
            url: try endpoint(
                path: BiliAccountReadPath.watchHistorySearch,
                percentEncodedQuery: encodedQuery
            ),
            referer: Self.watchHistoryReferer,
            access: .accountRead(missingCredential: .fail)
        )
        return try payload.model(page: page)
    }

    private static let watchHistoryReferer = "https://www.bilibili.com/account/history"

    /// 分类在两个接口里的同一组取值（列表的 `type`、搜索的 `business`）。
    private static func watchHistoryCategory(_ filter: WatchHistoryFilter) -> String {
        switch filter {
        case .all: "all"
        case .video: "archive"
        case .article: "article"
        }
    }

    /// 把读过的一篇专栏（`cv` 号）记入 `accountID` 的观看历史（见 `BiliAccountWritePath.articleReadHistory`）。
    ///
    /// 走用户写入的授权器与表单管线：Origin 与 Referer 是 www，与实测时的请求一致；不签 WBI。
    public func reportArticleRead(cv: Int64, accountID: Int64) async throws {
        guard hasAccountWriteAuthorizer else {
            throw BiliAPIError.authorizationRequired
        }
        guard cv > 0, accountID > 0 else {
            throw BiliAPIError.invalidRequest
        }
        try await postForm(
            url: try endpoint(path: BiliAccountWritePath.articleReadHistory),
            fields: [("aid", String(cv)), ("type", "5")],
            referer: "https://www.bilibili.com/",
            origin: Self.accountWriteOrigin,
            access: .accountWrite(expectedAccountID: accountID)
        )
    }

    /// 自动的观看进度写入（heartbeat）；endpoint、WBI 与表单字段在这里，表单编码、发送与状态判定走写请求共用的
    /// `postForm`。
    ///
    /// 不经 `signedRequest`，不做换 key 重试；-101 与 -111 一律视为凭据失效，见 SECURITY-MODEL §3。不带 Origin：heartbeat
    /// 授权器的 header 集合里没有它。
    public func reportWatchProgress(_ report: WatchProgressReport) async throws {
        guard hasHistoryWriteAuthorizer else {
            throw BiliAPIError.authorizationRequired
        }
        guard report.target.aid > 0,
            report.target.identity.cid > 0,
            BVID.isValid(report.target.identity.bvid),
            report.positionSeconds >= 0,
            report.maximumPositionSeconds >= report.positionSeconds
        else {
            throw BiliAPIError.invalidRequest
        }
        let playedTime = report.completed ? -1 : report.positionSeconds
        var signedFacts = [
            "w_start_ts": String(report.sessionStartTimestamp),
            "w_aid": String(report.target.aid),
            "w_dt": "2",
            "w_realtime": String(report.elapsedSeconds),
            "w_played_time": String(playedTime),
            "w_real_played_time": String(report.playedSeconds),
            "w_last_play_progress_time": String(report.positionSeconds),
            "web_location": "1315873"
        ]
        if let duration = report.durationSeconds {
            signedFacts["w_video_duration"] = String(duration)
        }
        // WBI nav 保持匿名；只有最终 heartbeat 才交给独立写授权器。
        let keys = try await wbiKey(forceRefresh: false)
        let query = try wbiSigner.sign(
            parameters: signedFacts,
            keys: keys,
            timestamp: timestampProvider()
        )
        let url = try endpoint(
            path: "/x/click-interface/web/heartbeat",
            percentEncodedQuery: query
        )
        let referer = try Self.videoReferer(report.target.identity.bvid)
        var bodyFields: [(String, String)] = [
            ("start_ts", String(report.sessionStartTimestamp)),
            ("aid", String(report.target.aid)),
            ("cid", String(report.target.identity.cid)),
            ("type", "3"),
            ("sub_type", "0"),
            ("dt", "2"),
            ("play_type", String(report.event.rawValue)),
            ("realtime", String(report.elapsedSeconds)),
            ("played_time", String(playedTime)),
            ("real_played_time", String(report.playedSeconds)),
            ("refer_url", referer)
        ]
        if let duration = report.durationSeconds {
            bodyFields.append(("video_duration", String(duration)))
        }
        bodyFields.append(contentsOf: [
            ("last_play_progress_time", String(report.positionSeconds)),
            ("max_play_progress_time", String(report.maximumPositionSeconds)),
            ("outer", "0"),
            ("mobi_app", "web"),
            ("device", "web"),
            ("platform", "web"),
            ("session", report.sessionID)
        ])
        try await postForm(
            url: url,
            fields: bodyFields,
            referer: referer,
            origin: nil,
            access: .historyWrite
        )
    }
}
