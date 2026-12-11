import Foundation

/// MCDN P2P 节点的识别，以及把客户端不直连的节点地址包进 B 站 proxy-tf 代理。
///
/// P2P 节点是 B 站调度给第三方机器的媒体地址，常用 4483 等非 443 端口，也有明文或直接以 IP 为主机的；这些
/// 地址不过公共 HTTPS 底线，客户端不直连，改由 B 站自己的代理去节点取字节（见 SECURITY-MODEL §4）。只决定地址
/// 形态，不发请求；包装后的地址仍要过底线。DTO 映射、重定向跟随、候选排序、手动线路模板、测速样本筛选与诊断
/// 共用这一处识别。
public enum BiliMCDNNode {
    /// B 站的 proxy-tf 代理主机：去 `url` 参数里的地址取字节，按 Range 返回 206。
    ///
    /// PiliPlus 取 MCDN 节点也用它。实测普通镜像地址经它转发正常，但从海外比直连镜像慢一个数量级，所以包装后的
    /// 地址只排在源站镜像与可直连的节点之后，见 `PlaybackDispatchOrdering`。
    public static let proxyHost = "proxy-tf-all-ws.bilivideo.com"

    /// RFC 3986 unreserved 之外的字符一律百分号编码：节点地址自带 `?`、`&`、`=` 与可能的 `+`，原样放进
    /// query 会被代理拆成别的参数或把 `+` 当空格。
    private static let unreservedCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    /// `*.mcdn.bilivideo.cn`／`.com`／`.net`、`szbdyd.com` 及其子域上的 P2P 节点，以及以 IP 为主机、路径是
    /// `/v<数字>/resource` 的节点（与 PiliPlus 的识别一致）。
    public static func isNode(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return isMCDNHost(host) || host == "szbdyd.com" || host.hasSuffix(".szbdyd.com")
            || isIPResourceNode(url)
    }

    /// `proxiedURL(for:)` 生成的代理地址。
    public static func isProxied(_ url: URL) -> Bool {
        proxiedNode(in: url) != nil
    }

    /// 代理地址包着的节点地址：代理主机、路径 `/`、唯一的 `url` 参数是 P2P 节点。
    ///
    /// 服务端直接给的 `proxy-tf-*` 主机上的 `/upgcxcode/` 地址是普通镜像，返回 nil，不按代理地址降级。
    public static func proxiedNode(in url: URL) -> URL? {
        guard url.host?.lowercased() == proxyHost, url.path == "/",
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
            items.count == 1, items[0].name == "url",
            let value = items[0].value, let node = URL(string: value), isNode(node)
        else { return nil }
        return node
    }

    /// 签名、扩展名与 `deadline` 所在的地址：代理地址取包着的节点地址，其余原样。
    ///
    /// 代理地址自己只有路径 `/` 与一个 `url` 参数；按它判断扩展名或到期时刻会把整组候选的判断带偏。
    public static func mediaOrigin(of url: URL) -> URL {
        proxiedNode(in: url) ?? url
    }

    /// 包装 `*.mcdn.bilivideo.cn`／`.com`／`.net` 下与 IP 主机上 `/v<数字>/resource` 的 HTTP(S) 节点；其他主机、
    /// 带 userinfo 或其他 scheme 的地址返回 nil。
    ///
    /// 明文节点也包装：代理去取明文，客户端拿到的仍是 HTTPS。调用方只对不能直连的节点调用（见
    /// `BiliMediaCDNURLPolicy.connectableURL`），能直连的节点照旧直连、不经代理。
    public static func proxiedURL(for node: URL) -> URL? {
        guard let scheme = node.scheme?.lowercased(), scheme == "https" || scheme == "http",
            node.user == nil, node.password == nil,
            let host = node.host?.lowercased(),
            isMCDNHost(host) || isIPResourceNode(node),
            let encoded = node.absoluteString.addingPercentEncoding(
                withAllowedCharacters: unreservedCharacters
            )
        else { return nil }
        return URL(string: "https://\(proxyHost)/?url=\(encoded)")
    }

    private static func isMCDNHost(_ host: String) -> Bool {
        host.hasSuffix(".mcdn.bilivideo.cn") || host.hasSuffix(".mcdn.bilivideo.com")
            || host.hasSuffix(".mcdn.bilivideo.net")
    }

    /// 以 IP 为主机、路径是 `/v<数字>/resource…` 的 MCDN 节点；路径限定后其他 IP 地址不被当成节点包装。
    private static func isIPResourceNode(_ url: URL) -> Bool {
        guard let host = url.host, PublicHTTPSURLPolicy.isIPAddress(host) else { return false }
        return url.path.range(of: #"^/v\d+/resource"#, options: .regularExpression) != nil
    }
}
