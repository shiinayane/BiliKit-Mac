/// 用户发起的账户写入的 endpoint path；`BiliAPIClient` 的写 endpoint 用它构造请求，App Composition 用它声明窗口主 API 的
/// 写 allowlist（`LiveAPIClients.mainAccountWriteAllowedPaths`）。
///
/// 与 `BiliAccountReadPath` 同理：endpoint 与 allowlist 引用同一个常量。BiliAuth 的 `BiliAccountWriteRequestAuthorizer`
/// 另有一张按 path 的封闭 schema 表（BiliAuth 不能依赖 BiliAPI，字面量各写一份），Composition 的测试核对 allowlist 里的
/// 每个 path 都能被它授权。观看进度 heartbeat 不在这里，它有自己的授权器。见 SECURITY-MODEL §3。
public enum BiliAccountWritePath {
    /// 加入稍后再看（`aid`、`csrf`，urlencoded）。
    public static let watchLaterAdd = "/x/v2/history/toview/add"
    /// 从稍后再看移除单条（`aid`、`csrf`，urlencoded，不签 WBI）。
    ///
    /// 网页稍后再看页没有用它，本项目也还没有实测；它有接口文档、多个第三方客户端在用，表单最简单，所以先用它。后备有两级：
    /// 1. `/x/v2/history/toview/v2/dels`，urlencoded、不签 WBI，字段 `resources=<aid>`（多个 Cookie 客户端这样用）：只需在这里
    ///    加一个 path 常量、在授权器 schema 表加一行（`resources` 只接受单个正整数）、写 allowlist 换成它；
    /// 2. 网页实际的 `v2/dels`（WBI 签名 + multipart）：需要改写管线与授权器，见授权器 schema 表的注释。
    public static let watchLaterRemove = "/x/v2/history/toview/del"
    /// 改变一个视频在若干收藏夹里的归属。
    ///
    /// 字段 `rid`、`type=2`、`add_media_ids`、`del_media_ids`、`platform=web`、`csrf`，urlencoded，不签 WBI；网页播放页的收藏
    /// 面板用的就是它，空的一侧以空串发送。
    public static let favoriteMembershipUpdate = "/x/v3/fav/resource/deal"
    /// 从一个收藏夹移除一个视频条目。
    ///
    /// 字段 `resources=<aid>:2`、`media_id`、`platform=web`、`csrf`，urlencoded，不签 WBI，与网页收藏夹页的单条「取消收藏」
    /// 相同；网页从 space 子域发出，这里与其他写入一样用 www 的 Origin 与 Referer，实机可用。接口接受逗号分隔的多个条目，
    /// 这里只发一个。
    public static let favoriteFolderEntryRemove = "/x/v3/fav/resource/batch-del"
    /// 关注或取消关注一个 UP 主（`fid`、`act=1|2`、`re_src=11`、`csrf`，urlencoded，不签 WBI）。
    ///
    /// 网页从空间页发出时还带 `gaia_source`、`spmid`、`extend_content` 等统计字段，这里不发；`re_src=11`（空间）是网页与
    /// 多个第三方客户端共同的取值。Origin 与 Referer 与其他写入一样用 www。
    public static let relationModify = "/x/relation/modify"
    /// 把一个已关注的人加入特别关注（`fid`、`csrf`，urlencoded，不签 WBI）。
    public static let followSpecialAdd = "/x/relation/tag/special/add"
    /// 把一个人移出特别关注（字段同加入）。
    public static let followSpecialRemove = "/x/relation/tag/special/del"
    /// 设置一个已关注的人所在的全部分组（`fids`、`tagids`、`csrf`，urlencoded，不签 WBI）。
    ///
    /// 实测按完整集合覆盖这个人的分组，特别关注（-10）也在其中；`tagids=0` 回到默认分组。接口接受逗号分隔的多个人，这里只发
    /// 一个。
    public static let followGroupsAssign = "/x/relation/tags/addUsers"
    /// 发送一条视频弹幕（`type=1`、`oid`（cid）、`msg`、`bvid`、`progress`（毫秒）、`color`、`fontsize`、`pool=0`、`mode`、
    /// `rnd`、`csrf`，urlencoded，不签 WBI）。
    ///
    /// 字段取自两个仍在维护的第三方客户端（PiliPlus、Darock-Bili），两者一致。`rnd` 是发送时刻的微秒时间戳：带上时服务端的
    /// 冷却是 5 秒，不带是 90 秒。网页附带的 `checkbox_type`、`colorful` 不发送。
    public static let danmakuPost = "/x/v2/dm/post"
    /// 点赞或取消点赞一条评论（`type=1`、`oid`、`rpid`、`action=1|0`、`csrf`）；点赞会同时取消点踩。
    public static let commentLike = "/x/v2/reply/action"
    /// 点踩或取消点踩一条评论（字段同点赞）；点踩会同时取消点赞。
    public static let commentDislike = "/x/v2/reply/hate"
    /// 点赞或取消点赞一条动态（JSON 正文 `dyn_id_str` 与 `up=1|2`，`csrf` 是唯一的 query，不签 WBI）。
    ///
    /// 网页新版动态页用的就是它（Origin 与 Referer 是 `t.bilibili.com`），实测对真实账号可用；重复点赞或取消也返回成功、
    /// 不重复计数，所以按界面显示的状态决定发 1 还是 2。旧版 `api.vc.bilibili.com` 的接口主机超出写凭据主机，不用。
    public static let dynamicLike = "/x/dynamic/feed/dyn/thumb"
    /// 把读过的一篇专栏记入观看历史（`aid` 是专栏的 cv 号、`type=5`、`csrf`，urlencoded，不签 WBI）。
    ///
    /// 接口文档只写了视频的字段；`type=5` 取自 PiliPlus，实测发出后专栏历史立即出现这一篇，只读正文不留历史。同一接口的
    /// 其他 `type`（视频与进度）不发，schema 也不收。
    public static let articleReadHistory = "/x/v2/history/report"
}
