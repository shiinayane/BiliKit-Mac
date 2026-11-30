import BiliAPI
import BiliApplication
import BiliModels
import BiliVideoDetailFeature
import Foundation

/// 评论正文链接的去向，由 Composition 按链接目标翻译；App 外壳只执行，不接触评论模型。
enum CommentLinkRoute: Sendable {
    case playback(PlaybackSelectionIntent)
    /// 正文时间戳：在当前视频里跳到该秒数并播放；`page` 是 `N#` 前缀给的分 P 序号，nil 指正在播的分 P。
    ///
    /// 翻译时不知道当前视频与分 P，是否原地跳转由 `CommentLinkOpener` 判断。
    case seek(seconds: Int, page: Int?)
    /// 在侧栏空间层打开。
    case space(memberID: Int64)
    /// 打开这条动态的详情页；没有详情页（没有评论区）的动态在浏览器中打开。
    case dynamicDetail(DynamicItem)
    /// 压一层搜索结果页，搜这个关键词；不写本机搜索历史，这个词不是用户自己输入的。
    case search(keyword: String)
    case web(URL)
    /// 点击后才能确定去向（短链、动态链接）：由 `resolve` 解析出真正的去向，解析不出时打开 `webFallback`（原短链、
    /// 动态的网页地址）。
    case resolving(resolve: @Sendable () async -> CommentLinkRoute?, webFallback: URL?)
}

typealias CommentLinkRouter = @Sendable (CommentLinkTarget) -> CommentLinkRoute?

/// 评论链接目标到 App 路由的唯一翻译处。
///
/// 每个窗口一份，由 `WindowAdapters.live` 构造；`shortLinkResolver` 持有本窗口的短链 session，
/// 关窗时由 adapter 的 `close` 失效（见 SECURITY-MODEL §4）。`dynamicItems` 按动态 ID 账户读取，未登录或读不到时
/// 动态链接回到浏览器。解析的在途 Task 不在这里，归 `CommentLinkResolution`。
struct CommentLinkRouting: Sendable {
    let linkResolver: BiliCommentLinkResolver
    let shortLinkResolver: BiliShortLinkResolver
    let dynamicItems: DynamicItemUseCase

    func route(for target: CommentLinkTarget) -> CommentLinkRoute? {
        switch target {
        case .video(let bvid, let page, let startSeconds):
            return .playback(
                PlaybackSelectionIntent(
                    bvid: bvid,
                    preferredPageNumber: page,
                    preferredStartSeconds: startSeconds
                )
            )
        case .timestamp(let seconds, let page):
            return .seek(seconds: seconds, page: page)
        case .space(let memberID):
            return .space(memberID: memberID)
        case .member(let user):
            // 播放侧栏已把 @ 提及直接打开为空间；经这里的同样进空间，非正整数 MID 没有去向。
            return user.id.memberID.map { .space(memberID: $0) }
        case .external(let reference):
            return linkResolver.externalURL(for: reference).map(CommentLinkRoute.web)
        case .search(let keyword):
            return .search(keyword: keyword)
        case .dynamic(let id):
            let dynamicItems = dynamicItems
            return .resolving(
                resolve: {
                    // 读不到（未登录、失败、条目被隐藏）时为 nil，回到浏览器；取消由解析的 owner 判断。
                    (try? await dynamicItems.item(id: id)).map(CommentLinkRoute.dynamicDetail)
                },
                webFallback: id.webPageURL
            )
        case .article(let cv):
            let dynamicItems = dynamicItems
            return .resolving(
                resolve: {
                    // 先按 cv 号查动态 ID 再读条目；查不到（未登录、旧版专栏没有动态 ID、失败）时回到浏览器。
                    (try? await dynamicItems.item(forArticle: cv)).map(
                        CommentLinkRoute.dynamicDetail
                    )
                },
                // 只用校验过的正整数 cv 号在本地拼出，见 SECURITY-MODEL §4。
                webFallback: URL(string: "https://www.bilibili.com/read/cv\(cv)")
            )
        case .shortLink(let reference):
            let routing = self
            return .resolving(
                resolve: {
                    // 解析结果不会再是短链；其余目标与正文里的链接走同一翻译。
                    await shortLinkResolver.resolve(target).flatMap(routing.route(for:))
                },
                webFallback: linkResolver.externalURL(for: reference)
            )
        }
    }
}
