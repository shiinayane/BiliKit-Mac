import BiliNetworking
import Foundation

/// 按来源可靠程度给一个 representation 的候选排序：B 站自己的主机在前，陌生的第三方主机其次，P2P 节点、proxy-tf
/// 代理地址与 MCDN 调度地址最后。
///
/// 调度地址本身不出字节，只回 302 把请求转到 P2P 节点；P2P 节点是第三方机器，常常卡住；proxy-tf 代理地址
/// （`BiliMCDNNode`）替客户端去节点取字节，更慢。接口直接给出的陌生主机能直连，但不在 B 站的主机族里，排在源站
/// 镜像之后（与 PiliPlus 优先镜像一致）。只决定候选顺序：地址能不能用由 `BiliMediaCDNURLPolicy` 判定（见
/// SECURITY-MODEL §4），Settings 的线路偏好由 `PlaybackSourceOrdering` 在这一步之前处理。由
/// `RepresentationIndexLoader` 在读 SIDX 前、bridge 构造 progressive 资源时调用，规则见 docs/ARCHITECTURE.md
/// 「播放线路偏好与测速」。
enum PlaybackDispatchOrdering {
    /// 候选里没有 B 站主机族的普通地址时，把调度地址或节点的源站路径换 host 插入的镜像。
    ///
    /// 与 PiliPlus 没有普通地址时的默认替换一致，是大陆常用的源站镜像；换成别的镜像只影响这种情形下先尝试的
    /// 节点，服务端给了 B 站主机族的普通地址时不起作用。
    static let fallbackMirror: BilivideoRoute = .alibabaMainland

    /// 按来源分组重排，各组内保持原序。
    ///
    /// 依次是 B 站主机族的普通地址（没有它们时先插入一个换到 `fallbackMirror` 的源站路径地址）、陌生主机、P2P 节点、
    /// proxy-tf 代理地址与调度地址。
    ///
    /// 代理地址排在调度地址之前：调度地址多半 302 到不能直连的节点端口，跟随时也要改经同一个代理，还多一次往返。
    /// 不丢弃任何服务端候选：插入的地址失败时仍会依次尝试原来的地址。
    static func ordered(_ candidates: [URL]) -> [URL] {
        let policy = BiliMediaCDNURLPolicy()
        let dispatch = candidates.filter(isDispatch)
        let p2pNodes = candidates.filter { !isDispatch($0) && BiliMCDNNode.isNode($0) }
        let proxied = candidates.filter(BiliMCDNNode.isProxied)
        let direct = candidates.filter {
            !isDispatch($0) && !BiliMCDNNode.isNode($0) && !BiliMCDNNode.isProxied($0)
        }
        var known = direct.filter(policy.isKnownHost)
        let unknown = direct.filter { !policy.isKnownHost($0) }
        if known.isEmpty,
            !(dispatch.isEmpty && p2pNodes.isEmpty && proxied.isEmpty),
            let rewritten = rewrittenDirectCandidate(
                from: dispatch + p2pNodes + proxied.map(BiliMCDNNode.mediaOrigin(of:))
            ),
            !candidates.contains(rewritten)
        {
            known.append(rewritten)
        }
        return known + unknown + p2pNodes + proxied + dispatch
    }

    /// `upos-<区>-302<名>` 主机，或 query 里 `os=mcdn` 的 bilivideo 地址。
    static func isDispatch(_ url: URL) -> Bool {
        guard PlaybackSourceClassifier.category(for: url) == .bilivideo,
            let host = url.host?.lowercased()
        else { return false }
        let label = host.split(separator: ".", maxSplits: 1).first ?? ""
        let parts = label.split(separator: "-", omittingEmptySubsequences: false)
        if parts.count == 3, parts[0] == "upos", parts[2].hasPrefix("302") {
            return true
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return query.contains {
            $0.name.lowercased() == "os" && $0.value?.lowercased() == "mcdn"
        }
    }

    /// 只用源站路径 `/upgcxcode/` 作模板，来自调度地址、P2P 节点或代理包着的节点（与 PiliPlus 一致）；
    /// 节点的 `/v1/resource/` 路径在镜像上不存在，不用。
    ///
    /// 签名覆盖 `os` 参数，不能去掉 `os=mcdn`；换 host 后仍是调度地址时插入它没有意义，返回 nil。
    private static func rewrittenDirectCandidate(from templates: [URL]) -> URL? {
        templates.lazy
            .filter {
                let host = $0.host?.lowercased() ?? ""
                return (host.hasPrefix("upos-") || BiliMCDNNode.isNode($0))
                    && $0.path.hasPrefix("/upgcxcode/")
            }
            .compactMap(fallbackMirror.replacingHost(in:))
            .first { !isDispatch($0) }
    }
}
