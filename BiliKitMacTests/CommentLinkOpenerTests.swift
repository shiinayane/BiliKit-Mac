import BiliApplication
import BiliBrowseFeature
import BiliModels
import BiliVideoDetailFeature
import Foundation
import Testing

@testable import BiliKit

/// 评论链接的执行：视频在应用内播放或原地跳转，时间戳只在有播放时跳转（带分 P 序号时跳到当前视频的那个分 P），
/// 空间链接在侧栏打开，搜索词在右侧压一层搜索结果页（不离开播放链路），动态打开详情页（没有评论区的交给浏览器），
/// 网页与解析不出的短链交给浏览器；解析期间离开了点击时所在的页面，结果不再打开。
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct CommentLinkOpenerTests {
    private let fixture = VideoFixture()
    private let webURL = URL(string: "https://example.invalid/article")!
    private let shortURL = URL(string: "https://example.invalid/short")!

    @Test
    func videoLinksOpenPlaybackUnlessTheyCanSeekInPlace() async {
        let harness = OpenerHarness(fixture: fixture)
        let linkIntent = PlaybackSelectionIntent(bvid: fixture.bvid, preferredStartSeconds: 30)

        harness.opener.open(.playback(linkIntent))
        await waitUntilSettled(harness.videoModel)
        #expect(harness.recorder.startedIntents == [linkIntent])
        #expect(harness.coordinator.currentPlaybackBVID == fixture.bvid)

        harness.opener.open(.playback(linkIntent))
        #expect(harness.recorder.seeks == ["\(fixture.bvid)@30"])
        #expect(harness.recorder.startedIntents == [linkIntent])

        let otherIntent = PlaybackSelectionIntent(bvid: "BV1OtherVideo", preferredStartSeconds: 30)
        harness.opener.open(.playback(otherIntent))
        #expect(harness.recorder.startedIntents == [linkIntent, otherIntent])
        #expect(harness.recorder.seeks.count == 1)
    }

    @Test
    func timestampsSeekOnlyWhilePlaying() async {
        let harness = OpenerHarness(fixture: fixture)

        harness.opener.open(.seek(seconds: 10, page: nil))
        harness.opener.open(.seek(seconds: 10, page: 2))
        #expect(harness.recorder.seeks.isEmpty)
        #expect(harness.recorder.startedIntents.isEmpty)

        harness.coordinator.openPlayback(fixture.bvid)
        await waitUntilSettled(harness.videoModel)
        harness.opener.open(.seek(seconds: 10, page: nil))
        #expect(harness.recorder.seeks == ["\(fixture.bvid)@10"])
    }

    /// 带分 P 序号的时间戳：正是正在播的分 P 时原地跳转，指向别的分 P 时在当前视频里打开那个分 P 并从该秒数起播。
    @Test
    func pagedTimestampsSeekInPlaceOrOpenThatPage() async {
        let harness = OpenerHarness(fixture: fixture)
        let playingIntent = PlaybackSelectionIntent(bvid: fixture.bvid)
        harness.coordinator.openPlayback(fixture.bvid)
        await waitUntilSettled(harness.videoModel)

        harness.opener.open(.seek(seconds: 20, page: fixture.page.index))
        #expect(harness.recorder.seeks == ["\(fixture.bvid)@20"])
        #expect(harness.recorder.startedIntents == [playingIntent])

        harness.opener.open(.seek(seconds: 30, page: fixture.page.index + 1))
        #expect(harness.recorder.seeks.count == 1)
        #expect(
            harness.recorder.startedIntents == [
                playingIntent,
                PlaybackSelectionIntent(
                    bvid: fixture.bvid,
                    preferredPageNumber: fixture.page.index + 1,
                    preferredStartSeconds: 30
                )
            ]
        )
    }

    @Test
    func spaceLinksOpenTheSidebarSpace() {
        let harness = OpenerHarness(fixture: fixture)

        harness.opener.open(.space(memberID: 42))

        #expect(harness.coordinator.uploaderSpace.owner?.id == 42)
        #expect(harness.coordinator.isSidebarContextOpen)
        #expect(harness.recorder.openedURLs.isEmpty)
    }

    /// 搜索词不切到侧栏「搜索」（那会清空历史、停止播放），而是盖在播放页上，搜正文里的那个词。
    @Test
    func searchWordsPushASearchPageOverPlayback() {
        let harness = OpenerHarness(fixture: fixture)
        harness.coordinator.openPlayback(fixture.bvid)

        harness.opener.open(.search(keyword: "关键词"))

        #expect(harness.coordinator.selectedTab == .home)
        #expect(harness.coordinator.history.count == 2)
        #expect(harness.coordinator.livePlaybackBVID == fixture.bvid)
        #expect(harness.coordinator.searchPage.session.submittedCriteria?.query == "关键词")
        #expect(harness.recorder.openedURLs.isEmpty)
    }

    @Test
    func webLinksOpenInTheBrowserAndMissingRoutesDoNothing() {
        let harness = OpenerHarness(fixture: fixture)

        harness.opener.open(nil)
        harness.opener.open(.web(webURL))

        #expect(harness.recorder.openedURLs == [webURL])
        #expect(harness.recorder.startedIntents.isEmpty)
    }

    @Test
    func shortLinksOpenTheirResolvedRouteOrTheOriginalLink() async {
        let harness = OpenerHarness(fixture: fixture)
        let resolvedTarget = webURL

        let resolved = await harness.recorder.nextOpenedURL {
            harness.opener.open(
                .resolving(resolve: { .web(resolvedTarget) }, webFallback: shortURL)
            )
        }
        let unresolved = await harness.recorder.nextOpenedURL {
            harness.opener.open(.resolving(resolve: { nil }, webFallback: shortURL))
        }

        #expect(resolved == webURL)
        #expect(unresolved == shortURL)
    }

    /// 动态链接读出的条目有评论区时压一层详情页，没有时在浏览器中打开它的网页地址。
    @Test
    func dynamicLinksOpenTheDetailPageOrTheBrowser() throws {
        let harness = OpenerHarness(fixture: fixture)
        let item = dynamicItem(id: 7)

        harness.opener.open(.dynamicDetail(item))
        #expect(harness.coordinator.currentDynamicDetailID == item.id.rawValue)

        let withoutComments = DynamicItem(
            id: try #require(DynamicID(rawValue: "8")),
            content: item.content,
            stats: item.stats,
            commentSubject: nil
        )
        harness.opener.open(.dynamicDetail(withoutComments))
        #expect(harness.recorder.openedURLs.map(\.absoluteString) == ["https://t.bilibili.com/8"])
    }

    /// 解析期间用户离开了点击时所在的页面，迟到的结果不再打开；从来源根页点的链接，换来源、换账户或进出一页后也一样。
    @Test(arguments: Departure.allCases)
    func resolvedLinksAreDroppedOnceTheUserMovesOn(_ departure: Departure) async {
        let harness = OpenerHarness(fixture: fixture)

        // 解析在页面换了之后才返回；等解析任务结束（捕获的闭包被释放）再断言，证明靠的是页面检查而不是还没回来。
        let (gate, finishGate) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        do {
            let token = ReleaseSignal(release)
            harness.opener.open(
                .resolving(
                    resolve: {
                        for await _ in gate {}
                        return withExtendedLifetime(token) { .web(webURL) }
                    },
                    webFallback: nil
                )
            )
        }
        departure.leave(harness.coordinator, item: dynamicItem(id: 7))
        finishGate.finish()
        var iterator = released.makeAsyncIterator()
        await iterator.next()

        #expect(harness.recorder.openedURLs.isEmpty)
    }

    /// 从来源根页点了链接之后、解析回来之前用户做的事。
    enum Departure: CaseIterable {
        case pushSearchPage
        case switchSource
        case switchAccount
        case openAndCloseDetail

        @MainActor
        func leave(_ coordinator: AppNavigationCoordinator, item: DynamicItem) {
            switch self {
            case .pushSearchPage:
                coordinator.openSearchPage(keyword: "别处")
            case .switchSource:
                coordinator.selectedTab = .popular
            case .switchAccount:
                coordinator.closePlaybackForAuthenticationChange()
            case .openAndCloseDetail:
                coordinator.openDynamicDetail(item)
                coordinator.goBack()
            }
        }
    }
}

/// 一个窗口里执行评论链接所需的真实导航、视频模型与短链 owner，外加记录跳转、打开网页与开始播放的替身。
@MainActor
private struct OpenerHarness {
    let recorder: OpenerRecorder
    let videoModel: VideoViewModel
    let coordinator: AppNavigationCoordinator
    let opener: CommentLinkOpener

    init(fixture: VideoFixture) {
        let videoModel = makeVideoViewModel(
            useCase: VideoUseCase(repository: FixtureVideoRepository(fixtures: [fixture])),
            playback: RecordingPlayback()
        )
        let recorder = OpenerRecorder()
        self.recorder = recorder
        coordinator = makeNavigationCoordinator(
            startPlayback: { intent in
                recorder.startedIntents.append(intent)
                videoModel.select(intent)
            },
            stopPlayback: { videoModel.reset() },
            uploaderSpace: makeUploaderSpace(
                profiles: UploaderProfileRepositoryStub(holdsRequests: false)
            )
        )
        self.videoModel = videoModel
        opener = CommentLinkOpener(
            navigationCoordinator: coordinator,
            videoModel: videoModel,
            linkResolution: CommentLinkResolution(),
            seekPlayback: { recorder.seeks.append("\($0)@\($1)") },
            openURL: { recorder.open($0) }
        )
    }
}

@MainActor
private final class OpenerRecorder {
    var startedIntents: [PlaybackSelectionIntent] = []
    var seeks: [String] = []
    private(set) var openedURLs: [URL] = []
    private var openWaiter: CheckedContinuation<URL, Never>?

    func open(_ url: URL) {
        openedURLs.append(url)
        openWaiter?.resume(returning: url)
        openWaiter = nil
    }

    /// 执行 `action`，等到下一次打开网页（短链在后台解析后才打开）并返回打开的地址。
    func nextOpenedURL(after action: () -> Void) async -> URL {
        await withCheckedContinuation { continuation in
            openWaiter = continuation
            action()
        }
    }
}
