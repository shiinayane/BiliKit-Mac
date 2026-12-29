# BiliKit 安全模型

本文列可执行、可测试的安全与隐私规则，每节先写它防什么。认证、远端来源、重定向、本地服务器、字幕、
弹幕、图片、缓存或更新相关改动必须先对照本文；模块边界与账户状态的界面行为见
[`ARCHITECTURE.md`](ARCHITECTURE.md)，单个类型的取值写在该类型的注释里。

## 威胁模型

保护的资产：

- **账号凭据**（`SESSDATA`、`bili_jct`、App 端 `access_token`）：拿到就能以用户身份读写账号；`access_token` 单独就够，
  不需要 CSRF。
- **观看与搜索隐私**：看了什么、搜了什么、属于哪个账号。
- **本机**：进程内的 loopback server，以及写到磁盘上的东西。
- **更新链**：最终安装到用户 Mac 上的代码。

防的对手：

- 网络路径上的第三方：重定向、非预期主机、协议降级。
- B 站接口返回的异常数据：任意 URL、超大或畸形正文、未知状态码，以及未公开接口的无通知漂移。
- 本机其他进程与浏览器里的网页：访问 loopback 端口、DNS rebinding。
- 我们自己的编程失误：把凭据带到不该带的路径、把内容写进日志或磁盘、把旧账户的结果写回新账户。

不防：已控制当前用户会话、可调试进程或可读屏幕的攻击者（见 §9）。

默认姿态：未知即失败关闭（媒体地址例外，只按公共 HTTPS 底线判断，见 §4）；失败时不降级为匿名、不换来源续传；除 §4 媒体来源尚未固定时的有限跟随外不跟随重定向。

## 1. 秘密与凭据

防：凭据离开 `BiliAuth` 与 Keychain，或被持久化到其他地方。

| 资产 | 规则 |
| --- | --- |
| Web Cookie | 只接受 TV 端扫码轮询成功或续期成功正文 `cookie_info.cookies` 里的白名单 `DedeUserID`、`DedeUserID__ckMd5`、`SESSDATA`、`bili_jct`、`sid`，五个必须齐全、不重名，`DedeUserID` 必须等于正文 `token_info.mid`，`cookie_info.domains` 必须含 `.bilibili.com`；未知 Cookie 丢弃。正文只给名称、值、到期时间与 `http_only`，domain（`.bilibili.com`）、path（`/`）与 Secure（真）由 `BiliAuth` 填写，不是服务端声明：这些 Cookie 只经授权器发往 HTTPS 的精确主机 |
| `auth_code`、完整二维码 URL | 只在 `BiliAuth` 内存；URL 封装为不可读的 `TVQRCode`，只在内存生成图像，不复制、不导航、不落盘 |
| `access_token` | 只接受同一份成功正文 `token_info` 里的 `access_token`（扫码签发为 32 个十六进制字符，续期签发约 220 个；只接受 32–512 个字母、数字、`-` 与 `_`，不需要转义也不会改变 query 结构）与 `expires_in`（正数，到期时刻按收到响应时计算）；轮询正文顶层的副本不解码；与 Cookie 存进同一个 envelope，任一过期整份凭据按过期删除，不存在只有其一的状态；只由 App 授权器放进发往 `app.bilibili.com` 的请求 query 或表单正文，唯一例外是 App 写授权器按 path 登记的精确主机（目前只有发评论的 `api.bilibili.com`，§3） |
| `refresh_token` | 只接受同一份 `token_info` 里的 `refresh_token`（32 个十六进制字符），与 access_token 同存同删；只由续期放进发往 `passport.bilibili.com` 的续期请求（§2），不进入任何业务请求；`sso` 等其他字段不解码 |
| 登录身份 | Presentation 只拿显示所需的非秘密投影；Keychain item 名称不含 UID |

- 持久秘密只存 Keychain：Security.framework generic-password、固定 service/account、
  `kSecUseDataProtectionKeychain`、`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`、非 synchronizable，
  保存一个版本化 envelope（版本 3：Cookie 加 `access_token` 与 `refresh_token`）；解码后重新校验名称、domain、path、Secure、
  值字符与大小以及 token 形状（domain、path、Secure 来自上表由 `BiliAuth` 填写的值，这里只防 envelope 被改写）。读到只有
  Cookie 的版本 1 或不含 refresh_token 的版本 2 按损坏凭据删除，用户重新登录一次；旧版 App 读到版本 3 同样会删除它。
- 凭据类型的 `description`／Mirror 不展示值。UserDefaults、文件、fixture、日志、截图、崩溃信息、
  App 恢复状态和验证记录都不得出现 Cookie、QR key、token 或完整认证 URL。
- Cookie、QR key、Keychain 类型、endpoint DTO 不越过 `BiliAuth`／`BiliAPI` 进入 Application 或 Feature。
- 不使用 `URLSession.shared`、共享 `HTTPCookieStorage`、`URLCredentialStorage` 或 WebView Cookie；
  不导入浏览器或手动粘贴的 Cookie（来源与范围无法校验）。

## 2. 登录状态机

防：未经验证的凭据被当成登录成功；登出或换号后旧账户的请求与结果继续生效。

- 登录用 TV 端扫码：取码（`/x/passport-tv-login/qrcode/auth_code`）与轮询（`.../qrcode/poll`）只连
  `https://passport.bilibili.com`，都是带 APP 签名（TV 的 appkey）的 urlencoded POST，不带 Cookie。`auth_code` 只接受 32 个
  十六进制字符；待显示 URL 只接受精确 `https://passport.bilibili.com/x/passport-tv-login/h5/qrcode/auth`，query 只能是
  这一次的 `auth_code`，防止二维码把手机带去别处确认。轮询状态在顶层 `code`：`86039` 未扫码、`86038` 过期、`0` 成功
  已经现场确认，`86090` 已扫码待确认按协议文档接受；其他值失败关闭，不回显服务端 message/payload。
- 成功后先在内存组 Cookie 请求 `/x/web-interface/nav`，`isLogin=true` 才在同一 actor generation 内
  写入 Keychain；旧 generation、取消、过期、校验或存储失败都清除临时秘密，不能返回登录成功。
- 轮询有最小间隔、总时限和次数上限；ViewModel 拥有 Task，actor 用 generation 与 poll ID 隔离旧结果。
- 续期（`AccountCredentialRenewal`，进程唯一、串行）：确认仍登录后，启动恢复与其他窗口换号后的复核只在凭据离到期（token
  与各 Cookie 里最早的到期时刻）不足 30 天时续期，本窗口之后的复核不论离到期多久都续期；两次续期请求至少相隔 10 分钟，不论
  起因与成败。请求是发往 `https://passport.bilibili.com/x/passport-login/oauth2/refresh_token` 的 APP 签名 POST，只带
  Keychain 里同一份凭据的 `access_key` 与 `refresh_token`。成功正文按上表同一规则校验成新凭据，账户必须与原凭据相同、
  不能已经过期，写回前再读一次 Keychain，仍是原来那一份才覆盖（防止把等待网络期间登出或换号的旧会话结果写回去；比较与
  写回之间仅一次 Keychain 调用的窗口不加锁）。续期失败（网络、业务码、正文不合规、Keychain）不删除凭据、不改变登录状态、
  不重试；续期一旦发出就做完，取消不打断，因为服务端可能已经轮换 token。
- 复核判定远端未登录时，只删除被校验的那一份凭据：校验期间凭据已被续期换掉就用新凭据再校验一次，不删刚续期的凭据。
- 恢复时重新校验：远端明确失效则清理（nav 的 `data.isLogin=false`，`code` 为 0 或 -101；其他非 0 码按
  校验不可用处理）；本地缺失／损坏／过期回退未登录；临时网络失败不删凭据。
- 登出顺序：取消认证任务 → 清二维码与内存 → 删除 Keychain item → 失效并重建 session → 发布未登录。
  本地登出不依赖网络；Keychain 删除失败时不得发布未登录。
- 账户变化（登出、换号、凭据失效）先全局推进所有窗口 API transport 的 authentication epoch；旧
  epoch 的请求与响应不得写回，并关闭依赖账户的播放器与报告 owner。登录成功不推进 epoch：登录方向由
  关闭依赖账户的播放器与各页面的 generation 隔离旧结果，新页面必须自己做到这一点。
- 认证失败不得影响游客热门、搜索、详情和播放。窗口已确认未登录（未登录状态、没有进行中或失败的复核、
  进程内没有窗口已发布登录）时，Keychain 不可用按“本地无凭据”处理；只有窗口主 API 的授权器读取该确认，
  认证服务自身的复核仍失败关闭。其余情况 Keychain 不可用一律失败关闭，不让已登录用户在不知情时降级为
  匿名；启动时 Keychain 就不可用会让复核失败，此时游客内容同样失败关闭，因为无法区分“从没登录”与
  “已登录但读不到凭据”。

## 3. 哪些请求可以带凭据

防：凭据被带到预期之外的主机、路径或方法；写请求被构造成预期之外的操作。

默认所有网络匿名，不带凭据。搜索页的 B 站热搜（`/x/web-interface/search/square`）、
搜索框联想（`/x/web-interface/suggest`）与播放页的「正在看」人数（`/x/player/online/total`，只在播放中每分钟一次）
无论是否登录都匿名读取，且不带任何 Cookie（`unlinkedAnonymous`，连设备 Cookie 也不带）。联想是唯一会发送未提交输入的请求：
只在搜索框获得焦点或编辑、系统索取联想时停顿后发出，新输入、提交、选中或失去焦点都取消在途请求；输入按
搜索规则规范化（≤ 100 字），结果只在内存中用于当次菜单。评论正文里 B 站标出的搜索词只在用户点击时作为一次视频
搜索发出，关键词是正文里显示的那段文字（规则见 §4），不写本机搜索历史；它预填进压栈搜索页的搜索框后，与其他草稿
一样只在用户聚焦或编辑搜索框时才可能作为联想输入发出。

唯一的非凭据 Cookie 是设备标识 `buvid3`、`buvid4` 与 `b_nut`（防：缺少浏览器都有的设备 Cookie 让网页端读取更容易被
风控；同时不让它变成跨账户的关联键）。

- 它们不是凭据：不证明账户身份，不进 Keychain，也不经授权器。进程唯一的 `BiliDeviceIdentity` 拥有它们，持久化规则见 §6。
- 来源：匿名 `GET /x/frontend/finger/spi`（不带任何 Cookie）下发的 `b_3`／`b_4`，`b_nut` 取下发时刻。值只接受 Cookie 安全的
  字符与有限长度，否则按 spi 不可用处理；spi 不可用时在内存中按同样格式生成 `buvid3`，不持久化，下次启动再取。
- 携带范围：`api.bilibili.com` 的网页端读取（`anonymous` 与 `accountRead`，含 WBI nav、详情、playurl、评论、弹幕与搜索）
  在授权之后附加，排在授权器给出的 Cookie 之后。写入（heartbeat、网页端与 App 端账户写入）、App 端读取、热搜、联想与
  「正在看」人数都不携带；媒体 CDN、图片、字幕正文与 loopback 请求同样不带（§4、§5）。
- 轮换：登出与凭据失效时随账户会话清除并重新取得，匿名阶段的请求不与上一个账户共用设备标识；登录成功不轮换。
- 激活：不分登录状态，每个进程在把某个设备标识交给第一个请求之前，向 `/x/internal/gaia-gateway/ExClimbWuzhi` POST 一次
  网页指纹脚本的最小形状（固定键与随机值，不读取本机环境），只带设备 Cookie、不带账户凭据；失败静默、不重试。未激活的
  `buvid3` 会让搜索收到 `v_voucher` 挑战，所以激活先于任何携带它的请求。spi 与激活各自限时 5 秒，超时分别退回本地值或跳过激活。

只有五个授权器，均由 Composition 注入
`BiliAPI`：账户读取、App 端读取、自动的观看进度写入，与用户发起的网页端和 App 端账户写入。

**账户读取**（`BiliCredentialRequestAuthorizer`）

- 只允许 `https://api.bilibili.com`、端口缺省或 443、GET、无 userinfo／fragment、路径编码规范，
  且 path 在 `LiveAPIClients`（Composition）声明的 allowlist 内（主客户端、测速客户端、会话校验各一组）。allowlist 只引用
  endpoint 导出的 path 常量：BiliAPI 的 `BiliAccountReadPath`，会话校验为 BiliAuth 的
  `BiliAuthenticationService.sessionValidationPath`；WBI nav 与它同 path 但永远匿名，在 BiliAPI 另有一份。endpoint 与 allowlist 两处
  声明是有意的：把一个 endpoint 误标成账户读取需要同时改两处。
- 调用方已带 `Cookie`、`Authorization` 或 `X-CSRF-Token` 时拒绝；每次授权生成新请求，不缓存 header。
- 授权器拒绝（path 不在 allowlist、形状不合规）是客户端编程错误，映射为 `invalidRequest` 失败关闭，不给
  重试、不触发复核；新增账户读取 endpoint 漏配 allowlist 就表现为该功能稳定失败。
- `BiliAPIClient` 的 endpoint 扩展逐请求决定匿名或账户读取，并独占 path/query schema；请求 builder
  只在 `BiliAPI` 内部可见，adapter 不构造 `RequestAccess`；授权器不复制业务规则。
- 业务码 -101 只在请求实际带凭据发出时映射为凭据失效；匿名发出的请求收到 -101 是“需要登录”，不触发
  复核。两种写请求自行把 -101／-111 视为凭据失效，见下文。
- 只按账户读取的 endpoint（观看历史的列出与搜索、稍后再看、收藏夹、关注列表与分组、单人关注关系、关注动态流与新动态数、一个人的空间动态（未登录时接口返回空列表而不是错误，匿名请求会被误读成没有动态）、按 ID 读单条动态、按 cv 号查专栏的动态 ID、专栏正文、字幕目录、测速样本、
  播放页的点赞投币收藏状态等）在本地无凭据时直接失败，不匿名回退；其余登录增强读取匿名请求同一 endpoint，主播放 playurl 改用带游客参数的
  匿名请求。播放器信息（`/x/player/wbi/v2`）上有两种读取：字幕目录只按账户读取，分段章节是登录增强读取；两者各自
  发请求、各自决定无凭据时怎么办，不共用一次响应。
  登录增强读取的响应里属于观看者的字段（名片的 `following`）只在请求实际带凭据发出时采用，匿名回退时按未知：
  否则未登录或读不到凭据时会把“未知”显示成“未关注”。
  评论读取（根评论、楼中楼与对话）只发视频与动态的评论区：`type` 只能是 1（视频）、11（图文）、12（专栏）或 17（纯文字与
  转发动态），`oid` 是正整数；其他 `type` 在客户端拒绝，不发出请求（防动态数据里的评论区字段把读取引到没有实测过的对象）。
  动态流的下一页游标取自上一页响应，只接受 1–20 位十进制数字后才拼回 query。按 ID 读单条动态的 ID 来自正文与评论里的链接，
  只有通过 `DynamicID` 校验（纯十进制数字）才拼进 query；回来的条目 ID 必须与请求的相同，否则按失败处理。专栏的 cv 号同样来自链接，只收正整数；`article/view` 只读 `dyn_id_str`，它也要通过 `DynamicID` 校验后才用来读条目。
  以窗口账户 mid 为参数的读取（收藏夹列表，关注列表、分组与总人数的 `vmid`／`mid`），mid 只取自窗口账户范围，认证仍在
  确认、或其他窗口换号而本窗口还没复核到时不读取，否则会用新账户的 Cookie 读旧账户的 mid。关注内搜索
  （`/x/relation/followings/search`，签 WBI）只在用户回车提交时发出按 `SearchText` 规范化后的关键词，不发未提交的输入。
- 只按账户读取的来源只在是当前来源时读取，不在本页时不在后台读取账户内容；例外是侧栏「关注」组的分组（名称、人数）与
  全部关注总人数（关注列表与分组成员仍只在本页读取），以及侧栏的收藏夹列表
  （名称、私密与默认标记）：窗口已登录就读取，账户变化时清空并按新账户重读，夹内视频仍只在本页读取；以及用户打开
  「收藏到…」面板时读取同一列表附带该视频的归属，面板关闭即丢弃；用户每次打开「设置分组…」面板（或重试）时读一次单人
  关系（`/x/relation`，只对已知关注的人；它是按完整集合覆盖的写入的底），结果与关注页读到的关系、写入确认的关系一起只留在窗口内存，
  账户变化或关窗即丢弃；关注页卡片菜单不为单张卡片读取，自定义分组页里分组未知的人「加入特别关注」与「设置分组…」不可用。
  写入之后 15 秒的宽限期内，与写入确认值矛盾的关系读取按确认值，侧栏分组人数与收藏夹条数的重读丢弃、宽限期结束后补读一次
  （防旧值盖掉刚写入的分组与条数，见 ARCHITECTURE「账户写入」）。
- 凭据损坏、过期、Keychain 不可用（§2 已确认未登录的窗口除外）、403/412、业务拒绝、非 JSON、redirect
  一律失败关闭，不自动匿名重试。唯一的重试例外是弹幕分段被 HTTP 412 拒绝时，以同一授权方式、同一 WBI key
  再请求一次，不降级为匿名，弹幕会话不再叠加重试。复核与重载见 ARCHITECTURE「认证」。
- WBI 签名请求在授权前先匿名取 nav；只按账户读取的签名 endpoint 在本地无凭据时，在 nav 之后的授权阶段
  失败，不发出该 endpoint 请求。WBI key 的 nav 请求保持匿名。只有业务码 -403 或 `v_voucher` 挑战时强制刷新 key 并重试一次；HTTP 403／412 是风控，按受限失败关闭，不换 key。
  所有签名读取共用 `BiliAPIClient.signedRequest`：取 nav、换 key 重试与响应返回期间认证 epoch 变化时丢弃结果，
  不以新会话补发；会话失效后返回的 nav 也不写回 key 缓存。

**App 端读取**（`BiliAppRequestAuthorizer`）

防：access_token 被带到 `app.bilibili.com` 之外或 allowlist 之外的接口；签过名的带凭据 URL 被改写或泄露。

- 只允许 `https://app.bilibili.com`、端口缺省或 443、GET、无正文、无 userinfo／fragment、路径编码规范，且 path 在
  `LiveAPIClients` 声明的 App allowlist 内（只引用 BiliAPI 的 `BiliAppReadPath`，目前是首页推荐 `/x/v2/feed/index`、UP 主空间投稿
  `/x/v2/space/archive/cursor` 与空间内搜索 `/x/v2/space/search`；空间投稿的翻页游标取自上一批响应，只接受十进制数字后才
  拼回 query；空间内搜索只在用户回车提交时发送规范化后的关键词，不发未提交的输入）；
  只有窗口主 API 注入它。调用方自带 `access_key`、`appkey`、`ts`、`sign`、`mobile_access_key`、重复的 query 字段或凭据类
  header 一律拒绝。
- 凭据按账户读取的同一规则读取（每次读 Keychain，损坏或过期删除后报告失效，Keychain 不可用只在 §2 已确认未登录时按
  无凭据处理）。有凭据时把 `access_key` 放进 query，再用 TV 的 appkey 对全部参数做 APP 签名；本地明确无凭据时只签名、
  不带凭据（未登录用户的匿名 App 推荐、空间投稿与空间内搜索）。凭据失效、Keychain 不可用与请求不合规都不降级为匿名签名。
- App 端请求即使匿名也必须签名：`appRead` 访问总是经这个授权器，没有它的 client 不发出请求，授权失败也不退回未签名的
  原请求。授权结果带回是否附带了凭据，业务码 -101 只在带了凭据时是凭据失效（触发复核），否则是“需要登录”。
- 签名后的 URL 本身就是凭据：管线原样发出、拒绝 redirect，不改写 query；日志与诊断按 §8 不记录 URL。

**自动写入：观看进度**（`BiliPlaybackHeartbeatRequestAuthorizer`）

- 仅 `POST https://api.bilibili.com:443/x/click-interface/web/heartbeat`；header 集合固定为 `Accept`、
  `Content-Type`、`Referer`、`User-Agent`，query 与表单字段按固定 schema 逐项校验并交叉核对。
- 只发送 `SESSDATA`，`bili_jct` 仅在 `BiliAuth` 内作为 `csrf` 注入表单。
- 游客不创建写意图。403/412、认证、网络、解析或业务失败只关闭匹配的报告会话，不触发认证重校验，
  不影响 AVPlayer。进程内单并发，每窗口有界合并，最终退出边界优先。
- 不建立离线队列，不持久化位置或待发送请求，不崩溃恢复写入。
- 这个授权器只放行 heartbeat；用户发起的写入走下面的独立授权器，两者不互相泛化。

**用户发起的账户写入**（`BiliAccountWriteRequestAuthorizer`）

防：点错或被构造的请求改动账号；写入落到另一个账户；一次写入扩大成批量或清空。

- 目前只有稍后再看的加入（`POST /x/v2/history/toview/add`）与移除（`POST /x/v2/history/toview/del`），收藏的归属改动
  （`POST /x/v3/fav/resource/deal`）与夹内移除（`POST /x/v3/fav/resource/batch-del`），以及播放页侧栏、整页空间页与关注页卡片菜单的关注与取消关注（`POST /x/relation/modify`，只收单个 UP 主
  `fid`（正整数），`act` 只能是 1（关注）或 2（取消），`re_src` 固定为 11；拉黑、悄悄关注、移除粉丝等其他 `act` 一律拒绝），
  以及关注页卡片菜单与「设置分组…」面板的特别关注与分组（`POST /x/relation/tag/special/add` 与 `.../special/del` 只收单个
  `fid`；`POST /x/relation/tags/addUsers` 只收单个 `fids` 与 `tagids`：单独的 `0`，或不重复的 `-10` 与正整数，空串与混入 `0`
  的都拒绝。这个接口按完整集合覆盖这个人的分组、特别关注也在其中，所以面板总是发出完整集合，只以读到或写入确认的完整分组为底，
  分组未知时不能提交；这三项只对窗口关系存储确认已关注的人发出：对没关注的人发出时会不会顺带关注没有实测），
  以及发送普通视频弹幕（`POST /x/v2/dm/post`：`type` 固定为视频、`pool` 固定为普通池，`mode` 只收滚动、底部与顶部，颜色与字号
  只收输入胶囊的候选，正文按发送前同一规则校验为单行、非空、不超过 100 字；高级、代码与 BAS 弹幕一律拒绝。正文由用户提交，
  只在发送时出现在请求里，不记录、不持久化；本地上屏的那一条随弹幕会话清空），以及评论的赞与踩（`POST /x/v2/reply/action`
  与 `.../reply/hate`：`type` 只收可写评论区（见下文发评论），`oid` 与单条评论 `rpid` 都是正整数，`action` 只能是 1（打开）或 0（取消）），以及动态点赞（`POST /x/dynamic/feed/dyn/thumb`：JSON 正文只有字符串的
  `dyn_id_str`（动态 ID 形状）与整数的 `up`，`up` 只能是 1（赞）或 2（取消），不收 0（切换），网页附带的 `spmid` 不发送也不
  接受），以及读过的专栏记入观看历史（`POST /x/v2/history/report`：`aid` 只收单个 cv 号，`type` 固定为 5（专栏）；同一接口的视频上报（其他 `type`，带 `cid` 与进度）一律拒绝。它在阅读栏读到专栏正文时自动发出，与观看进度一样不经写入结果提示）。发评论不在这里，走下面的 App 端写入。
  `toview/del` 的 `aid` 在接口文档里
  可选、带 `viewed=true` 会删除全部已看完的视频；schema 强制要求 `aid` 并拒绝 `viewed`，所以发不出“一次清空”，不得把 `aid`
  改成可选。`batch-del` 接受逗号分隔的多个条目，schema 只收单个 `<aid>:2`；`deal` 只收单个视频、固定 `type=2`，两侧夹 id
  列表各自不重复、互不相交、至少一侧非空、有上限。换用其他接口时同样只收单个视频，不收批量；需要 WBI 签名或 multipart 正文时，要给 schema 加对应维度
  并封闭校验，不得放宽成接受任意正文或 query。
- 只有窗口主 API 注入这个授权器，写 allowlist 由 `LiveAPIClients` 声明、只引用 BiliAPI 的 `BiliAccountWritePath`；测速与
  观看进度 client 没有写能力。新增写操作需要 ROADMAP 里的产品决定，并在授权器的 schema 表里逐条登记 path、表单字段与
  取值形状、固定 Referer 与 Cookie 白名单，不得放宽为通用写入。
- 每个请求必须精确命中：`https://api.bilibili.com`、端口缺省或 443、POST、无 query／userinfo／fragment、path 同时在
  allowlist 与 schema 表里；header 集合固定（`Accept`、该 path 正文格式的 `Content-Type`、该 path 规定的固定 `Origin` 与
  `Referer`、`User-Agent`；`Origin` 缺省是 `https://www.bilibili.com`，动态点赞是动态页 `https://t.bilibili.com`）；正文有大小
  上限，字段名恰为 schema 的必需字段加可选字段的子集，同名字段重复、调用方自带 `csrf` 或凭据类 header 一律拒绝。正文格式按
  path 固定：urlencoded 表单，或扁平 JSON 对象（目前只有动态点赞）——JSON 的每个字段类型固定（字符串或整数，布尔与小数不算
  整数），正文必须与 BiliNetworking 的 `HTTPJSONBody` 对解出的字段重新编码的结果逐字节相同，挡住重复键、键序与空白变化等
  “同一组字段的另一种写法”。
- 账户绑定：写请求带窗口账户的 mid（`RequestAccess.accountWrite(expectedAccountID:)`），授权器每次读 Keychain，凭据的
  `DedeUserID` 不等于它时按凭据失效拒绝，但不删除凭据（多半是本窗口范围过期、Keychain 里已是另一窗口登录的账户）。损坏或
  过期的凭据照常删除；Keychain 不可用一律失败关闭，不读“已确认未登录”。
- 只发送该 path 白名单里的 Cookie（目前只有 `SESSDATA`），`bili_jct` 只由授权器注入：表单 path 拼在正文末尾，JSON path
  作为 URL 上唯一的 query `csrf`（请求本身仍不得带 query，接口只认 query 里的 csrf）；不附加设备 Cookie。csrf 因此会出现在
  JSON 写请求的完整 URL 里：这个 URL 只存在于授权后发出的那一个请求，产品代码不记录网络日志、错误不带 URL（§8），session
  没有 URL cache。
- 只在窗口账户已确认登录且 mid 已知、不在复核、没有其他窗口换号待复核时发出（与收藏夹列表同一规则）；认证 epoch 推进时
  在途写入按取消结束、结果不写回。
- 响应先判定状态 envelope（有大小上限、须像 JSON，不回显 message），`code` 为 0 但 `data` 只有 `v_voucher` 是风控挑战、
  不算成功；-101、-111 与账户不符为凭据失效，触发一次窗口复核；风控按受限；关注的 -403 是 B 站拒绝这个客户端（不复核、
  不重试，胶囊只说明被拒，不给网页入口）；其余业务码的分类在 `AccountWriteError`。一律不自动重试、不排队、不持久化
  待写入请求或结果。

**用户发起的 App 端写入**（`BiliAppWriteRequestAuthorizer`）

防：access_token 被带进 allowlist 与 schema 之外的 App 接口或主机；写入以匿名或另一个账户的身份发出；举报类反馈被当作「不感兴趣」
发出；一次写入扩大成多个稿件或超出投币上限；评论关联正文里没有的用户。

- 目前有三类，方法按 path 固定：
  - 首页推荐的「不感兴趣」与撤销（`GET https://app.bilibili.com/x/feed/dislike` 与 `.../dislike/cancel`）：query 恰为
    `goto=av`、单个稿件 `id`（正整数）、一个 `reason_id`（正整数，取自卡片给出的原因），以及与首页推荐请求相同的
    `mobi_app=iphone`、`device=pad`、`build=1`。卡片同一处的举报类反馈以 `feedback_id` 发送，不提供，schema 也不接受。
  - 播放页的点赞（`POST /x/v2/view/like`，单个 `aid`，`like` 只能是 0（点赞）或 1（取消））、投币（`POST /x/v2/view/coin/add`，
    `multiply` 只能是 1 或 2、`select_like` 0 或 1）与三连（`POST /x/v2/view/like/triple`，只有 `aid`）：urlencoded 表单，只收
    实测成功的最少字段。网页的这三个接口会对部分账号或稿件以 -401／-403 拒绝，同一时刻 App 端成功，所以改走这里。
  - 发评论与回复（`POST https://api.bilibili.com/x/v2/reply/add`）：`type` 只收可写评论区——视频（1）、图文（11）、专栏（12）
    与纯文字和转发动态（17），与赞踩共用 `CommentSubjectIdentity.writableTypes` 一份，`oid`（正整数），`message` 按发送前
    同一规则校验（非空、去掉首尾空白后不变、不超过 1000 字、除换行外没有控制字符），`plat` 固定为 2；回复时 `root` 与
    `parent`（正整数）必须成对出现；`at_name_to_mid` 可选，出现时只能是 1 到 10 项「昵称 → 正整数 mid」的 JSON 对象，且每个昵称都以
    「@昵称」出现在正文里，挡住借提及关联正文里没有的人。网页附带的 `gaia_source`、`pictures`、`sync_to_dynamic` 不发送，
    schema 也不接受。这是唯一不在 App 主机上的 App 端写入：主机按 path 精确登记（不用后缀匹配），其余 App 读写仍只认
    `app.bilibili.com`；正文上限为它单独放宽到 16 KiB。网页 Cookie 写入发出的评论实测被收下却对所有人隐藏，所以走这里。
    可写评论区与可读的分开登记：读取实测过的类型不因此就能写，加入一种评论区要先在那里实测发评论、确认对其他人可见（挡住
    把写入引到没有实测过的对象）；同一评论区里的赞、踩与回复与视频同一接口、同一字段，不逐一实测。
    正文由用户提交，只在发送时出现在请求里，不记录、不持久化；本地插入列表的那一条随评论列表清空。
- 只有窗口主 API 注入这个授权器，allowlist 由 `LiveAPIClients` 声明、只引用 BiliAPI 的 `BiliAppWritePath`，与 App 端读取的
  allowlist 分开；新增 App 写操作同样需要 ROADMAP 的产品决定，并在授权器的 schema 表里逐条登记。
- 目标校验与 App 端读取相同（精确主机与端口、路径规范、无 userinfo／fragment）；GET 无正文，POST 无 query、
  `Content-Type` 为 urlencoded、正文有大小上限；调用方自带 `access_key`、签名参数、重复字段或凭据类 header 一律拒绝，
  授权器拒绝映射为 `invalidRequest`。不带 Cookie、csrf 与 Referer。
- 写入从不匿名：凭据按写入的规则读取（本地无凭据失败，损坏或过期删除后报告失效，Keychain 不可用失败关闭）；账户绑定与网页
  写入相同（`RequestAccess.appWrite(expectedAccountID:)`，`DedeUserID` 不符时按凭据失效拒绝、不删除）。通过后把 `access_key`
  放进 query 或表单再做 APP 签名，签名后的 URL 或正文只能原样发出，见上文 App 端读取。
- 响应按网页写入的同一规则判定（同一段代码），只有投币（附带点赞是否成立）与三连（逐项结果、`multiply`、风控标记）解码
  `data`，三连报告风控时按受限处理；点赞、投币、三连的 -403 仍按 B 站拒绝这个客户端处理（结果胶囊给出「在浏览器中
  打开」）。App 端对已赞的视频再点赞同样返回成功，原状态只取自读到的互动状态。发出条件、epoch 与不重试、不排队也相同。

**永不携带凭据**：WBI nav、图片、视频／音频 CDN、字幕正文、loopback server、二维码 URL、评论外链与短链解析、
Sparkle 更新网络，以及任何 redirect 后的主机。只认精确主机，不使用 `*.bilibili.com` 后缀匹配：后缀匹配会把凭据交给任何子域。

## 4. 远端来源与重定向

防：接口返回的地址把请求引到非预期主机或本机网络；畸形或超大响应进入解码器。媒体、字幕、图片与外链请求本来不带凭据，
来源白名单主要限制连接面与 IP 暴露，并让来源变化表现为失败而不是悄悄放行。媒体是例外：B 站把媒体分给随地区与运营商
变化的第三方 CDN，白名单跟不上，拒绝即无法播放，所以媒体地址只受公共 HTTPS 底线、跳数与响应校验约束（见下表）。

所有 API、认证、媒体、字幕、短链与图片 session 都从 `BiliNetworking` 唯一的
`URLSessionConfiguration.credentialFreeEphemeral()` 基线构造：ephemeral、`httpShouldSetCookies = false`、
无 Cookie 与凭据 storage、无 URL cache，默认交互式请求超时，只有用途确实不同的调用方覆盖超时；持有 session
的一方都拒绝 redirect，`URLSessionTransport` 没有跟随选项。Range 媒体 transport 与图片管线在重定向回调里就以该 3xx 失败并取消 task：被拒绝的
重定向要等 3xx 正文传完才作为最终响应交给 delegate，正文卡住或涓流时请求会拖到空闲超时。
媒体 Range client 自己决定是否发下一跳：只有读 SIDX 与 progressive 尚未固定来源时跟随，最多 4 跳，并按首个请求同样
构造（去 `Cookie`／`Authorization`）。每跳实际请求的地址与接口给出的地址按同一规则取（`BiliMediaCDNURLPolicy.connectableURL`，
见下表）：能直连的目标不限域名，不能直连的 MCDN 节点改请求 proxy-tf 代理地址，其余不跟随。回了 206 的最后一跳（或代理地址）
成为唯一来源，固定时再按公共 HTTPS 底线复核。已固定来源的请求（init、DASH 分段、progressive 固定之后）与 CDN 测速遇到 3xx 仍按失败处理，
同一路媒体的字节不来自两个节点。
`PublicHTTPSURLPolicy` 是基线：HTTPS、无 userinfo／fragment、端口缺省或 443，拒绝 IP literal 与
`localhost`／`.local`／`.internal`／`home.arpa`。它不解析 DNS，不能证明域名不指向私网，
所以各用途再叠加专属规则：

| 用途 | 允许来源 | 其他限制 |
| --- | --- | --- |
| 媒体（DASH、progressive） | 只来自 playurl 接口与由它发起的重定向，客户端只连过 `PublicHTTPSURLPolicy` 的地址，不限域名（`BiliMediaCDNURLPolicy.connectableURL`）。不能直连的 MCDN 节点（`*.mcdn.bilivideo.cn`／`.com`／`.net` 上的非 443 端口或明文地址、IP 主机上的 `/v<数字>/resource`）不直连，改成 B 站 proxy-tf 代理地址 `https://proxy-tf-all-ws.bilivideo.com/?url=<节点地址>`，由代理去节点取字节、客户端拿到的仍是 HTTPS；其余明文、IP literal、本地域名与非 443 地址丢弃或不跟随。B 站主机族（`bilivideo.com`／`.cn`、`szbdyd.com` 及子域、`upos-*.akamaized.net`，`isKnownHost`）只用于排序：排在陌生主机之前 | DTO 映射与每个跟随的重定向按 `connectableURL` 取地址；bridge 读取 SIDX 前、loopback 媒体资源构造与 progressive 固定来源时再按 `PublicHTTPSURLPolicy` 复核；Range client 本身也只执行 `PublicHTTPSURLPolicy`。响应须为精确 206 与起止一致的 `Content-Range`，正文逐字节计数、长度必须精确；媒体分段另核对 `Content-Range` 完整长度、不要求 `Content-Length`（部分 CDN 省略），progressive 另要求 `Content-Length` 与 `Content-Type`；SIDX 与 init（音频格式、HDR 档的动态范围）区间有上限，超限时不发请求。读取都先验证响应头再接收正文，超出区间立即取消。构造每个 Range 请求时统一去除调用方 headers 里的 `Cookie`／`Authorization` |
| 字幕正文 | `SubtitleURLPolicy`：`https://aisubtitle.hdslb.com/bfs/...` | 正文 ≤ 2 MiB；新主机先失败关闭 |
| 评论头像、表情、正文图片、链接前置图标，动态的作者头像、表情与图片（含专栏正文里的图），热搜图标 | `BiliBFSImageURLPolicy`：`i0`／`i1`／`i2.hdslb.com` 与相册域名 `album.biliimg.com` 的 `/bfs/` 路径（`http:` 与协议相对地址先升级为 HTTPS） | 拒绝 query、fragment、点段、编码分隔符；缩略参数写在 path 上，加参数后的地址再过一次同一规则；热搜图标不合规时只丢图标、保留文字 |
| 视频封面（含动态里内嵌的视频）与分段章节封面，卡片、侧栏账号、关注列表、UP 主名片与空间头部的头像 | 接口返回的 HTTPS URL（`http:`、协议相对地址升级为 HTTPS），映射时与图片管线请求前各过一次 `PublicHTTPSURLPolicy` | 由图片管线限制；加缩略参数后再过一次同一基线 |
| 评论、简介与动态正文（含专栏正文）的外链 | 动态正文与专栏正文的链接只取 B 站标出的节点（专栏的链接卡片不取跳转地址，只显示标题）（视频节点的 BV 号、@ 的 MID，其余节点的 `jump_url` 按本行同一分类），不对纯文字另做识别；视频链接只回送合法 BVID（av 号在本地换算，不发请求），分 P 序号与起播秒数只取正整数；@ 成员与空间链接只允许正整数 MID，在应用内打开空间；动态链接只认 `t.bilibili.com/<id>`、视频页主机上的 `/opus/<id>` 与手机版 `/dynamic/<id>`，只回送通过 `DynamicID` 校验的 ID（query 与 fragment 不读），点击后按 ID 账户读取这条动态再进详情，未登录、读不到或回来的条目不是请求的那条时，打开在本地用这个 ID 拼出的 `https://t.bilibili.com/<id>`；专栏的旧式链接只认视频页主机上的 `/read/cv<正整数>`，点击后先按 cv 号账户读取动态 ID 再同上读条目，查不到时打开在本地用 cv 号拼出的 `https://www.bilibili.com/read/cv<号>`；搜索词链接的关键词是正文里显示的那段文字（按搜索规则规范化，为空或超过长度上限时不生成链接），不取 `pc_url` 里的参数，也不用接口给的标题与图标，在应用内压一层搜索结果页；纯文字里识别出的网址只认 `https`（`http` 仅在指向站内目标时升级），外链须先通过公开 HTTPS 复核才显示为链接；其余外链（含短链解析失败时回退的原短链）打开前都经公开 HTTPS 形状复核；动态卡片与详情的「在浏览器中打开」「拷贝链接」、旧版格式的专栏与没有评论区的动态，地址是在本地只用校验过的动态 ID（纯十进制数字，`DynamicID.webPageURL`）拼出的 `https://t.bilibili.com/<id>`，不取接口给的跳转地址 | 仅用户点击后交给系统 `OpenURLAction`；不预取、不解析 DNS、不附加凭据 |
| 评论与简介短链 | 只认 `https://b23.tv/{1–16 位 ASCII 字母数字}`，请求时去掉 query 与 fragment；其他短链域名按评论外链处理 | 仅用户点击后发一次无凭据 `HEAD`（拒绝 redirect、短超时、不读正文），只读一次 3xx 的绝对或协议相对 `Location`，目标按评论外链同一规则分类；目标仍在 b23.tv（不论形状）、不是跳转或失败时，把原短链交给系统浏览器，不连续跟随；同一窗口同时只解析一个短链或动态链接，新点击、换视频或关窗取消，解析期间用户离开了点击时所在的页面则丢弃结果，关窗时释放 session；不记录短码与目标地址 |

- 弹幕分段与评论页须通过状态、Content-Type 与 2 MiB 上限，再交给解码器；JSON、protobuf、HTML 错误页和
  空响应不能互相降级解析。未知接口状态失败关闭。互动弹幕（`dm/web/view`）走同一套 protobuf 校验，上限 512 KiB；
  其中的 JSON `extra` 逐条限长解析，不合规只跳过这一条。远端图片只读关联视频封面 `arc_pic`：升级为 HTTPS 后须过
  BFS 图床规则（`BiliBFSImageURLPolicy`），不合规时卡片只缺封面；跳转地址 `jump_url` 不读，点击只按校验过的
  BVID 在应用内打开，防止弹幕数据把用户带到任意网址。普通弹幕的 `action` 只认 `airborne:` 后接十进制毫秒、
  对应正文同一整秒的时间戳。点击时复核当前分 P 可播放时长，拒绝超出试看范围的目标，不执行其他远端动作。
- 所有远端图片（含侧栏账号头像）都经图片管线加载，不用 `AsyncImage` 等走系统共享 session、URL cache 或跟随
  redirect 的加载方式。
- 图片管线（`NativeVideoImagePipeline`）：无凭据 session，响应必须 2xx、HTTPS、同主机、`image/*`、
  ≤ 8 MiB（评论图片预览请求原图，按 B 站评论图片上传上限单独放宽到 ≤ 20 MiB）；按用途限制解码尺寸；
  只有有界内存 cache（系统内存压力时清空），没有磁盘 cache。保活的来源网格摘下时替视野内的卡片留住正显示的封面与头像，
  账户变化与关窗时随网格丢弃，系统内存压力时释放，旧账户观看历史、收藏夹的封面不会留到新账户。动图只在帧数与
  每帧像素都在上限内时播放，超出的只显示第一帧。
- 评论图片预览的「保存图片」：先由系统保存面板选位置，再经图片管线同一套请求与响应校验、≤ 20 MiB 上限
  重新请求原图（不缓存），只有 ImageIO 能识别的位图才原样写入所选文件（SVG、HTML 等拒绝）；默认文件名取
  图床文件名并去掉开头的点。

## 5. 本地回环服务

防：本机其他进程或浏览器网页借 loopback 端口读取媒体、发起上游请求或耗尽资源。

- `LoopbackPlaybackServer` 只绑定 `127.0.0.1`，系统分配端口（不复用本地端点），每实例使用随机
  session path。
- 只实现最小 HTTP/1.1：请求目标必须以 `/` 开头（query 不参与路由），方法只允许 `GET`／`HEAD`（其他
  405），`Host` 必须恰好一个且与 `127.0.0.1:<端口>` 精确相等（防 DNS rebinding），请求头 ≤ 16 KiB
  （超出 431）；畸形请求一律 400。
- 连接数、未收齐请求头的连接数与收齐请求头的时限都有上限，名额满时优先关闭最早接受、仍未发完请求头的
  连接，保证进入响应阶段的连接总有余量。每个响应都带 `Connection: close`，一条连接只服务一个请求。
- 内存资源（playlist、字幕等）支持单一 Range，多段或非 `bytes` 单位忽略并返回完整 200；远端媒体路由没有
  可用 Range 时返回 400，起点越界返回 416，都不发起上游请求。DASH 分段只向 SIDX 读取成功的那一个来源
  转发解析后的闭区间 Range。合并读取时分别限制 init 和 SIDX 的大小，验证整个区间的 206、完整文件长度和
  索引后才能复用同一响应的 init。仅精确匹配该档 init 的请求可直接返回这些字节，避免跨来源拼接或错报区间。
  若拆分上游请求，各块须连续、无重叠地覆盖原区间，每块都向同一固定来源
  请求并按 §4 独立校验区间和完整文件长度。progressive 原样转发 AVPlayer 的单一 Range 头（先经解析验证），
  首个通过响应头验证的上游地址（候选或它重定向到的最后一跳）固定给后续 Range。上游请求去除
  `Cookie`／`Authorization`。
- 206 响应头发出后的任何失败只能断开连接，不换来源续传。
- 收齐请求头后继续监听下游：EOF 或连接错误即视为断开，关闭连接并取消上游请求；向下游写入失败同样按取消
  处理，不换备用线路。
- playlist 只在内存；媒体正文逐 chunk 转发并等待下游 send completion 形成背压，下游写入期间上游已到达
  的字节暂存有上限，超出即失败；不整段缓存、不落盘。
- 唯一由 loopback 改写后提供的远端字节是杜比全景声组的 init（`EAC3JointObjectCodingMarker`），防的是改写
  变成任意拼接或注入远端内容的通道：它来自 SIDX 成功的同一来源、经 init 区间上限（§4）与解析校验，只在
  `dec3` 子流描述之后写 2 个固定字节（JOC 扩展标记，替换实测形状里可能有的 1 个 flag 0 字节），并把 `dec3`
  与各级祖先 box 的 32 位长度各加 2 或 1；形状与实测不同、长度会溢出或结果的长度增量与形状不符、不能重新
  解析时不改。改写结果只在内存，随 server 释放；媒体分段仍逐
  chunk 转发，不改写。
- 播放项目替换、停止、关窗或登出时关闭 server，取消连接与上游 Task。
- 诊断不输出 Cookie、token、上游响应 body、host、query 或签名 URL。

## 6. 本地持久化

防：观看内容、账号关联数据与远端响应留在磁盘上。

- UserDefaults 保存非内容偏好：播放音量、静音、首选倍速、「播放结束后」；弹幕速度、透明度、显示区域、密度、是否合并重复弹幕与计数是否按条数着色；
  版本化播放线路 route identifier；“HDR 视频”与“无损音频”开关；浏览态与播放态的侧栏宽度；专栏阅读栏的正文字号（只存一个数，
  越界时按默认）；播放横排的开合（`playbackShelf.visibility`，整个应用共用一个 `expanded` 或 `collapsed`，默认展开，
  不设期限，登出保留）。未知或损坏值回退默认；已移除功能的偏好键
  （响度均一化开关）在读取时删除。
- 本机搜索历史（`SearchHistoryStore`，schema 1）是 UserDefaults 中唯一的内容数据：保存用户提交的
  搜索词原文（点评论里的搜索词进入的那一次不写：那个词不是用户输入的），只做搜索规则的规范化（去首尾空白、≤ 100 字），因此可能包含用户自己输入的 BV 号或链接；
  最近在前、去重，最多 20 条，没有时间期限。它属于本机而不属于账号：BiliKit 不附加账号标识，未登录也
  记录，登出不清理；用户可在搜索页逐条删除或全部清除，清除时移除对应键。schema 不符或类型错写时启动即
  删除这两个键；非法条目不显示，下次写入时被覆盖。
- 设备标识（`UserDefaultsDeviceIdentityStore`，schema 1）保存 spi 下发的 `buvid3`、`buvid4` 与下发时刻，不保存账户信息，
  跨启动复用；超过一年（与浏览器 Cookie 寿命一致）重新取得；登出与凭据失效时删除这些键；schema 不符、缺项或值不合格时
  读取即删除。本地生成的后备值不写入。用途与携带范围见 §3。
- B 站热搜结果，以及稍后再看、收藏夹的条件、选择与侧栏折叠状态，只在窗口内存中，不持久化。
- 不持久化 BVID、CID、AID、播放位置、标题、字幕／弹幕正文、字幕选择、远端 URL、测速样本与结果，
  以及任何响应正文。观看 identity 与位置只存在于当前进程内存；服务端返回的续播位置只作一次性
  内存候选，匿名响应丢弃该字段。
- 没有本地数据库或磁盘缓存；新增持久化必须先定义 schema 版本、容量、期限、登出清理并更新本文。

## 7. 应用更新

防：被替换或降级的更新包、更新链路上泄露账号信息、签名私钥外泄。

- Sparkle 只链接 App target，由唯一 `AppUpdater` 持有；它不引用 `BiliAuth`、账户 coordinator、授权器
  或播放器，更新失败不进入认证或播放清理链路。
- 只有正式渠道构建带 `SUFeedURL`；开发渠道（本机 Debug／Release、Gate、CI，见 ARCHITECTURE「平台与命名」）
  的 feed 为空，按未配置不启动 Sparkle。`AppUpdater` 仅在配置完整时启动：`BiliKitUpdaterEnabled`、HTTPS `/appcast.xml`（无 query、userinfo、
  非标准端口）、32 字节 `SUPublicEDKey`、`SURequireSignedFeed`、`SUVerifyUpdateBeforeExtraction`、
  `SUSignedFeedFailureExpirationInterval = 0`、启用 Installer XPC、禁用 Downloader XPC、显式关闭
  `SUEnableSystemProfiling`（缺失同样视为不完整）。
- entitlement 只为 Sparkle 增加 `$(PRODUCT_BUNDLE_IDENTIFIER)-spks`／`-spki` mach lookup，不加 runtime
  exception。唯一的文件权限是 `com.apple.security.files.user-selected.read-write`，只供评论图片预览的
  「保存图片」经系统保存面板写入用户所选位置。
- 自动下载与安装默认关闭。不添加账号标识、查询参数或自定义请求头。
- Cloudflare 只托管已签名 `appcast.xml` 与 `_headers`；DMG 只来自固定仓库的 GitHub Release
  `/releases/download/<tag>/<file>.dmg`，拒绝草稿、latest 与 query。build 号正整数递增，资产不覆盖，
  坏版本用更高 build 前向修复。
- CI 的编译缓存可供外部 PR 读取，只存构建目录、公开依赖和输入文件摘要与时间，不上传 HOME、凭据或测试结果。
  PR 只读，main push 和定时任务仅从冷构建写入，手动运行与本地发布流程不使用缓存，防止 PR 产物进入发布链路。
- EdDSA 与 Developer ID 私钥只在发布机 Keychain 与加密备份，不进仓库、CI、Cloudflare、参数或日志。

## 8. 日志、fixture、截图

防：凭据与观看内容经日志、测试数据或截图离开本机或进入仓库。

- 产品代码不输出网络日志；错误只含阶段与分类。新增任何日志或诊断前必须先加脱敏并更新本文。日志与诊断不记录内容身份组合、标题、位置、
  Referer、query/body、Cookie、CSRF、账号标识、完整 URL 或响应正文。
- 现有的产品日志只有一处：弹幕时钟的平台前提不成立时，Release 构建记一条固定的英文分类字符串
  （`DanmakuClock` 类别，public），不带任何时间值、位置或参数。
- 内容类失败文案在「请求受到限制」时附带受限信号的固定短码（`RequestRestriction.code`：`HTTP 403`／`HTTP 412`、
  `-352`／`-403`／`-412`、`v_voucher`、`non-JSON`、`non-protobuf`），让用户报告时能区分 IP 拦截、指纹校验、挑战与
  拦截页。短码只来自这张固定表，不含服务端 message、URL、请求参数或响应正文，也不写进任何日志。
- 「无法准备播放」附带播放诊断短码（`PlaybackFailureDiagnostic.code`），让报告能区分失败阶段、上游节点类别与原因：
  阶段（`INDEX` 媒体索引读取、`BRIDGE` 本地转换、`PLAYER` 系统播放器、`OTHER`），每个失败候选或上游媒体请求记成
  「节点类别:原因」，节点类别按 host 与调度参数归入 `AKAM`／`UPOS`／`EDGE`／`DISP`（MCDN 调度地址）／`PCDN`／`PTF`（proxy-tf 代理）／`CDN`
  而不带 host 本身，原因是 HTTP 状态码、固定的网络错误名或 URL 错误码；被拒绝的重定向在状态码后记目标的类别
  （同一套节点类别，加上 `IP` literal 与非 HTTPS 的 `NOTLS`）和非 443 的端口号，例如 `UPOS:HTTP302>IP`，
  跟随之后的失败再接在目标后面，例如 `DISP:HTTP302>PCDN:4483>TIMEOUT`（4483 节点经 proxy-tf 跟随）；系统播放器错误记成「固定域缩写:整数码」。短码只由这些枚举与整数组成，不含 URL、
  host、路径、query、系统错误文本或内容身份，只出现在失败文案里，不写进日志。Loopback server 只在本次会话内存里保留
  最近几条上游失败的类别，随会话停止释放。
- fixture 只用手写假值与 `example.invalid`（媒体地址用虚构的 `*.fixture.bilivideo.com`，第三方 CDN 用 `.example` 主机），不录制现场响应；`Scripts/check-secrets.sh` 在 static Gate
  中扫描已知秘密模式。
- 现场探针只输出字段名、类型、长度、计数、状态与分类。
- 含标题、账号、二维码、字幕或弹幕正文的真实截图不进仓库。

## 9. 剩余风险

- TV 扫码与各 Web 接口未公开，可能无通知漂移；漂移应表现为失败关闭，而不是降级。
- TV 扫码与 App 端推荐的 APP 签名用的是从官方客户端提取、公开流传的 TV appkey／appsec；B 站轮换或停用它时扫码登录与
  首页推荐一起失效，只能换 key 并发版。
- Keychain 不能抵御已控制当前用户会话、可调试进程或可读屏幕的攻击者。
- 签名私钥丢失时，拒绝降级策略可能要求用户手动安装新版。
- 媒体跟随重定向或使用 443 上的 P2P 节点候选时，字节来自 B 站调度的第三方节点或 CDN，用户 IP 也暴露给它们的运营方；
  媒体地址不限域名，接口与 CDN 可以把媒体请求引到任何公共 HTTPS 主机（重定向最多 4 跳、不带凭据），域名在诊断里只
  显示为类别；底线不解析 DNS，公共域名解析到内网时同样会被连接。内容只经 206、区间与长度校验，不核对与源站一致。B 站官方客户端同样从这些节点取流。
- 固定来源之后不换来源续传：跟随到的第三方节点在播放中失效时，item 失败后重取 playurl、重建 item 重新选来源，但
  地址未过期的失败每次加载只自动重建一次（地址接近 `deadline` 时的换源不受这一次限制），之后再失败需要用户重试；新 playurl 可能再次选中同一个
  节点，客户端不记录失效节点。
- 经 proxy-tf 代理的节点地址（含签名）作为参数交给 B 站的代理，由代理去第三方节点取字节：客户端不连节点、不向它
  暴露 IP，内容同样只经 206、区间与长度校验。实测它对普通镜像地址同样按 Range 转发，从海外访问比直连镜像慢一个数量级。
- 图片管线不核对图片内容是否完整：服务端正常结束响应但内容被截断的 JPEG／PNG（无论是否声明长度）会被
  ImageIO 容错解码为缺了一部分的图，照常显示并进内存缓存；传输中断由 URLSession 报错，不会进入解码。
- 收藏夹列表在 Cookie 失效时不报 -101，而是退化为访客视角（`data` 为 null 或只剩公开夹）。自己视角下没有默认
  收藏夹才按凭据失效复核；默认收藏夹公开时访客视角仍返回它，列表只是悄悄少了私密收藏夹，直到其他账户读取
  返回 -101 才会复核。
