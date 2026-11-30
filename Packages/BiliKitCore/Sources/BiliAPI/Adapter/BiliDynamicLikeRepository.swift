import BiliApplication
import BiliModels

/// `DynamicLikeRepository` 的 B 站实现：转调窗口主 API 的动态点赞，并把远端失败映射为 `AccountWriteError`。
///
/// 无状态；底层 client 必须注入了账户写授权器（`LiveAPIClients.main`）。这个接口没有已知的专属业务码，失败都按共同映射
/// （`AccountWriteErrorMapping`）。取消原样传播。
public struct BiliDynamicLikeRepository: DynamicLikeRepository {
    private let client: BiliAPIClient

    public init(client: BiliAPIClient) {
        self.client = client
    }

    public func setLiked(_ liked: Bool, id: DynamicID, accountID: Int64) async throws {
        do {
            try await client.setDynamicLiked(liked, id: id, accountID: accountID)
        } catch {
            throw AccountWriteErrorMapping.error(for: error) { _ in nil }
        }
    }
}
