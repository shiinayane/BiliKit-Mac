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

/// 整页空间页「动态」的列表：窗口里只有一份，此刻显示的是哪个人由 `show(memberID:)` 决定。
///
/// 由 `DynamicFeedSession` 持有（与「动态」来源共用渲染资源与点赞状态）。拥有这一份列表模型与此刻的 MID；第一页游标按
/// MID 求值，换人时丢弃旧人的列表（`reset`：条目立即撤下，在途结果由列表丢弃），不在这里发请求：页面在已登录时才
/// `loadIfNeeded`（未登录时接口返回空列表，不能请求）。不清零新动态数：那只跟关注动态流有关。空间页关闭（含账户变化清空浏览历史）、登出与关窗时
/// `reset`，回到没有人的状态，不发请求。
@MainActor
public final class DynamicSpaceFeed {
    public let model: DynamicFeedViewModel
    public private(set) var memberID: Int64?

    init(useCase: DynamicFeedUseCase, likes: DynamicLikeStore) {
        model = DynamicFeedViewModel(
            stallPolicy: .requireManualContinue,
            pageSize: nil,
            bvid: \.id.rawValue,
            load: { cursor in
                guard let cursor else { throw ContentApplicationError.invalidRequest }
                let likesRead = likes.beginServerRead()
                let page = try await useCase.page(cursor)
                likes.adopt(page.items, readSince: likesRead)
                return (page, nil)
            }
        )
        model.firstPageCursor = { [weak self] in
            self?.memberID.map { DynamicFeedCursor(source: .space(memberID: $0)) }
        }
    }

    /// 显示这个人（MID）的动态；与此刻相同时不动作，换人时丢弃旧人的列表，等页面加载。
    public func show(memberID: Int64) {
        guard memberID != self.memberID else { return }
        self.memberID = memberID
        model.reset()
    }

    /// 回到没有人的状态并丢弃列表内容（不发请求）。
    public func reset() {
        memberID = nil
        model.reset()
    }
}

/// 空间动态以窗口级参与者登记复核（不绑定来源：空间页压在任何来源之上），所以复核结果在这里按页面状态把关。
///
/// 列表请求复核照常递增代次。复核的结果只交给已经为此刻这个人加载过的列表：列表模型复核成功后会 `loadIfNeeded`，
/// 没有人时那是空游标的失败，有人但「动态」页签没打开过时那是替用户读一份没看过的账户内容；两者都不交，页签打开时由页面
/// 自己加载。已加载过的列表照常交：由它自己请求的复核成功后会重读，这时页签可能已切回投稿（同一个人、同一账户）。
extension DynamicSpaceFeed: AccountRevalidationParticipant {
    public var authenticationRevalidationGeneration: Int {
        model.authenticationRevalidationGeneration
    }

    public func authenticationRevalidationSucceeded() {
        guard hasLoadedForMember else { return }
        model.authenticationRevalidationSucceeded()
    }

    public func authenticationRevalidationFailed() {
        guard hasLoadedForMember else { return }
        model.authenticationRevalidationFailed()
    }

    private var hasLoadedForMember: Bool {
        memberID != nil && model.state != .idle
    }
}
