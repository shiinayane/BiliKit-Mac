import Foundation

/// MCDN P2P 节点的识别，以及把客户端不直连的节点地址包进 B 站 proxy-tf 代理。
///
/// P2P 节点是 B 站调度给第三方机器的媒体地址，常用 4483 等非 443 端口；`BiliMediaCDNURLPolicy` 不放行这些
/// 端口，客户端不直连，改由 B 站自己的代理去节点取字节（见 SECURITY-MODEL §4）。只决定地址形态，不发请求；
/// 包装后的地址仍要过媒体来源策略。DTO 映射、候选排序、手动线路模板、测速样本筛选与诊断共用这一处识别。
public enum BiliMCDNNode {
    /// B 站的 proxy-tf 代理主机：对 `url` 参数里的 bilivideo 地址按原样 Range 返回 206。
    ///
    /// PiliPlus 取 MCDN 节点也用它。实测从海外到这台代理比直连镜像慢一个数量级，所以包装后的地址只排在
    /// 源站镜像与可直连的节点之后，见 `PlaybackDispatchOrdering`。
    public static let proxyHost = "proxy-tf-all-ws.bilivideo.com"

    /// RFC 3986 unreserved 之外的字符一律百分号编码：节点地址自带 `?`、`&`、`=` 与可能的 `+`，原样放进
    /// query 会被代理拆成别的参数或把 `+` 当空格。
    private static let unreservedCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    /// `*.mcdn.bilivideo.cn`／`.com` 与 `szbdyd.com` 及其子域上的 P2P 节点。
    public static func isNode(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host.hasSuffix(".mcdn.bilivideo.cn") || host.hasSuffix(".mcdn.bilivideo.com")
            || host == "szbdyd.com" || host.hasSuffix(".szbdyd.com")
    }

    /// `proxiedURL(for:)` 生成的代理地址。
    public static func isProxied(_ url: URL) -> Bool {
        url.host?.lowercased() == proxyHost
    }

    /// 只包装 `*.mcdn.bilivideo.cn`／`.com` 下的 HTTPS 节点；HTTP、IP 字面量与其他主机返回 nil。
    ///
    /// 调用方只对媒体来源策略不收的节点调用；策略本身就允许的节点照旧直连，不经代理。
    public static func proxiedURL(for node: URL) -> URL? {
        guard node.scheme?.lowercased() == "https",
            let host = node.host?.lowercased(),
            host.hasSuffix(".mcdn.bilivideo.cn") || host.hasSuffix(".mcdn.bilivideo.com"),
            let encoded = node.absoluteString.addingPercentEncoding(
                withAllowedCharacters: unreservedCharacters
            )
        else { return nil }
        return URL(string: "https://\(proxyHost)/?url=\(encoded)")
    }
}
