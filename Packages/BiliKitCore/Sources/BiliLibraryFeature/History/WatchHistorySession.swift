import BiliApplication
import BiliModels
import Observation

/// 观看历史来源的会话：工具栏的分类（全部、视频、专栏）、搜索草稿与已应用的关键词，以及条件到列表请求的映射。
///
/// 每个窗口一份，由 App 的窗口组装构造。拥有分类与关键词（只在窗口内存里，不持久化，见 SECURITY-MODEL §6）；不拥有
/// 请求、分页、generation 与复核（`model`）。构造时把第一页请求的求值交给列表（`firstPageCursor`），每次开始新的分页
/// 会话都按当前条件请求第一页，翻页沿用游标里的条件。换分类、提交或清空关键词从空列表重新加载
/// （`reloadReplacingContent()`）：旧条件的条目立即撤下，在途结果由列表丢弃，旧条件的下一页游标也与新列表的不等而被
/// 拒收。关键词是上一账户历史的检索词，换号、登出与关窗时清空；分类只是看法，不含账户数据，保留。工具栏控件与搜索框的
/// 宿主在 App，只绑定这里的状态。
@MainActor
@Observable
public final class WatchHistorySession {
    /// 当前列表的分类；默认「全部」。
    public private(set) var filter = WatchHistoryFilter.all
    /// 工具栏搜索框的文字；清空（只剩空白）且已按关键词搜索时恢复列表，提交前不影响列表（规则在 `LibrarySearchKeyword`）。
    public var searchDraft: String {
        get { keyword.draft }
        set {
            if keyword.updateDraft(newValue) {
                model.reloadReplacingContent()
            }
        }
    }
    /// 当前列表使用的关键词；空串表示按时间列出。
    public var appliedKeyword: String {
        keyword.applied
    }

    private var keyword = LibrarySearchKeyword()
    public let model: WatchHistoryViewModel

    public init(model: WatchHistoryViewModel) {
        self.model = model
        model.firstPageCursor = { [weak self] in
            WatchHistoryRequest(
                query: WatchHistoryQuery(
                    filter: self?.filter ?? .all,
                    keyword: self?.appliedKeyword ?? ""
                )
            )
        }
    }

    /// 工具栏选中另一个分类；与当前相同时不动作。
    ///
    /// 搜索中换分类时在新分类里搜同一个词。
    public func selectFilter(_ filter: WatchHistoryFilter) {
        guard filter != self.filter else { return }
        self.filter = filter
        model.reloadReplacingContent()
    }

    /// 提交规范化后的草稿作为关键词；与已应用的关键词相同时不重新加载。
    public func submitSearch() {
        guard keyword.submit() else { return }
        model.reloadReplacingContent()
    }

    /// 清除关键词与草稿，回到按时间列出。
    public func clearSearch() {
        guard keyword.clear() else { return }
        model.reloadReplacingContent()
    }

    /// 关窗、登出与换号：清空关键词，并丢弃列表内容（不发请求）。
    public func reset() {
        keyword = LibrarySearchKeyword()
        model.reset()
    }

    /// 窗口账户范围变化：清空关键词，再交给列表丢弃上一账户的内容并按需重新加载。
    public func synchronizeAuthenticationSession(
        scope: AccountSessionScope,
        isCurrentRoute: Bool
    ) {
        keyword = LibrarySearchKeyword()
        model.synchronizeAuthenticationSession(scope: scope, isCurrentRoute: isCurrentRoute)
    }
}
