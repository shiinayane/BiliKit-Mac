import BiliAPI
import BiliAuth
import BiliNetworking
import Foundation

/// 生产 `BiliAPIClient` 的唯一构造处与账户读写 allowlist 的唯一声明处，按角色给出 client：窗口主 API、线路测速、
/// 观看进度 writer。
///
/// 每个 client 自有一个无凭据 ephemeral transport 工厂，授权器只按这里声明的 allowlist 放行。两种写能力分开：用户发起的
/// 账户写入（稍后再看等）只在窗口主 API（`main`）打开，观看进度 heartbeat 只在 `watchProgressWriter()` 打开，测速 client
/// 两者都没有；App 端的读取（首页推荐）与写入（不感兴趣）也只在窗口主 API 打开。调用方不能自选 allowlist 或写能力。
/// 见 SECURITY-MODEL §3。
enum LiveAPIClients {
    // 三组 allowlist 只引用 endpoint 导出的 path 常量（`BiliAccountReadPath`、会话校验的
    // `BiliAuthenticationService.sessionValidationPath`），不另写字面量；哪组放行哪些 path 是这里的决定。
    // 见 SECURITY-MODEL §3。
    static let accountSessionValidationAllowedPaths: Set<String> = [
        BiliAuthenticationService.sessionValidationPath
    ]

    static let mainAccountReadAllowedPaths: Set<String> = [
        BiliAccountReadPath.playURL,
        BiliAccountReadPath.playerInfo,
        BiliAccountReadPath.danmakuSegment,
        BiliAccountReadPath.danmakuView,
        BiliAccountReadPath.commentReplies,
        BiliAccountReadPath.commentDialog,
        BiliAccountReadPath.rootComments,
        BiliAccountReadPath.relatedVideos,
        BiliAccountReadPath.uploaderCard,
        BiliAccountReadPath.watchHistory,
        BiliAccountReadPath.watchHistorySearch,
        BiliAccountReadPath.watchLater,
        BiliAccountReadPath.favoriteFolders,
        BiliAccountReadPath.videoRelation,
        BiliAccountReadPath.favoriteFolderContent,
        BiliAccountReadPath.popular,
        BiliAccountReadPath.typeSearch,
        BiliAccountReadPath.allSearch,
        BiliAccountReadPath.videoDetail,
        BiliAccountReadPath.followings,
        BiliAccountReadPath.followingSearch,
        BiliAccountReadPath.followGroups,
        BiliAccountReadPath.followGroupMembers,
        BiliAccountReadPath.relation,
        BiliAccountReadPath.dynamicFeed,
        BiliAccountReadPath.spaceDynamicFeed,
        BiliAccountReadPath.dynamicFeedUpdate,
        BiliAccountReadPath.dynamicDetail,
        BiliAccountReadPath.articleView,
        BiliAccountReadPath.dynamicArticle
    ]

    /// 窗口主 API 可发出的用户账户写入；只引用 BiliAPI 的 `BiliAccountWritePath`，授权器另按自己的 schema 表逐条校验。
    static let mainAccountWriteAllowedPaths: Set<String> = [
        BiliAccountWritePath.watchLaterAdd,
        BiliAccountWritePath.watchLaterRemove,
        BiliAccountWritePath.favoriteMembershipUpdate,
        BiliAccountWritePath.favoriteFolderEntryRemove,
        BiliAccountWritePath.relationModify,
        BiliAccountWritePath.followSpecialAdd,
        BiliAccountWritePath.followSpecialRemove,
        BiliAccountWritePath.followGroupsAssign,
        BiliAccountWritePath.danmakuPost,
        BiliAccountWritePath.commentLike,
        BiliAccountWritePath.commentDislike,
        BiliAccountWritePath.dynamicLike,
        BiliAccountWritePath.articleReadHistory
    ]

    /// 窗口主 API 可发出的 App 端读取；只引用 BiliAPI 的 `BiliAppReadPath`。
    static let mainAppReadAllowedPaths: Set<String> = [
        BiliAppReadPath.recommendations,
        BiliAppReadPath.uploaderVideos,
        BiliAppReadPath.uploaderVideoSearch
    ]

    /// 窗口主 API 可发出的 App 端写入；只引用 BiliAPI 的 `BiliAppWritePath`，授权器另按自己的 schema 表逐条校验。
    static let mainAppWriteAllowedPaths: Set<String> = [
        BiliAppWritePath.recommendationDislike,
        BiliAppWritePath.recommendationDislikeCancel,
        BiliAppWritePath.videoLike,
        BiliAppWritePath.videoCoin,
        BiliAppWritePath.videoTriple,
        BiliAppWritePath.commentAdd
    ]

    static let cdnBenchmarkAccountReadAllowedPaths: Set<String> = [
        BiliAccountReadPath.playURL,
        BiliAccountReadPath.videoDetail
    ]

    static let watchProgressAccountReadAllowedPaths: Set<String>? = nil

    /// 窗口主 API：内容、播放、评论、弹幕、观看历史、稍后再看与收藏夹的读取，以及用户发起的账户写入。
    ///
    /// `isConfirmedSignedOut` 只给它的读取授权器：已确认未登录时 Keychain 不可用不影响游客浏览；写授权器不读它。
    static func main(
        deviceIdentity: BiliDeviceIdentity,
        isConfirmedSignedOut: @escaping @Sendable () -> Bool
    ) -> BiliAPIClient {
        make(
            deviceIdentity: deviceIdentity,
            accountReadAllowedPaths: mainAccountReadAllowedPaths,
            accountWriteAllowedPaths: mainAccountWriteAllowedPaths,
            appReadAllowedPaths: mainAppReadAllowedPaths,
            appWriteAllowedPaths: mainAppWriteAllowedPaths,
            historyWriteEnabled: false,
            isConfirmedSignedOut: isConfirmedSignedOut
        )
    }

    /// 线路测速：只读样本的详情与 playurl。
    static func cdnBenchmark(deviceIdentity: BiliDeviceIdentity) -> BiliAPIClient {
        make(
            deviceIdentity: deviceIdentity,
            accountReadAllowedPaths: cdnBenchmarkAccountReadAllowedPaths,
            accountWriteAllowedPaths: nil,
            appReadAllowedPaths: nil,
            appWriteAllowedPaths: nil,
            historyWriteEnabled: false,
            isConfirmedSignedOut: { false }
        )
    }

    /// 进程唯一的观看进度 writer：不做账户读取，只开 heartbeat 写授权。
    static func watchProgressWriter(deviceIdentity: BiliDeviceIdentity) -> BiliAPIClient {
        make(
            deviceIdentity: deviceIdentity,
            accountReadAllowedPaths: watchProgressAccountReadAllowedPaths,
            accountWriteAllowedPaths: nil,
            appReadAllowedPaths: nil,
            appWriteAllowedPaths: nil,
            historyWriteEnabled: true,
            isConfirmedSignedOut: { false }
        )
    }

    private static func make(
        deviceIdentity: BiliDeviceIdentity,
        accountReadAllowedPaths: Set<String>?,
        accountWriteAllowedPaths: Set<String>?,
        appReadAllowedPaths: Set<String>?,
        appWriteAllowedPaths: Set<String>?,
        historyWriteEnabled: Bool,
        isConfirmedSignedOut: @escaping @Sendable () -> Bool
    ) -> BiliAPIClient {
        let requestAuthorizer = accountReadAllowedPaths.map {
            BiliCredentialRequestAuthorizer(
                allowedPaths: $0,
                isConfirmedSignedOut: isConfirmedSignedOut
            )
        }
        let historyWriteAuthorizer: (any HTTPRequestAuthorizing)? =
            historyWriteEnabled ? BiliPlaybackHeartbeatRequestAuthorizer() : nil
        let accountWriteAuthorizer = accountWriteAllowedPaths.map {
            BiliAccountWriteRequestAuthorizer(allowedPaths: $0)
        }
        let appRequestAuthorizer = appReadAllowedPaths.map {
            BiliAppRequestAuthorizer(allowedPaths: $0, isConfirmedSignedOut: isConfirmedSignedOut)
        }
        let appWriteAuthorizer = appWriteAllowedPaths.map {
            BiliAppWriteRequestAuthorizer(allowedPaths: $0)
        }
        let transportFactory: @Sendable () -> any HTTPTransport = {
            URLSessionTransport(configuration: .credentialFreeEphemeral())
        }
        return BiliAPIClient(
            requestAuthorizer: requestAuthorizer,
            historyWriteAuthorizer: historyWriteAuthorizer,
            accountWriteAuthorizer: accountWriteAuthorizer,
            appRequestAuthorizer: appRequestAuthorizer,
            appWriteAuthorizer: appWriteAuthorizer,
            deviceCookies: deviceIdentity,
            transportFactory: transportFactory
        )
    }
}
