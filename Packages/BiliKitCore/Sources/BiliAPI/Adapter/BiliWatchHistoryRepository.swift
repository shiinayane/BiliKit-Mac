import BiliApplication
import BiliModels

/// `WatchHistoryRepository` 与 `ArticleReadHistoryRepository` 的 B 站实现：只按账户读取观看历史、为窗口账户记入读过的
/// 专栏，错误经内容域映射。
///
/// 无状态。读取时本地无凭据映射为“需要登录”；它对历史意味着窗口状态过期、同样需要复核，这一判断在
/// Library 的资料库列表 ViewModel（`LibraryVideoListModel`），见 SECURITY-MODEL §3。
public struct BiliWatchHistoryRepository: WatchHistoryRepository, ArticleReadHistoryRepository {
    private let client: BiliAPIClient

    public init(client: BiliAPIClient) {
        self.client = client
    }

    public func watchHistory(
        _ query: WatchHistoryQuery,
        after continuation: WatchHistoryContinuation?,
        pageSize: Int
    ) async throws -> WatchHistoryPage {
        do {
            return try await client.watchHistory(
                query,
                after: continuation,
                pageSize: pageSize
            )
        } catch {
            throw BiliAPIError.contentApplicationError(for: error)
        }
    }

    public func reportArticleRead(cv: Int64, accountID: Int64) async throws {
        do {
            try await client.reportArticleRead(cv: cv, accountID: accountID)
        } catch {
            throw BiliAPIError.contentApplicationError(for: error)
        }
    }
}
