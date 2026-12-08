import BiliApplication
import BiliNetworking
import Foundation
import Testing

@testable import BiliPlayback

/// 媒体请求被重定向时，诊断短码只写来源与目标的节点类别和非默认端口。
///
/// 目标是 IP literal 或非 HTTPS 时另记为 `IP`／`NOTLS`，不带 host、路径或 query。见 SECURITY-MODEL §8。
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
    func redirectedCandidateNamesTargetClassWithoutAddress(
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
}
