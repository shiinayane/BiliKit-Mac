import BiliModels

/// 动态点赞的写入 port：让一个账户赞上或取消赞一条动态。
///
/// 实现是 BiliAPI 的 `BiliDynamicLikeRepository`；失败抛出 `AccountWriteError`，取消原样传播。服务端对重复点赞与重复取消都
/// 返回成功，调用方按界面显示的状态决定要的结果，不发切换。
public protocol DynamicLikeRepository: Sendable {
    func setLiked(_ liked: Bool, id: DynamicID, accountID: Int64) async throws
}

/// 动态点赞的入口；写入不重试、不排队。
public struct DynamicLikeUseCase: Sendable {
    private let repository: any DynamicLikeRepository

    public init(repository: any DynamicLikeRepository) {
        self.repository = repository
    }

    public func setLiked(_ liked: Bool, id: DynamicID, accountID: Int64) async throws {
        try await repository.setLiked(liked, id: id, accountID: accountID)
    }
}
