/// 播放准备或播放中失败时的诊断，由播放器 adapter 分类后经 `PlaybackPreparationError` 与 `PlaybackFailureEvent`
/// 交给播放页显示。
///
/// 只由固定枚举与整数码组成，构造方无法放进 URL、host、路径、query、系统错误文本或内容身份；`code` 不本地化，
/// 让用户截图能区分失败阶段、上游节点类别与原因。见 SECURITY-MODEL §8。
public struct PlaybackFailureDiagnostic: Sendable, Equatable {
    /// 失败发生的阶段。
    public enum Stage: String, Sendable {
        /// 起播前读取 SIDX 或初始化分段，全部候选都失败。
        case index = "INDEX"
        /// 本地转换：清单不一致、缺少完整长度、来源不在 allowlist、本地 server 启动失败等。
        case bridge = "BRIDGE"
        /// 系统播放器拒绝或中断了 item。
        case player = "PLAYER"
        case other = "OTHER"
    }

    /// 上游节点类别；只用于诊断，地址是否允许另由来源策略判定（SECURITY-MODEL §4）。
    public enum SourceKind: String, Sendable {
        case akamai = "AKAM"
        /// `upos-*` 源站镜像。
        case upos = "UPOS"
        /// 其余 bilivideo 边缘节点。
        case edge = "EDGE"
        /// `upos-*-302*` 主机或带 `os=mcdn` 的调度地址：本身不出字节，302 到 P2P 节点。
        case dispatch = "DISP"
        /// `*.mcdn.bilivideo.cn`／`.com` 与 `szbdyd.com` 这类 P2P 节点。
        case pcdn = "PCDN"
        /// 经 B 站 proxy-tf 代理取 P2P 节点字节的地址。
        case mcdnProxy = "PTF"
        case other = "CDN"
    }

    /// 重定向目标的类别与非默认端口；目标未经来源策略复核，所以另有 IP literal 与非 HTTPS 两类。
    public struct RedirectTarget: Sendable, Equatable {
        public enum Host: Sendable, Equatable {
            case source(SourceKind)
            case ipLiteral
            /// scheme 不是 HTTPS。
            case insecure
        }

        public let host: Host
        /// 缺省或 443 时为 nil。
        public let port: Int?

        public init(host: Host, port: Int?) {
            self.host = host
            self.port = port == 443 ? nil : port
        }

        var code: String {
            let host =
                switch host {
                case .source(let kind): kind.rawValue
                case .ipLiteral: "IP"
                case .insecure: "NOTLS"
                }
            return port.map { "\(host):\($0)" } ?? host
        }
    }

    /// 一次上游请求失败的原因。
    public enum NetworkCause: Sendable, Equatable {
        case httpStatus(Int)
        /// 上游回了 3xx 并给出可解析的 `Location`，但没有跟随：目标不过媒体来源策略、超过跳数上限，或这次请求
        /// 的来源已经固定。
        case redirected(Int, to: RedirectTarget)
        /// 跟随了这次重定向，下一跳以 `then` 失败。
        indirect case followed(Int, to: RedirectTarget, then: NetworkCause)
        case timedOut
        case dnsFailed
        case cannotConnect
        case connectionLost
        case offline
        case secureConnectionFailed
        /// 上游迟迟不回响应头，系统播放器先放弃了这次请求。
        case stalled
        /// 不在上面几类里的 `NSURLErrorDomain` 错误码。
        case urlError(Int)
        /// 拿不到错误码的传输失败。
        case transport
        /// 状态码正确，但 `Content-Range`、长度、类型或正文与请求不符。
        case invalidResponse
        case disallowedURL

        var code: String {
            switch self {
            case .httpStatus(let status): "HTTP\(status)"
            case .redirected(let status, let target): "HTTP\(status)>\(target.code)"
            case .followed(let status, let target, let then):
                "HTTP\(status)>\(target.code)>\(then.code)"
            case .timedOut: "TIMEOUT"
            case .dnsFailed: "DNS"
            case .cannotConnect: "CONNECT"
            case .connectionLost: "LOST"
            case .offline: "OFFLINE"
            case .secureConnectionFailed: "TLS"
            case .stalled: "STALL"
            case .urlError(let code): "URL\(code)"
            case .transport: "NET"
            case .invalidResponse: "RESPONSE"
            case .disallowedURL: "DISALLOWED"
            }
        }
    }

    /// 系统错误域的固定缩写；表外的域一律记为 `ERR`，不带域名文本。
    public enum ErrorDomain: String, Sendable {
        case avFoundation = "AVF"
        case coreMedia = "CM"
        case url = "URL"
        case posix = "POSIX"
        case osStatus = "OS"
        case other = "ERR"
    }

    /// 本地转换失败的固定原因。
    public enum BridgeCause: String, Sendable {
        case missingMediaLength = "NOLEN"
        case invalidSegmentIndex = "SIDX"
        case invalidInitialization = "INIT"
        case disallowedSource = "DISALLOWED"
        case invalidTracks = "TRACKS"
        case playlist = "PLAYLIST"
        case subtitle = "SUBTITLE"
        case loopback = "LOOPBACK"
    }

    /// 诊断里的一项，按发生顺序排列。
    public enum Detail: Sendable, Equatable {
        /// 主视频阶梯在就绪前失败、已换回退阶梯重建；其后的明细属于回退那一次。
        case fallbackLadder
        /// 一个候选或一次上游媒体请求的失败。
        case source(SourceKind, NetworkCause)
        /// 系统播放器给出的错误，或其底层错误与错误日志里的一项。
        case system(ErrorDomain, code: Int)
        case bridge(BridgeCause)

        var code: String {
            switch self {
            case .source(let kind, let cause): "\(kind.rawValue):\(cause.code)"
            case .system(let domain, let code): "\(domain.rawValue):\(code)"
            case .bridge(let cause): cause.rawValue
            case .fallbackLadder: "FALLBACK"
            }
        }
    }

    /// 最多保留的明细数：回退标记、播放器错误与一层底层错误、错误日志一项，再加 loopback 记下的三条上游失败，
    /// 正好放下；调小会先丢掉最近的上游失败，调大会让截图里的短码超过一行。
    static let maximumDetailCount = 7

    public let stage: Stage
    public let details: [Detail]

    /// 相邻重复的明细只留一项，超出 `maximumDetailCount` 的部分丢弃。
    public init(stage: Stage, details: [Detail] = []) {
        var kept: [Detail] = []
        for detail in details where kept.last != detail {
            guard kept.count < Self.maximumDetailCount else { break }
            kept.append(detail)
        }
        self.stage = stage
        self.details = kept
    }

    /// 不本地化的固定短码，例如 `INDEX PCDN:HTTP403 UPOS:TIMEOUT`、没有跟随的 `INDEX DISP:HTTP302>PCDN:4483`
    /// 或跟随后失败的 `INDEX DISP:HTTP302>PCDN>TIMEOUT`。
    public var code: String {
        ([stage.rawValue] + details.map(\.code)).joined(separator: " ")
    }
}

/// 播放器 adapter 的 `load` 与 `refreshSource` 在非取消失败时抛出的错误，只携带诊断。
///
/// 播放页把它呈现为「无法准备播放」并显示诊断短码；其余非内容错误按没有诊断的播放失败处理。
public struct PlaybackPreparationError: Error, Sendable, Equatable {
    public let diagnostic: PlaybackFailureDiagnostic

    public init(diagnostic: PlaybackFailureDiagnostic) {
        self.diagnostic = diagnostic
    }
}
