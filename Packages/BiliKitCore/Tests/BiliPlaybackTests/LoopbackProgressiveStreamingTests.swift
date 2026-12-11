import BiliApplication
import BiliModels
import BiliNetworking
import Foundation
import Testing

@testable import BiliPlayback

/// progressive 路由原样转发单一 Range，固定首个通过验证的来源（重定向后是最后一跳），下游断开即取消上游；上游失败只按节点类别与原因
/// 记下，供播放失败的诊断短码使用。
///
/// 对应 SECURITY-MODEL §5：上游请求去除 Cookie，构造时拒绝白名单外或非 MP4 的来源（MP4 容器证据看节点地址的扩展名），
/// 206 之后的上游失败只能断开连接，server 停止后不再生成路由地址。
@Suite(.serialized, .timeLimit(.minutes(1)))
struct LoopbackProgressiveStreamingTests {
    @Test
    func progressiveRangePreservesHeaderAndStreamsExactBody() async throws {
        let source = URL(string: "https://primary.fixture.bilivideo.com/video.mp4")!
        let streamer = FixtureRangeTransport(
            media: [source: Data([0, 1, 2, 3, 4])]
        )
        let server = LoopbackPlaybackServer(rangeStreamer: streamer)
        try await server.start()
        defer { server.stop() }
        let localURL = try server.register(
            .progressive(
                try LoopbackProgressiveResource(
                    candidateURLs: [source],
                    contentLength: 5,
                    contentType: "video/mp4",
                    allowsOctetStreamWithContainerEvidence: true,
                    headers: ["Cookie": "must-not-leave"]
                )
            ),
            at: "progressive/media.mp4"
        )
        var request = URLRequest(url: localURL)
        request.setValue("bytes=1-", forHTTPHeaderField: "Range")

        let (body, response) = try await URLSession.shared.data(for: request)

        #expect((response as? HTTPURLResponse)?.statusCode == 206)
        #expect(
            (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range")
                == "bytes 1-4/5"
        )
        #expect(body == Data([1, 2, 3, 4]))
        let requests = await streamer.requests
        #expect(requests.map { $0.headers["Range"] } == ["bytes=1-"])
        #expect(requests.first?.headers["Cookie"] == nil)
    }

    @Test
    func firstValidatedSourceSticksAcrossLaterRanges() async throws {
        let primary = URL(string: "https://primary.fixture.bilivideo.com/video.mp4")!
        let backup = URL(string: "https://backup.fixture.bilivideo.com/video.mp4")!
        let streamer = FixtureRangeTransport(
            media: [backup: Data([0, 1, 2, 3])],
            failingURLs: [primary]
        )
        let server = LoopbackPlaybackServer(rangeStreamer: streamer)
        try await server.start()
        defer { server.stop() }
        let localURL = try server.register(
            .progressive(
                try LoopbackProgressiveResource(
                    candidateURLs: [primary, backup],
                    contentLength: 4,
                    contentType: "video/mp4",
                    allowsOctetStreamWithContainerEvidence: false
                )
            ),
            at: "progressive/media.mp4"
        )

        _ = try await request(localURL, range: "bytes=0-1")
        _ = try await request(localURL, range: "bytes=2-3")

        #expect(await streamer.requests.map(\.url) == [primary, backup, backup])
        #expect(server.upstreamFailures.recent == [.source(.edge, .httpStatus(403))])
    }

    /// 候选重定向到 bilivideo 之外的第三方 CDN 时固定的是那个地址：后续 Range 直接发往它，不再经过候选。
    @Test
    func redirectedSourcePinsTheResolvedAddress() async throws {
        let candidate = URL(string: "https://upos-sz-mirrorcos.fixture.bilivideo.com/video.mp4")!
        let node = URL(string: "https://edge.cdn.example/video.mp4")!
        let streamer = FixtureRangeTransport(
            media: [node: Data([0, 1, 2, 3])],
            redirects: [candidate: [node]]
        )
        let server = LoopbackPlaybackServer(rangeStreamer: streamer)
        try await server.start()
        defer { server.stop() }
        let localURL = try server.register(
            .progressive(
                try LoopbackProgressiveResource(
                    candidateURLs: [candidate],
                    contentLength: 4,
                    contentType: "video/mp4",
                    allowsOctetStreamWithContainerEvidence: false
                )
            ),
            at: "progressive/media.mp4"
        )

        _ = try await request(localURL, range: "bytes=0-1")
        _ = try await request(localURL, range: "bytes=2-3")

        #expect(await streamer.requests.map(\.url) == [candidate, node, node])
        #expect(server.upstreamFailures.recent.isEmpty)
    }

    /// 容器证据要求全部候选是 `.mp4`；proxy-tf 代理地址按包着的节点地址判断，不因代理地址没有扩展名取消其余镜像的证据。
    @Test(arguments: [
        ("https://xy1x2x3x4xy.mcdn.bilivideo.cn:4483/v1/resource/video.mp4?upsig=a", true),
        ("https://xy1x2x3x4xy.mcdn.bilivideo.cn:4483/v1/resource/video.flv?upsig=a", false)
    ])
    func mp4ContainerEvidenceReadsTheProxiedNodeAddress(node: String, expected: Bool) throws {
        let nodeURL = try #require(URL(string: node))
        let proxied = try #require(BiliMCDNNode.proxiedURL(for: nodeURL))
        let source = ProgressivePlaybackSource(
            primaryURL: try #require(
                URL(string: "https://upos-sz-mirrorali.bilivideo.com/upgcxcode/video.mp4?upsig=b")
            ),
            backupURLs: [proxied],
            contentLength: 4,
            durationMilliseconds: 1_000,
            contentType: "video/mp4",
            container: .mp4
        )

        #expect(DASHToHLSBridge.hasMP4ContainerEvidence(source) == expected)
    }

    /// 固定来源之前同时发出的两个 Range 被重定向到不同节点时，后到的那个改从已固定的节点取，不断开连接。
    @Test
    func concurrentRangesRedirectedApartBothServeFromPinnedNode() async throws {
        let candidate = URL(string: "https://upos-sz-302fixture.fixture.bilivideo.com/video.mp4")!
        let nodeA = URL(string: "https://a.mcdn.fixture.bilivideo.com/video.mp4")!
        let nodeB = URL(string: "https://b.mcdn.fixture.bilivideo.com/video.mp4")!
        let media = Data([0, 1, 2, 3])
        let streamer = FixtureRangeTransport(
            media: [nodeA: media, nodeB: media],
            redirects: [candidate: [nodeA, nodeB]],
            heldResponseLimit: 2
        )
        let server = LoopbackPlaybackServer(rangeStreamer: streamer)
        try await server.start()
        defer { server.stop() }
        let localURL = try server.register(
            .progressive(
                try LoopbackProgressiveResource(
                    candidateURLs: [candidate],
                    contentLength: 4,
                    contentType: "video/mp4",
                    allowsOctetStreamWithContainerEvidence: false
                )
            ),
            at: "progressive/media.mp4"
        )

        // 用原始连接而不是 URLSession：URLSession 会把没有响应就关闭的连接自动重发一次，掩盖断开。
        let port = try #require(localURL.port)
        var clients: [RawLoopbackClient] = []
        for range in ["bytes=0-1", "bytes=2-3"] {
            let client = try RawLoopbackClient(port: port)
            try await client.connect()
            try await client.send(
                Data(
                    ("GET \(localURL.path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n"
                        + "Range: \(range)\r\n\r\n").utf8
                )
            )
            clients.append(client)
        }
        // 两个请求都已跟随到各自的节点、还没有固定来源时再放行响应头。
        await streamer.waitForHeldResponses(2)
        await streamer.releaseHeldResponses()
        let head = await clients[0].receiveUntilClosed()
        let tail = await clients[1].receiveUntilClosed()

        #expect(head.starts(with: Data("HTTP/1.1 206".utf8)))
        #expect(head.suffix(2) == Data([0, 1]))
        #expect(tail.starts(with: Data("HTTP/1.1 206".utf8)))
        #expect(tail.suffix(2) == Data([2, 3]))
        // 两次经候选跟随，加上后到的请求改发固定节点的一次。
        let urls = await streamer.requests.map(\.url)
        #expect(urls.count == 5)
        #expect(urls.filter { $0 == candidate }.count == 2)
        #expect(urls.last == nodeA || urls.last == nodeB)
        #expect(server.upstreamFailures.recent.isEmpty)
    }

    /// AVPlayer 在响应头之前断开时立即取消上游请求，且不把断开当成来源失败去请求备用线路。
    @Test
    func downstreamCloseCancelsUpstreamWithoutTryingBackup() async throws {
        let primary = URL(string: "https://primary.fixture.bilivideo.com/video.mp4")!
        let backup = URL(string: "https://backup.fixture.bilivideo.com/video.mp4")!
        let streamer = FixtureRangeTransport(
            media: [primary: Data([0, 1, 2, 3]), backup: Data([0, 1, 2, 3])],
            // 除 0-0 以外的 Range 在 primary 上挂起到取消。
            blockingURLIndexRanges: [primary: try MediaByteRange(start: 0, endInclusive: 0)]
        )
        let server = LoopbackPlaybackServer(rangeStreamer: streamer)
        try await server.start()
        defer { server.stop() }
        let localURL = try server.register(
            .progressive(
                try LoopbackProgressiveResource(
                    candidateURLs: [primary, backup],
                    contentLength: 4,
                    contentType: "video/mp4",
                    allowsOctetStreamWithContainerEvidence: false
                )
            ),
            at: "progressive/media.mp4"
        )
        let port = try #require(localURL.port)
        let client = try RawLoopbackClient(port: port)
        try await client.connect()
        try await client.send(
            Data(
                ("GET \(localURL.path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n"
                    + "Range: bytes=1-3\r\n\r\n").utf8
            )
        )

        await streamer.waitForBlockedRequest()
        client.cancel()
        await streamer.waitForCancelledBlockedRequests(1)

        #expect(await streamer.requests.map(\.url) == [primary])
    }

    @Test
    func rejectsUntrustedSourceBeforeStartingServerRoute() throws {
        #expect(throws: LoopbackPlaybackServerError.invalidProgressiveSource) {
            try LoopbackProgressiveResource(
                candidateURLs: [URL(string: "https://192.168.1.2/video.mp4")!],
                contentLength: 4,
                contentType: "video/mp4",
                allowsOctetStreamWithContainerEvidence: false
            )
        }
    }

    @Test
    func rejectsProgressiveSourceWhoseDeclaredContainerIsNotMP4() throws {
        #expect(throws: LoopbackPlaybackServerError.invalidProgressiveSource) {
            try LoopbackProgressiveResource(
                candidateURLs: [URL(string: "https://primary.fixture.bilivideo.com/video.mp4")!],
                contentLength: 4,
                contentType: "video/webm",
                allowsOctetStreamWithContainerEvidence: false
            )
        }
    }

    @Test
    func stopReleasesRoutes() async throws {
        let streamer = FixtureRangeTransport(media: [:])
        let server = LoopbackPlaybackServer(rangeStreamer: streamer)
        try await server.start()
        server.stop()
        #expect(throws: LoopbackPlaybackServerError.notStarted) {
            try server.url(for: "progressive/media.mp4")
        }
    }

    @Test(arguments: [0, 2])
    func closesConnectionWhenUpstreamFailsAfterSending206(bodyPrefixLength: Int) async throws {
        let source = URL(string: "https://primary.fixture.bilivideo.com/video.mp4")!
        let server = LoopbackPlaybackServer(
            rangeStreamer: FixtureRangeTransport(
                media: [source: Data([0, 1, 2, 3])],
                truncatedBodyLengths: [source: bodyPrefixLength]
            )
        )
        try await server.start()
        defer { server.stop() }
        let localURL = try server.register(
            .progressive(
                try LoopbackProgressiveResource(
                    candidateURLs: [source],
                    contentLength: 4,
                    contentType: "video/mp4",
                    allowsOctetStreamWithContainerEvidence: true
                )
            ),
            at: "progressive/media.mp4"
        )
        var request = URLRequest(url: localURL)
        request.setValue("bytes=0-3", forHTTPHeaderField: "Range")

        await #expect(throws: (any Error).self) {
            _ = try await URLSession.shared.data(for: request)
        }
    }

    /// 上游响应头迟迟不到、播放器先断开时记为卡住，才能看出是哪类节点卡住；拖动等很快的取消不记。
    @Test
    func onlyALongWaitBeforeCancellationIsRecordedAsStall() throws {
        let log = LoopbackUpstreamFailureLog()
        let source = try #require(URL(string: "https://upos-stall.fixture.bilivideo.com/video.m4s"))

        log.recordCancellation(from: source, waited: .milliseconds(200))
        #expect(log.recent.isEmpty)

        log.recordCancellation(from: source, waited: .seconds(30))
        #expect(log.recent == [.source(.upos, .stalled)])
    }

    private func request(_ url: URL, range: String) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue(range, forHTTPHeaderField: "Range")
        return try await URLSession.shared.data(for: request).0
    }
}
