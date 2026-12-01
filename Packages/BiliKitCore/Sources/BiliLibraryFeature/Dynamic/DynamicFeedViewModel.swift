import BiliApplication
import BiliModels

/// 动态页的 ViewModel：资料库列表的共用状态机，游标是列表种类加接口给的 offset。
public typealias DynamicFeedViewModel = LibraryVideoListModel<DynamicItem, DynamicFeedCursor>

extension LibraryVideoListModel where Item == DynamicItem, Cursor == DynamicFeedCursor {
    /// 按 offset 翻页、按动态 ID 去重，无进展页交给用户显式继续。
    ///
    /// 一页的条目全被 adapter 丢掉（折叠或解码失败）时仍有下一页游标：保留它、显示显式继续，不静默停在这里；到底判断在
    /// `DynamicFeedUseCase`。列表种类是第一页游标的一部分：第一页起初是「全部」列表，`DynamicFeedSession` 构造时接管第一页
    /// 游标的求值（按工具栏选中的种类），下一页沿用本页的种类。接口不给总数，所以不传每页条数。游标缺失按无效请求失败。
    ///
    /// 第一页读成功时告诉进程级的新动态数（`unread`）：服务端读列表即清零，侧栏角标随之清零；`accountScope` 是窗口此刻的
    /// 账户范围，读的是别的账户时不清零当前账户的数。每一页读回后交给窗口的点赞状态（`likes.adopt`），读取开始前已落定的
    /// 本地改动让位给读到的赞。
    public convenience init(
        useCase: DynamicFeedUseCase,
        unread: DynamicUnreadCounter,
        likes: DynamicLikeStore,
        accountScope: @escaping @MainActor () -> AccountSessionScope
    ) {
        self.init(
            stallPolicy: .requireManualContinue,
            pageSize: nil,
            firstPageCursor: { DynamicFeedCursor(filter: .all) },
            bvid: \.id.rawValue,
            load: { cursor in
                guard let cursor else { throw ContentApplicationError.invalidRequest }
                // 只有关注动态流的第一页会让服务端清零新动态数；空间动态不经这个模型。
                let feedRead: DynamicUnreadCounter.FeedRead? =
                    if cursor.offset == nil, case .following(let filter) = cursor.source {
                        unread.beginFeedRead(filter, scope: accountScope())
                    } else {
                        nil
                    }
                let likesRead = likes.beginServerRead()
                let page = try await useCase.page(cursor)
                if let feedRead { unread.finishFeedRead(feedRead) }
                likes.adopt(page.items, readSince: likesRead)
                return (page, nil)
            }
        )
    }
}
