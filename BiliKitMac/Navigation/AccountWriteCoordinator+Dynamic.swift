import BiliApplication
import BiliLibraryFeature
import BiliModels

/// 动态的赞：共用 `start` 的在途登记、关窗取消与凭据类失败的复核节流。
///
/// 乐观改动与回滚在 `DynamicLikeStore`（列表与详情页共用的那一份）；这里不持有点赞状态。
extension AccountWriteCoordinator {
    /// 让一条动态赞上（`isLiked`）或取消；返回是否发出：没有写入账户，或这条动态已有一次点赞在途时不发。
    ///
    /// `isLiked` 是卡片此刻显示的反面，按要的结果发出、不发切换：服务端对重复点赞与重复取消都返回成功，切换的结果取决于
    /// 服务端此刻的状态。同一条动态同时只有一次在途：两次请求到达服务端的先后不可知。界面先改；成功不提示（按钮本身已是
    /// 结果），效果交给本窗口与其他窗口（视频动态让播放同一视频的播放页重读互动状态）；失败放回并在写入结果胶囊里说明，
    /// 被取消时只放回。写后立刻读到的赞数晚一拍，所以不立即重读。
    @discardableResult
    func setDynamicLiked(_ isLiked: Bool, target: DynamicLikeTarget) -> Bool {
        guard let account = currentAccount(),
            !inFlight.keys.contains(where: { Self.isDynamicLike($0, on: target.id) })
        else { return false }
        let change = AccountWriteChange.dynamicLikeChanged(target, isLiked: isLiked)
        let optimistic = dynamicLikes.set(isLiked, for: target.id)
        start(
            change,
            account: account,
            reportsSuccess: false,
            appliedLocally: { true },
            rollback: { [dynamicLikes] in dynamicLikes.rollback(optimistic) },
            write: { [dynamicLikeWrite] in
                try await dynamicLikeWrite.setLiked(
                    isLiked,
                    id: target.id,
                    accountID: account.accountID
                )
                return AccountWriteEffect(accountID: account.accountID, change: change)
            }
        )
        return true
    }

    private static func isDynamicLike(_ change: AccountWriteChange, on id: DynamicID) -> Bool {
        if case .dynamicLikeChanged(let other, _) = change { other.id == id } else { false }
    }
}
