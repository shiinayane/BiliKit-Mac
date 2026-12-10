import BiliNetworking
import Foundation
import Testing

@testable import BiliAPI

/// 媒体地址只连公共 HTTPS，不限域名。
///
/// 明文、userinfo、非 443 端口、各种写法的本机与内网地址、`.local` 与 fragment 都不连；不能直连的 MCDN 节点只以
/// proxy-tf 代理地址进入候选；B 站主机族只用来排序，伪装后缀不算。见 SECURITY-MODEL §4。
struct BiliMediaCDNURLPolicyTests {
    @Test(
        arguments: [
            ("https://upos-sz-mirrorali.bilivideo.com/video.m4s", true),
            ("https://mcdn.bilivideo.cn/audio.m4s", true),
            ("https://edge.szbdyd.com/video.m4s", true),
            ("https://upos-hz-mirrorakam.akamaized.net/video.m4s", true),
            ("https://bilivideo.com.attacker.example/video.m4s", false),
            ("https://cdn.example.com/video.m4s", false),
            ("http://upos-sz-mirrorali.bilivideo.com/video.m4s", false)
        ]
    )
    func knownHostFamilyIsOnlyBilibilisOwn(_ value: String, isKnown: Bool) throws {
        let url = try #require(URL(string: value))
        #expect(BiliMediaCDNURLPolicy().isKnownHost(url) == isKnown)
    }

    @Test(
        arguments: [
            "http://upos-sz-mirrorali.bilivideo.com/video.m4s",
            "https://user@upos-sz-mirrorali.bilivideo.com/video.m4s",
            "https://upos-sz-mirrorali.bilivideo.com:8443/video.m4s",
            "https://127.0.0.1/video.m4s",
            "https://192.168.1.2/video.m4s",
            "https://2130706433/video.m4s",
            "https://0177.0.0.1/video.m4s",
            "https://0x7f000001/video.m4s",
            "https://[::1]/video.m4s",
            "https://router.local/video.m4s",
            "https://upos-sz-mirrorali.bilivideo.com/video.m4s#fragment"
        ]
    )
    func refusesSourcesOutsidePublicHTTPS(_ value: String) throws {
        let url = try #require(URL(string: value))
        #expect(!BiliMediaCDNURLPolicy().allowsSource(url))
        #expect(BiliMediaCDNURLPolicy().connectableURL(for: url) == nil)
    }

    /// playurl 映射：能直连的地址原样保留，包括陌生的第三方 CDN；不能直连的 MCDN 节点（非 443 端口、明文、IP 主机上
    /// 的 `/v<数字>/resource`）改成 proxy-tf 代理地址，节点地址（含签名）完整放进 `url` 参数；其余明文、IP 与非 443
    /// 地址丢弃。
    @Test(
        arguments: [
            (
                "https://upos-sz-mirrorali.bilivideo.com/upgcxcode/v.m4s?upsig=a",
                "https://upos-sz-mirrorali.bilivideo.com/upgcxcode/v.m4s?upsig=a"
            ),
            (
                "https://edge.cdn.example/upgcxcode/v.m4s?upsig=a",
                "https://edge.cdn.example/upgcxcode/v.m4s?upsig=a"
            ),
            (
                "https://xy1x2x3x4xy.mcdn.bilivideo.cn/v1/resource/v.m4s?upsig=a",
                "https://xy1x2x3x4xy.mcdn.bilivideo.cn/v1/resource/v.m4s?upsig=a"
            ),
            (
                "https://xy1x2x3x4xy.mcdn.bilivideo.cn:4483/v1/resource/v.m4s?e=a+b&upsig=c",
                "https://proxy-tf-all-ws.bilivideo.com/?url=https%3A%2F%2Fxy1x2x3x4xy.mcdn.bilivideo.cn"
                    + "%3A4483%2Fv1%2Fresource%2Fv.m4s%3Fe%3Da%2Bb%26upsig%3Dc"
            ),
            (
                "http://xy1x2x3x4xy.mcdn.bilivideo.cn:4483/v1/resource/v.m4s",
                "https://proxy-tf-all-ws.bilivideo.com/?url=http%3A%2F%2Fxy1x2x3x4xy.mcdn.bilivideo.cn"
                    + "%3A4483%2Fv1%2Fresource%2Fv.m4s"
            ),
            (
                "https://1.2.3.4:4483/v1/resource/v.m4s",
                "https://proxy-tf-all-ws.bilivideo.com/?url=https%3A%2F%2F1.2.3.4%3A4483%2Fv1%2Fresource%2Fv.m4s"
            ),
            ("https://1.2.3.4/upgcxcode/v.m4s", nil),
            ("http://edge.cdn.example/upgcxcode/v.m4s", nil),
            ("https://mcdn.bilivideo.cn.attacker.example:4483/v1/resource/v.m4s", nil),
            ("https://upos-sz-mirrorali.bilivideo.com:8443/upgcxcode/v.m4s", nil)
        ] as [(String, String?)]
    )
    func playURLKeepsConnectableSourcesAndProxiesNodes(raw: String, expected: String?) {
        #expect(PlaybackMediaURLMapping.url(from: raw)?.absoluteString == expected)
    }
}
