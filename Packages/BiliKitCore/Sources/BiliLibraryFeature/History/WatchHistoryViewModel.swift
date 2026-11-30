import BiliApplication
import BiliModels

/// 观看历史页的呈现状态；游标是完整请求（条件加 adapter 生成的不透明位置）。
public typealias WatchHistoryState = LibraryVideoListState<WatchHistoryItem, WatchHistoryRequest>

/// 观看历史页的 ViewModel：资料库列表的共用状态机，游标是完整请求，下一页沿用本页的条件。
public typealias WatchHistoryViewModel = LibraryVideoListModel<
    WatchHistoryItem, WatchHistoryRequest
>

extension LibraryVideoListModel where Item == WatchHistoryItem, Cursor == WatchHistoryRequest {
    /// 历史空页之后可能还有更早的记录：无进展页保留 continuation，交给用户显式继续；空页跳过在 `WatchHistoryUseCase`。
    ///
    /// 按条目的 `id` 去重（稿件是 BV 号）。第一页起初只列视频。接口不给总数，加载骨架无从按条数收窄，所以不传每页条数。
    public convenience init(useCase: WatchHistoryUseCase) {
        self.init(
            stallPolicy: .requireManualContinue,
            pageSize: nil,
            firstPageCursor: { WatchHistoryRequest(query: WatchHistoryQuery(filter: .video)) },
            bvid: \.id,
            load: { request in
                let request = request ?? WatchHistoryRequest()
                let page = try await useCase.load(request)
                let next = page.continuation.map {
                    WatchHistoryRequest(query: request.query, continuation: $0)
                }
                return (VideoListPage(items: page.items, nextCursor: next), nil)
            }
        )
    }
}
