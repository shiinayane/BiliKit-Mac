import BiliNetworking
import Foundation

/// 识别 MCDN 调度地址，并把它们、P2P 节点与 proxy-tf 代理地址排到一个 representation 的候选末尾。
///
/// 调度地址本身不出字节，只回 302 把请求转到 P2P 节点；P2P 节点是第三方机器，常常卡住；proxy-tf 代理地址
/// （`BiliMCDNNode`）替客户端去节点取字节，更慢。三者都只在源站镜像之后尝试。只决定候选顺序：地址是否允许由
/// `BiliMediaCDNURLPolicy` 判定（见 SECURITY-MODEL §4），Settings 的线路偏好由 `PlaybackSourceOrdering` 在
/// 这一步之前处理。由 `RepresentationIndexLoader` 在读 SIDX 前、bridge 构造 progressive 资源时调用，规则见
/// docs/ARCHITECTURE.md「播放线路偏好与测速」。
enum PlaybackDispatchOrdering {
    /// 候选里没有普通地址时，把调度地址或节点的源站路径换 host 插在最前的镜像。
    ///
    /// 与 PiliPlus 没有普通地址时的默认替换一致，是大陆常用的源站镜像；换成别的镜像只影响这种情形下第一个
    /// 尝试的节点，服务端给了普通地址时不起作用。
    static let fallbackMirror: BilivideoRoute = .alibabaMainland

    /// 普通地址按原序在前；没有普通地址时先插入一个换到 `fallbackMirror` 的源站路径地址；然后依次是 P2P 节点、
    /// proxy-tf 代理地址与调度地址，各组内保持原序。
    ///
    /// 代理地址排在调度地址之前：调度地址多半 302 到来源策略不收的节点端口，必然失败。不丢弃任何服务端候选：
    /// 插入的地址失败时仍会依次尝试原来的地址。三类地址都没有时原样返回。
    static func ordered(_ candidates: [URL]) -> [URL] {
        let dispatch = candidates.filter(isDispatch)
        let p2pNodes = candidates.filter { !isDispatch($0) && BiliMCDNNode.isNode($0) }
        let proxied = candidates.filter(BiliMCDNNode.isProxied)
        guard !dispatch.isEmpty || !p2pNodes.isEmpty || !proxied.isEmpty else { return candidates }
        var reordered = candidates.filter {
            !isDispatch($0) && !BiliMCDNNode.isNode($0) && !BiliMCDNNode.isProxied($0)
        }
        if reordered.isEmpty,
            let rewritten = rewrittenDirectCandidate(
                from: dispatch + p2pNodes + proxied.map(BiliMCDNNode.mediaOrigin(of:))
            ),
            !candidates.contains(rewritten)
        {
            reordered.append(rewritten)
        }
        return reordered + p2pNodes + proxied + dispatch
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
