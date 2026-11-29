import BiliApplication
import BiliModels

/// `DynamicFeedRepository` 的 B 站实现：只按账户读取动态流与新动态数，错误经内容域映射。
///
/// 无状态。
public struct BiliDynamicFeedRepository: DynamicFeedRepository {
    private let client: BiliAPIClient

    public init(client: BiliAPIClient) {
        self.client = client
    }

    public func page(_ cursor: DynamicFeedCursor) async throws -> DynamicFeedRemotePage {
        try await mapped { try await client.dynamicFeedPage(cursor) }
    }

    public func unreadCount() async throws -> Int {
        try await mapped { try await client.dynamicUnreadCount() }
    }

    private func mapped<Value>(_ read: () async throws -> Value) async throws -> Value {
        do {
            return try await read()
        } catch {
            throw BiliAPIError.contentApplicationError(for: error)
        }
    }
}
