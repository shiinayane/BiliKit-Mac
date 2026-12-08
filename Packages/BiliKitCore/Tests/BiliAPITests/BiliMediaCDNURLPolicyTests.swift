import BiliNetworking
import Foundation
import Testing

@testable import BiliAPI

/// 交给播放器的媒体地址只接受审计过的 HTTPS CDN 主机族：明文、userinfo、端口、各种写法的本机地址、
/// `.local`、伪装后缀、未知主机与 fragment 都被拒绝；策略不收的 MCDN 节点只以 proxy-tf 代理地址进入候选，
/// 见 SECURITY-MODEL §4。
struct BiliMediaCDNURLPolicyTests {
    @Test(
        arguments: [
            "https://upos-sz-mirrorali.bilivideo.com/video.m4s",
            "https://mcdn.bilivideo.cn/audio.m4s",
            "https://edge.szbdyd.com/video.m4s",
            "https://upos-hz-mirrorakam.akamaized.net/video.m4s"
        ]
    )
    func acceptsAuditedMediaHostFamilies(_ value: String) throws {
        let url = try #require(URL(string: value))
        #expect(BiliMediaCDNURLPolicy().allows(url))
    }

    @Test(
        arguments: [
            "http://upos-sz-mirrorali.bilivideo.com/video.m4s",
            "https://user@upos-sz-mirrorali.bilivideo.com/video.m4s",
            "https://upos-sz-mirrorali.bilivideo.com:8443/video.m4s",
            "https://xy1x2x3x4xy.mcdn.bilivideo.cn:4483/v1/resource/video.m4s",
            "https://127.0.0.1/video.m4s",
            "https://2130706433/video.m4s",
            "https://0177.0.0.1/video.m4s",
            "https://0x7f000001/video.m4s",
            "https://[::1]/video.m4s",
            "https://router.local/video.m4s",
            "https://bilivideo.com.attacker.example/video.m4s",
            "https://cdn.example.com/video.m4s",
            "https://media.example.invalid/fixture.m4s",
            "https://upos-sz-mirrorali.bilivideo.com/video.m4s#fragment"
        ]
    )
    func rejectsUntrustedOrLocalMediaOrigins(_ value: String) throws {
        let url = try #require(URL(string: value))
        #expect(!BiliMediaCDNURLPolicy().allows(url))
    }

    /// playurl 映射：策略允许的地址原样保留；策略不收的 HTTPS MCDN 节点改成 proxy-tf 代理地址，节点地址（含签名）
    /// 完整放进 `url` 参数；明文、IP 字面量与其他主机的非 443 地址仍丢弃。
    @Test(
        arguments: [
            (
                "https://upos-sz-mirrorali.bilivideo.com/upgcxcode/v.m4s?upsig=a",
                "https://upos-sz-mirrorali.bilivideo.com/upgcxcode/v.m4s?upsig=a"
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
            ("http://xy1x2x3x4xy.mcdn.bilivideo.cn:4483/v1/resource/v.m4s", nil),
            ("https://1.2.3.4:4483/v1/resource/v.m4s", nil),
            ("https://mcdn.bilivideo.cn.attacker.example:4483/v1/resource/v.m4s", nil),
            ("https://upos-sz-mirrorali.bilivideo.com:8443/upgcxcode/v.m4s", nil)
        ] as [(String, String?)]
    )
    func playURLMapsRefusedMCDNNodesThroughProxy(raw: String, expected: String?) {
        #expect(PlaybackMediaURLMapping.url(from: raw)?.absoluteString == expected)
    }
}
