import BiliApplication

/// 窗口里读过的专栏记入观看历史：阅读栏读到正文后由动态详情模型交来 cv 号，这里为窗口账户发出一次写入。
///
/// 每个窗口一份，由 `WindowComposition` 持有。拥有在途的写入 Task（各自独立：连续打开几篇都各记一次）；不拥有账户（每次
/// 发出时取窗口此刻的可写账户，未登录或还在确认时不发）与写入本身（`ArticleReadHistoryRepository`，见
/// SECURITY-MODEL §3）。成功后经 `onReported` 告诉窗口（观看历史里还没有这一篇时下次出现刷新）；失败不提示、不重试、
/// 不参与账户复核，与观看进度一样不打扰阅读。关窗时 `cancel` 取消全部在途写入；换号时在途的那次绑定的是旧账户，授权器按
/// 账户绑定拒绝，不会记到新账户上。只在主线程使用。
@MainActor
final class ArticleReadHistoryReporter {
    private let repository: any ArticleReadHistoryRepository
    private let accountID: @MainActor () -> Int64?
    private let onReported: @MainActor (Int64) -> Void
    private var inFlight: [Int: Task<Void, Never>] = [:]
    private var nextToken = 0

    /// `onReported` 在一次写入成功后带着 cv 号调用（窗口据此决定观看历史要不要在下次出现时刷新）；失败与取消不调用。
    init(
        repository: any ArticleReadHistoryRepository,
        accountID: @escaping @MainActor () -> Int64?,
        onReported: @escaping @MainActor (Int64) -> Void
    ) {
        self.repository = repository
        self.accountID = accountID
        self.onReported = onReported
    }

    /// 把这篇专栏（cv 号）记入窗口账户的观看历史；未登录时不发。
    func report(cv: Int64) {
        guard cv > 0, let accountID = accountID() else { return }
        nextToken &+= 1
        let token = nextToken
        let repository = repository
        inFlight[token] = Task { [weak self] in
            let reported =
                (try? await repository.reportArticleRead(cv: cv, accountID: accountID)) != nil
            guard let self else { return }
            inFlight[token] = nil
            if reported, !Task.isCancelled { onReported(cv) }
        }
    }

    /// 关窗：取消全部在途写入。
    func cancel() {
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
    }
}
