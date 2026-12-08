import BiliApplication
import BiliNetworking
import Foundation
import Testing

@testable import BiliPlayback

/// 媒体请求被重定向时，诊断短码只写来源与目标的节点类别和非默认端口，跟随之后的失败接在目标后面。
///
/// 目标是 IP literal 或非 HTTPS 时另记为 `IP`／`NOTLS`，不带 host、路径或 query；经 proxy-tf 代理的来源记为
/// `PTF`，与直连的 P2P 节点分开。见 SECURITY-MODEL §8。
@Suite
struct PlaybackFailureClassifierTests {
    @Test(arguments: [
        (
            "https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/v.m4s?os=mcdn&upsig=a",
            "https://xy1x2x3x4xy.mcdn.bilivideo.cn:4483/upgcxcode/v.m4s?upsig=a",
            "INDEX DISP:HTTP302>PCDN:4483"
        ),
        (
            "https://upos-sz-302fixture.bilivideo.com/upgcxcode/v.m4s?upsig=a",
            "https://203.0.113.7/v1/resource/v.m4s?upsig=a",
            "INDEX DISP:HTTP302>IP"
        ),
        (
            "https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/v.m4s?upsig=a",
            "https://[2001:db8::1]:8443/v.m4s",
            "INDEX UPOS:HTTP302>IP:8443"
        ),
        (
            "https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/v.m4s?upsig=a",
            "http://upos-sz-mirrorhw.bilivideo.com/upgcxcode/v.m4s?upsig=a",
            "INDEX UPOS:HTTP302>NOTLS"
        ),
        (
            "https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/v.m4s?upsig=a",
            "https://upos-hz-mirrorakam.akamaized.net:443/upgcxcode/v.m4s",
            "INDEX UPOS:HTTP302>AKAM"
        )
    ])
    func refusedRedirectNamesTargetClassWithoutAddress(
        source: String,
        location: String,
        expected: String
    ) throws {
        let error = HTTPRangeClientError.allCandidatesFailed([
            HTTPRangeAttempt(
                url: try #require(URL(string: source)),
                failure: .redirected(statusCode: 302, location: URL(string: location))
            )
        ])
        #expect(PlaybackFailureClassifier.preparationDiagnostic(for: error).code == expected)
    }

    /// 代理地址的 host 也是 bilivideo，但失败要能看出是代理而不是源站镜像。
    @Test
    func proxiedNodeFailureIsLabelledApartFromMirrors() throws {
        let node = try #require(
            URL(string: "https://xy1x2x3x4xy.mcdn.bilivideo.cn:4483/v1/resource/v.m4s?upsig=a")
        )
        let error = HTTPRangeClientError.allCandidatesFailed([
            HTTPRangeAttempt(
                url: try #require(BiliMCDNNode.proxiedURL(for: node)),
                failure: .statusCode(403)
            )
        ])
        #expect(
            PlaybackFailureClassifier.preparationDiagnostic(for: error).code == "INDEX PTF:HTTP403"
        )
    }

    /// 跟随过的每一跳都写出目标类别，最后接上最后一跳的失败原因。
    @Test
    func followedRedirectAppendsTheNextHopFailure() throws {
        let source = try #require(
            URL(string: "https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/v.m4s?os=mcdn&upsig=a")
        )
        let node = try #require(
            URL(string: "https://xy1x2x3x4xy.mcdn.bilivideo.cn/upgcxcode/v.m4s")
        )
        let refused = try #require(URL(string: "https://203.0.113.7/v.m4s"))
        let error = HTTPRangeClientError.allCandidatesFailed([
            HTTPRangeAttempt(
                url: source,
                failure: .followedRedirect(
                    statusCode: 302,
                    location: node,
                    then: .transport(
                        errorType: "URLError",
                        urlErrorCode: URLError.timedOut.rawValue
                    )
                )
            ),
            HTTPRangeAttempt(
                url: source,
                failure: .followedRedirect(
                    statusCode: 302,
                    location: node,
                    then: .redirected(statusCode: 302, location: refused)
                )
            )
        ])
        #expect(
            PlaybackFailureClassifier.preparationDiagnostic(for: error).code
                == "INDEX DISP:HTTP302>PCDN>TIMEOUT DISP:HTTP302>PCDN>HTTP302>IP"
        )
    }
}
