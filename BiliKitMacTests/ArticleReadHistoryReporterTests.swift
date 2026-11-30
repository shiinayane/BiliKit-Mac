import Testing

@testable import BiliKit

/// 读过的专栏只为窗口此刻的可写账户记入观看历史：未登录（或还在确认）时不发。
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct ArticleReadHistoryReporterTests {
    @Test
    func reportsOnlyForTheWindowsSignedInAccount() async {
        let writes = AccountWriteRepositoryStub()
        let signedOut = ArticleReadHistoryReporter(
            repository: writes,
            accountID: { nil },
            onReported: { _ in }
        )
        let signedIn = ArticleReadHistoryReporter(
            repository: writes,
            accountID: { 7 },
            onReported: { _ in }
        )

        signedOut.report(cv: 5)
        signedIn.report(cv: 6)
        await writes.waitForCallCount(1)

        #expect(await writes.calls == ["read article 6 7"])
    }
}
