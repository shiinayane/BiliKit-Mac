import Foundation

/// 媒体字节地址的来源规则：哪些地址能直接连接、哪些要改经 proxy-tf，以及哪些主机是 B 站自己的媒体 CDN。
///
/// 底线是 `PublicHTTPSURLPolicy`：只连 HTTPS、端口缺省或 443、不是 IP literal 或本地域名；请求另由 Range client
/// 去掉凭据。接口给出的地址与它们重定向到的目标都只要求这条底线：B 站会把媒体分给随地区与运营商变化的第三方
/// CDN 域名，固定白名单跟不上，拒绝即无法播放。B 站自己的主机族（`isKnownHost`）只决定排序，不决定能不能连。
/// 见 SECURITY-MODEL §4。
public struct BiliMediaCDNURLPolicy: Sendable {
    private static let dedicatedDomainSuffixes = [
        "bilivideo.com",
        "bilivideo.cn",
        "szbdyd.com"
    ]

    private let publicHTTPSPolicy = PublicHTTPSURLPolicy()

    public init() {}

    /// B 站自己的媒体主机族：`bilivideo.com`／`.cn`、`szbdyd.com` 及其子域与 `upos-*.akamaized.net`，且过底线。
    ///
    /// 不用 `*.bilibili.com` 后缀匹配。候选排序把这些主机排在陌生主机之前。
    public func isKnownHost(_ url: URL) -> Bool {
        guard publicHTTPSPolicy.allows(url),
            let host = url.host?.lowercased()
        else { return false }

        if Self.dedicatedDomainSuffixes.contains(where: {
            host == $0 || host.hasSuffix(".\($0)")
        }) {
            return true
        }
        return host.hasPrefix("upos-") && host.hasSuffix(".akamaized.net")
    }

    /// 能直接连接的媒体来源。
    ///
    /// bridge 读 SIDX 前、loopback 媒体资源构造与 progressive 固定来源时复核；来源可能是跟随到的第三方 CDN 或
    /// proxy-tf 代理地址，所以只要求底线。
    public func allowsSource(_ url: URL) -> Bool {
        publicHTTPSPolicy.allows(url)
    }

    /// 这个媒体地址实际要请求的地址；nil 表示不用它。
    ///
    /// 能直连时就是它；不能直连的 MCDN 节点（非 443 端口、明文或 IP 主机，见 `BiliMCDNNode.proxiedURL`）改成
    /// proxy-tf 代理地址，客户端不连节点；其余明文、IP literal、本地域名与非 443 地址不用。DTO 映射与 Range
    /// client 跟随重定向共用这一处，接口直接给的节点与跳转到的节点按同一规则处理。
    public func connectableURL(for url: URL) -> URL? {
        if allowsSource(url) {
            return url
        }
        return BiliMCDNNode.proxiedURL(for: url).flatMap { allowsSource($0) ? $0 : nil }
    }
}
