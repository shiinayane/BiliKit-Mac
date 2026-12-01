import BiliApplication
import BiliModels
import BiliNetworking
import Foundation

/// 只授权用户发起的网页端账户写入（稍后再看的加入与移除、收藏到收藏夹与从收藏夹移除、关注、特别关注与设置分组、弹幕、评论
/// 赞踩、动态点赞；视频的点赞、投币与三连走 App 端，见 `BiliAppWriteRequestAuthorizer`），
/// 并在 `BiliAuth` 内绑定账户、注入最小 Cookie 与 CSRF。
///
/// 每个请求必须精确命中：`https://api.bilibili.com`（端口缺省或 443）、POST、无 query／userinfo／fragment、path 同时在
/// Composition 声明的 allowlist 与本类型封闭的 schema 表里；header 集合固定为 `Accept`、`Content-Type`、`Origin`、
/// `Referer`、`User-Agent`，取值逐项相等，`Content-Type`、`Origin` 与 Referer 是该 path 规定的固定值；正文不超过
/// `maximumBodySize`，按 schema 的正文格式（`BodyFormat`）解出字段，字段名恰为 schema 的必需字段加可选字段的子集，取值形状
/// 逐项校验，再查字段之间的约束。调用方自带 `csrf`、Cookie 等凭据类字段或 header 的请求都不在 schema 内，一律拒绝。任一校验
/// 不通过都按 `requestNotAllowed`（客户端编程错误）拒绝，不尝试修正请求。
///
/// 每次授权都重新读 Keychain、不缓存：凭据的 `DedeUserID` 必须等于调用方给出的预期账户（`boundTo`），不符时按凭据失效
/// （`accountMismatch`）拒绝但不删除凭据，因为那多半是本窗口的账户范围过期、Keychain 里已是另一窗口登录的新账户。
/// Cookie 只放该 path 白名单里的项（目前只有 `SESSDATA`）；`bili_jct` 在表单 path 上作为 `csrf` 拼在正文末尾，在 JSON
/// path 上作为唯一的 query `csrf` 由这里加上（请求本身仍不得带 query）。与观看进度的
/// `BiliPlaybackHeartbeatRequestAuthorizer` 相互独立，新增写操作在 schema 表里逐条登记，不泛化（见 SECURITY-MODEL §3）。
public struct BiliAccountWriteRequestAuthorizer: HTTPSubjectBoundRequestAuthorizing, Sendable {
    /// 一个写 path 的封闭 schema：必需与可选字段及其取值形状、字段之间的约束、固定 Referer、要发送的 Cookie、正文格式与
    /// 固定 Origin。
    struct Schema: Sendable {
        let requiredFields: [String: FieldShape]
        let optionalFields: [String: FieldShape]
        var crossFieldRules: [CrossFieldRule] = []
        let referer: String
        /// 按 path 列出的凭据 Cookie 白名单。
        let cookieNames: [WebCredentialCookieName]
        var body: BodyFormat = .form
        var origin: String = BiliAccountWriteRequestAuthorizer.origin
    }

    /// 正文格式与 csrf 的注入位置。
    enum BodyFormat: Sendable, Equatable {
        /// urlencoded 表单；csrf 以 `&csrf=` 拼在正文末尾。
        case form
        /// 扁平 JSON 对象：`integerFields` 里的字段必须是 JSON 整数，其余必须是 JSON 字符串，正文必须与
        /// `HTTPJSONBody.data` 对解出的字段重新编码的结果逐字节相同（挡住重复键、多余空白与类型冒充）；csrf 作为唯一的
        /// query 加在 URL 上，正文不动。
        case json(integerFields: Set<String>)

        var contentType: String {
            switch self {
            case .form: "application/x-www-form-urlencoded"
            case .json: "application/json"
            }
        }
    }

    /// 字段之间的约束，在逐字段的形状都通过之后检查。
    enum CrossFieldRule: Sendable {
        /// 两个夹 id 列表（`positiveIntegerList`）至少一个非空，且没有共同的 id：一次改动必须真有改动，同一个夹不能
        /// 既加入又移出（服务端先做哪一侧不可知）。
        case disjointNonEmptyLists(String, String)
        /// 两个字段同时出现或同时缺省（回复评论的 `root` 与 `parent`）：只带一个时服务端如何解释不可知。
        case bothOrNeither(String, String)
        /// @ 提及表（`at_name_to_mid`）里的每个昵称都以「@昵称」出现在正文字段里：请求不能关联正文里没有的用户。
        case mentionsAppearIn(String, message: String)

        func accepts(_ fields: [String: String]) -> Bool {
            switch self {
            case .mentionsAppearIn(let mentionsField, let messageField):
                guard let raw = fields[mentionsField] else { return true }
                guard let message = fields[messageField],
                    let mentions = FieldShape.decodedMentions(raw)
                else { return false }
                return CommentPostMentions.isValid(mentions, in: message)
            case .bothOrNeither(let first, let second):
                return (fields[first] == nil) == (fields[second] == nil)
            case .disjointNonEmptyLists(let first, let second):
                let firstIDs = Set(
                    (fields[first] ?? "").split(separator: ",", omittingEmptySubsequences: true)
                )
                let secondIDs = Set(
                    (fields[second] ?? "").split(separator: ",", omittingEmptySubsequences: true)
                )
                return !(firstIDs.isEmpty && secondIDs.isEmpty)
                    && firstIDs.isDisjoint(with: secondIDs)
            }
        }
    }

    /// 字段取值的形状；App 端写入的 `BiliAppWriteRequestAuthorizer` 校验 query 时也用它。
    enum FieldShape: Sendable {
        /// 评论写入的评论区 `type`：只收 `CommentSubjectIdentity.writableTypes`（赞、踩与发评论共用），防止把写入引到没有
        /// 实测过的评论区（见 SECURITY-MODEL §3）。
        static let commentSubjectType = FieldShape.oneOf(
            Set(CommentSubjectIdentity.writableTypes.map(String.init))
        )

        /// 正整数（稿件 aid、收藏夹 id 等），只由 ASCII 数字组成、没有前导零：同一个数只有一种写法，去重与比较按字面进行。
        case positiveInteger
        /// 固定取值（`type=2`、`platform=web`）。
        case literal(String)
        /// 几个固定取值之一（`like=1|2`、`multiply=1|2`、`select_like=0|1`）。
        case oneOf(Set<String>)
        /// 逗号分隔、互不重复的正整数，可以为空串（`fav/resource/deal` 没有要加入或移出的夹时那一侧传空串）；最多
        /// `maximumListCount` 个。
        case positiveIntegerList
        /// 单个视频条目 `<aid>:2`：不收逗号分隔的多个条目，也不收视频以外的类型。
        case singleVideoResource
        /// 非负整数（弹幕的播放进度毫秒数，可以是 0），同样没有前导零。
        case nonNegativeInteger
        /// 合法 BVID。
        case bvid
        /// 弹幕正文：必须已经是 `DanmakuPostText.normalized` 规整过的样子（非空、单行、不超过上限）。
        case danmakuText
        /// 评论正文：必须已经是 `CommentPostText.normalized` 规整过的样子（非空、不超过上限，可以多行）。
        case commentText
        /// @ 提及表：JSON 对象，昵称到正整数 mid，条数不超过 `CommentPostMentions.maximumCount`；与正文的对应由
        /// `CrossFieldRule.mentionsAppearIn` 检查。
        case mentionMap
        /// 动态 ID：1–20 位 ASCII 数字、不全是 0（`DynamicID` 的同一判定）。
        case dynamicID
        /// 一个人要在的全部关注分组（`tags/addUsers` 的 `tagids`）：单独的 `0`（默认分组），或逗号分隔、互不重复的 `-10`
        /// （特别关注）与正整数，最多 `maximumListCount` 个。
        ///
        /// 这个接口按完整集合覆盖（特别关注也在其中），空串与 `0` 混在其他 id 里时服务端怎样解释不可知，一律拒绝。
        case followGroupIDs

        /// 一次收藏改动最多涉及的收藏夹数：远多于一个账户实际拥有的夹数，超出说明请求构造有误。
        static let maximumListCount = 100

        func accepts(_ value: String) -> Bool {
            switch self {
            case .positiveInteger:
                Self.isPositiveInteger(value)
            case .literal(let expected):
                value == expected
            case .oneOf(let allowed):
                allowed.contains(value)
            case .positiveIntegerList:
                Self.isPositiveIntegerList(value)
            case .singleVideoResource:
                Self.isSingleVideoResource(value)
            case .nonNegativeInteger:
                value == "0" || Self.isPositiveInteger(value)
            case .bvid:
                BVID.isValid(value)
            case .dynamicID:
                DynamicID.isDecimalIdentifier(value)
            case .danmakuText:
                DanmakuPostText.normalized(value) == value
            case .commentText:
                CommentPostText.normalized(value) == value
            case .followGroupIDs:
                Self.isFollowGroupIDs(value)
            case .mentionMap:
                Self.decodedMentions(value).map {
                    !$0.isEmpty && $0.count <= CommentPostMentions.maximumCount
                } ?? false
            }
        }

        /// 把 `at_name_to_mid` 解成昵称到 mid 的表；不是 JSON 对象、值不是正整数时为 nil。
        static func decodedMentions(_ value: String) -> [String: Int64]? {
            guard let object = try? JSONSerialization.jsonObject(with: Data(value.utf8)),
                let dictionary = object as? [String: Any]
            else { return nil }
            var mentions: [String: Int64] = [:]
            for (name, mid) in dictionary {
                guard let number = mid as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                    let value = Int64(exactly: number.doubleValue), value > 0
                else { return nil }
                mentions[name] = value
            }
            return mentions
        }

        private static func isPositiveInteger<S: StringProtocol>(_ value: S) -> Bool {
            value.first != "0"
                && value.allSatisfy { $0.isASCII && $0.isNumber }
                && WriteRequestAuthorizationSupport.positiveInteger(String(value))
        }

        private static func isPositiveIntegerList(_ value: String) -> Bool {
            guard !value.isEmpty else { return true }
            let items = value.split(separator: ",", omittingEmptySubsequences: false)
            return items.count <= maximumListCount
                && Set(items).count == items.count
                && items.allSatisfy { isPositiveInteger($0) }
        }

        private static func isFollowGroupIDs(_ value: String) -> Bool {
            guard value != "0" else { return true }
            let items = value.split(separator: ",", omittingEmptySubsequences: false)
            return !value.isEmpty && items.count <= maximumListCount
                && Set(items).count == items.count
                && items.allSatisfy { $0 == "-10" || isPositiveInteger($0) }
        }

        private static func isSingleVideoResource(_ value: String) -> Bool {
            let parts = value.split(separator: ":", omittingEmptySubsequences: false)
            return parts.count == 2 && isPositiveInteger(parts[0]) && parts[1] == "2"
        }
    }

    /// 全部可授权的写 path 与它们的 schema；path 字面量与 BiliAPI 的 `BiliAccountWritePath` 相同（BiliAuth 不能依赖
    /// BiliAPI，Composition 的测试核对两边一致）。
    ///
    /// 稍后再看移除用单条接口 `toview/del`（urlencoded、不签 WBI）：它有接口文档、多个第三方客户端在用，表单只有
    /// aid 与 csrf。它的 `aid` 在文档里是可选的，带 `viewed=true` 时会删除全部已看完的视频；这里强制要求 `aid` 且不收
    /// `viewed`，挡住的正是“一次清空”，不能把 `aid` 改成可选或放进 `viewed`。
    ///
    /// 实机失效时的后备：
    /// 1. urlencoded、不签 WBI 的 `toview/v2/dels`：加一行 schema，必需字段 `resources`，取值形状 `.positiveInteger`
    ///    （只收单个 aid，不收逗号分隔的批量），Referer 与 Cookie 同 `toview/del`。
    /// 2. 网页实际的 WBI 签名 + multipart：本类型的正文格式（`BodyFormat`）只有 urlencoded 与扁平 JSON，请求本身不得带 query，
    ///    写管线也不经 `signedRequest`。换用它要给 `BodyFormat` 加 multipart，封闭校验 boundary 与各 part，把 csrf 注入为单独
    ///    的 part，并像 heartbeat 授权器那样校验签名 query（`w_rid`／`wts` 的形状），写管线另要取 WBI key 签名；不能放宽成
    ///    接受任意正文或 query。
    ///
    /// 收藏只登记两条：`fav/resource/deal` 一次改一个视频在若干收藏夹里的归属（`rid` 单个、`type` 固定为视频），
    /// `fav/resource/batch-del` 从一个收藏夹移除一个视频条目（`resources` 只收单个 `<aid>:2`，挡住一次移除多条）。
    /// 网页附带的 `spmid`、`statistics` 等统计字段不发送，schema 也不接受。
    ///
    /// 关注只登记 `relation/modify` 的关注与取消：`fid` 单个 UP 主，`act` 只能是 1（关注）或 2（取消），`re_src` 固定为
    /// 11。同一接口的其他 `act`（悄悄关注、拉黑、移除粉丝等）改动的是另一种关系，一律拒绝；网页附带的 `gaia_source`、
    /// `spmid`、`extend_content` 不发送，schema 也不接受。
    ///
    /// 特别关注与设置分组只登记三条，都只收单个人：`tag/special/add`／`del` 的 `fid`，`tags/addUsers` 的 `fids`（接口
    /// 接受逗号分隔的多个人，这里只收一个）与 `tagids`（`FieldShape.followGroupIDs`）。`tags/addUsers` 按完整集合覆盖这个人
    /// 的分组，所以 `tagids` 不能为空，回到默认分组只能是单独的 `0`。
    ///
    /// 动态点赞只登记网页新版的 `dyn/thumb`：JSON 正文，`dyn_id_str` 是字符串的动态 ID，`up` 只能是整数 1（赞）或 2（取消），
    /// 不收 0（切换：结果取决于服务端此刻的状态，不能由界面决定）；Origin 与 Referer 是动态页 `t.bilibili.com`，与实测时的
    /// 请求一致。网页附带的 `spmid`、`from_spmid` 不发送，schema 也不接受。
    ///
    /// 专栏阅读记录只登记 `history/report` 的专栏一类：`aid` 是单个 cv 号，`type` 固定为 5。同一接口的视频上报（其他
    /// `type`，带 `cid` 与进度）改动的是视频的观看进度，一律拒绝。
    ///
    /// 弹幕只登记 `dm/post` 的普通视频弹幕：`type` 固定为视频、`pool` 固定为普通池，`mode` 只收滚动、底部与顶部，
    /// 颜色与字号只收 `DanmakuPostStyle` 的候选（与输入胶囊的选项同一来源）；正文按 `DanmakuPostText` 的同一规则
    /// 校验，挡住多行与超长。高级、代码与 BAS 弹幕（其他 `mode` 与 `pool`）一律拒绝；网页附带的 `checkbox_type`、
    /// `colorful` 不发送，schema 也不接受。
    static let schemas: [String: Schema] = [
        "/x/v2/history/toview/add": Schema(
            requiredFields: ["aid": .positiveInteger],
            optionalFields: [:],
            referer: "https://www.bilibili.com/",
            cookieNames: [.session]
        ),
        "/x/v2/history/toview/del": Schema(
            requiredFields: ["aid": .positiveInteger],
            optionalFields: [:],
            referer: "https://www.bilibili.com/watchlater/",
            cookieNames: [.session]
        ),
        "/x/v3/fav/resource/deal": Schema(
            requiredFields: [
                "rid": .positiveInteger,
                "type": .literal("2"),
                "add_media_ids": .positiveIntegerList,
                "del_media_ids": .positiveIntegerList,
                "platform": .literal("web")
            ],
            optionalFields: [:],
            crossFieldRules: [.disjointNonEmptyLists("add_media_ids", "del_media_ids")],
            referer: "https://www.bilibili.com/",
            cookieNames: [.session]
        ),
        "/x/relation/modify": Schema(
            requiredFields: [
                "fid": .positiveInteger,
                "act": .oneOf(["1", "2"]),
                "re_src": .literal("11")
            ],
            optionalFields: [:],
            referer: "https://www.bilibili.com/",
            cookieNames: [.session]
        ),
        "/x/relation/tag/special/add": followSpecialSchema,
        "/x/relation/tag/special/del": followSpecialSchema,
        "/x/relation/tags/addUsers": Schema(
            requiredFields: ["fids": .positiveInteger, "tagids": .followGroupIDs],
            optionalFields: [:],
            referer: "https://www.bilibili.com/",
            cookieNames: [.session]
        ),
        "/x/v2/history/report": Schema(
            requiredFields: ["aid": .positiveInteger, "type": .literal("5")],
            optionalFields: [:],
            referer: "https://www.bilibili.com/",
            cookieNames: [.session]
        ),
        "/x/v2/dm/post": Schema(
            requiredFields: [
                "type": .literal("1"),
                "oid": .positiveInteger,
                "msg": .danmakuText,
                "bvid": .bvid,
                "progress": .nonNegativeInteger,
                "color": .oneOf(Set(DanmakuPostStyle.colors.map { String($0) })),
                "fontsize": .oneOf(Set(DanmakuPostStyle.fontSizes.map { String(Int($0)) })),
                "pool": .literal("0"),
                "mode": .oneOf(["1", "4", "5"]),
                "rnd": .positiveInteger
            ],
            optionalFields: [:],
            referer: "https://www.bilibili.com/",
            cookieNames: [.session]
        ),
        "/x/dynamic/feed/dyn/thumb": Schema(
            requiredFields: ["dyn_id_str": .dynamicID, "up": .oneOf(["1", "2"])],
            optionalFields: [:],
            referer: "https://t.bilibili.com/",
            cookieNames: [.session],
            body: .json(integerFields: ["up"]),
            origin: "https://t.bilibili.com"
        ),
        "/x/v2/reply/action": commentReactionSchema,
        "/x/v2/reply/hate": commentReactionSchema,
        "/x/v3/fav/resource/batch-del": Schema(
            requiredFields: [
                "resources": .singleVideoResource,
                "media_id": .positiveInteger,
                "platform": .literal("web")
            ],
            optionalFields: [:],
            referer: "https://www.bilibili.com/",
            cookieNames: [.session]
        )
    ]

    /// 加入与移出特别关注共用的 schema：单个人 `fid`，与关注同一个 Referer 与 Cookie。
    private static let followSpecialSchema = Schema(
        requiredFields: ["fid": .positiveInteger],
        optionalFields: [:],
        referer: "https://www.bilibili.com/",
        cookieNames: [.session]
    )

    /// 评论点赞与点踩共用的 schema：可写评论区里的单条评论，`action` 只能是 1（打开）或 0（取消）。
    private static let commentReactionSchema = Schema(
        requiredFields: [
            "type": .commentSubjectType,
            "oid": .positiveInteger,
            "rpid": .positiveInteger,
            "action": .oneOf(["0", "1"])
        ],
        optionalFields: [:],
        referer: "https://www.bilibili.com/",
        cookieNames: [.session]
    )

    /// 写请求缺省的 `Origin`：浏览器跨域 POST 会带它，B 站据此与 Referer 一起判断来源；schema 可以给出别的固定值。
    static let origin = "https://www.bilibili.com"
    /// 表单正文上限：最长的收藏改动带两列各至多 `FieldShape.maximumListCount` 个夹 id（写管线不编码逗号，按 19 位 id
    /// 计约 4 KB），仍在 4 KiB 以内；超出说明请求构造有误，直接拒绝。
    private static let maximumBodySize = 4_096
    private typealias Support = WriteRequestAuthorizationSupport

    private let store: any AccountCredentialStoring
    private let allowedPaths: Set<String>

    /// `allowedPaths` 由 Composition 声明（窗口主 API 的写 allowlist），只有同时在 schema 表里的 path 可授权。
    public init(allowedPaths: Set<String>) {
        store = KeychainAccountCredentialStore()
        self.allowedPaths = allowedPaths
    }

    /// Keychain 边界；`init(allowedPaths:)` 由此接入 Keychain store。
    init(store: any AccountCredentialStoring, allowedPaths: Set<String>) {
        self.store = store
        self.allowedPaths = allowedPaths
    }

    /// `subject` 是窗口账户的 mid（十进制正整数）；返回附带短生命周期 Cookie 与 csrf 的新请求，原请求不被修改或缓存。
    public func authorize(
        _ request: HTTPRequest,
        boundTo subject: String
    ) async throws -> HTTPRequest {
        guard Support.positiveInteger(subject), subject.allSatisfy({ $0.isASCII && $0.isNumber }),
            let schema = schema(for: request),
            let body = request.body,
            body.count <= Self.maximumBodySize,
            let bodyString = String(data: body, encoding: .utf8),
            Self.matches(body: body, bodyString, schema: schema),
            Self.hasExactHeaders(request.headers, schema: schema)
        else {
            throw BiliRequestAuthorizationError.requestNotAllowed
        }

        let credential = try store.loadCredential(isConfirmedSignedOut: { false })
        // 账户绑定：窗口以为的账户与 Keychain 里的凭据不是同一个时不发出写请求，见 SECURITY-MODEL §3。
        guard credential.value(for: .userID) == subject else {
            throw BiliRequestAuthorizationError.accountMismatch
        }
        let cookies = schema.cookieNames.map { name in
            credential.value(for: name).map { "\(name.rawValue)=\($0)" }
        }
        guard let csrf = credential.value(for: .csrf),
            let encodedCSRF = Support.encodedCSRFField(csrf),
            cookies.allSatisfy({ $0 != nil })
        else {
            throw BiliRequestAuthorizationError.invalidCredential
        }

        var headers = request.headers
        headers["Cookie"] = cookies.compactMap(\.self).joined(separator: "; ")
        switch schema.body {
        case .form:
            return HTTPRequest(
                url: request.url,
                method: request.method,
                headers: headers,
                body: Data("\(bodyString)&\(encodedCSRF)".utf8)
            )
        case .json:
            // 请求本身已校验为没有 query，csrf 是加上去的唯一一项。
            guard var components = URLComponents(url: request.url, resolvingAgainstBaseURL: false)
            else { throw BiliRequestAuthorizationError.requestNotAllowed }
            components.percentEncodedQuery = encodedCSRF
            guard let url = components.url else {
                throw BiliRequestAuthorizationError.requestNotAllowed
            }
            return HTTPRequest(url: url, method: request.method, headers: headers, body: body)
        }
    }

    /// 目标精确、方法为 POST 且 path 同时在 allowlist 与 schema 表里时返回该 path 的 schema。
    private func schema(for request: HTTPRequest) -> Schema? {
        guard
            let components = URLComponents(url: request.url, resolvingAgainstBaseURL: false),
            components.scheme?.lowercased() == "https",
            components.host?.lowercased() == "api.bilibili.com",
            components.port == nil || components.port == 443,
            components.user == nil,
            components.password == nil,
            components.percentEncodedPath == components.path,
            components.percentEncodedQuery == nil,
            components.fragment == nil,
            request.method == .post,
            allowedPaths.contains(components.path)
        else { return nil }
        return Self.schemas[components.path]
    }

    private static func matches(body: Data, _ bodyString: String, schema: Schema) -> Bool {
        let decoded: [String: String]?
        switch schema.body {
        case .form:
            decoded = Support.decodedUniqueFields(bodyString)
        case .json(let integerFields):
            decoded = canonicalJSONFields(body, integerFields: integerFields)
        }
        guard let fields = decoded else { return false }
        let names = Set(fields.keys)
        let required = Set(schema.requiredFields.keys)
        guard names.isSuperset(of: required),
            names.isSubset(of: required.union(schema.optionalFields.keys))
        else { return false }
        return fields.allSatisfy { name, value in
            (schema.requiredFields[name] ?? schema.optionalFields[name])?.accepts(value) ?? false
        } && schema.crossFieldRules.allSatisfy { $0.accepts(fields) }
    }

    /// JSON 正文解成字段：顶层是对象，整数字段是 JSON 整数（不收布尔与小数）、其余是字符串，且与按这些字段重新编码的正文
    /// 逐字节相同；否则为 nil。
    private static func canonicalJSONFields(
        _ body: Data,
        integerFields: Set<String>
    ) -> [String: String]? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return nil
        }
        var values: [String: HTTPJSONBody.Value] = [:]
        for (name, value) in object {
            if integerFields.contains(name) {
                guard let number = value as? NSNumber,
                    CFGetTypeID(number) != CFBooleanGetTypeID(),
                    let integer = Int64(exactly: number.doubleValue),
                    !CFNumberIsFloatType(number)
                else { return nil }
                values[name] = .integer(integer)
            } else {
                guard let string = value as? String else { return nil }
                values[name] = .string(string)
            }
        }
        guard (try? HTTPJSONBody.data(values)) == body else { return nil }
        return values.mapValues { value in
            switch value {
            case .string(let string): string
            case .integer(let integer): String(integer)
            }
        }
    }

    private static func hasExactHeaders(_ headers: [String: String], schema: Schema) -> Bool {
        let normalized = Dictionary(grouping: headers, by: { $0.key.lowercased() })
        let expected: [String: String] = [
            "accept": "application/json",
            "content-type": schema.body.contentType,
            "origin": schema.origin,
            "referer": schema.referer,
            "user-agent": HTTPUserAgent.browserCompatible
        ]
        guard Set(normalized.keys) == Set(expected.keys) else { return false }
        return expected.allSatisfy { name, value in
            normalized[name]?.count == 1 && normalized[name]?.first?.value == value
        }
    }
}
