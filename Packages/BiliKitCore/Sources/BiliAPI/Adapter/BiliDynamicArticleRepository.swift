import BiliApplication
import BiliModels

/// `DynamicArticleRepository` 的 B 站实现：只按账户读取专栏正文，错误经内容域映射。
///
/// 无状态。
public struct BiliDynamicArticleRepository: DynamicArticleRepository {
    private let client: BiliAPIClient

    public init(client: BiliAPIClient) {
        self.client = client
    }

    public func article(id: DynamicID) async throws -> DynamicArticleReading {
        do {
            return try await client.dynamicArticle(id: id)
        } catch {
            throw BiliAPIError.contentApplicationError(for: error)
        }
    }
}
