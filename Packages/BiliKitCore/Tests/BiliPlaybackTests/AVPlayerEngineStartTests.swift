@preconcurrency import AVFoundation
import BiliApplication
import BiliModels
import BiliNetworking
import Foundation
import Testing

@testable import BiliPlayback

// Swift Testing macros reference their diagnostic comment type without qualification.
private typealias Comment = Testing.Comment

extension AVPlayerEngineSuites {
    /// 固定起播契约：DASH→HLS item 就绪即位于 playlist 起播位置；主阶梯在就绪前失败时换回退阶梯重建一次；
    /// 准备失败抛出带诊断短码的 `PlaybackPreparationError`，短码只有节点类别、不含地址，item 就绪前失败时带上
    /// loopback 记下的上游失败；
    /// 自动起播受 intent、identity、用户暂停与 seek 约束，每个 intent 最多一次，续播 token 只允许一次从头
    /// 播放；重播只在停在结尾时成立。
    @Suite(.serialized, .timeLimit(.minutes(2)))
    struct AVPlayerEngineStartTests {
        /// `EXT-X-START` 让 DASH→HLS item 就绪时即精确位于起播位置（含非分段边界），可继续播放与回到开头。
        @Test
        @MainActor
        func dashItemStartsAtPlaylistStartOffset() async throws {
            let fixture = try makeFourSecondMedia(host: "start-offset.fixture.bilivideo.com")
            let engine = makeFixtureEngine(
                bridge: makeFixtureBridge(FixtureRangeTransport(media: fixture.media))
            )
            engine.player.isMuted = true
            defer { engine.stop() }
            let identity = PlaybackItemIdentity(bvid: "BV1StartOffset", cid: 900_010)

            for offset in [2.5, 1.37] {
                engine.stop()
                let request = PlaybackRequest(
                    media: .dash(
                        PlaybackManifest(
                            videoRepresentations: [fixture.video],
                            audioTracks: [
                                .original(representations: [fixture.audio])
                            ]
                        )
                    ),
                    startPositionSeconds: offset
                )
                let intent = PlaybackLoadIntent()
                try await engine.load(request, identity: identity, intent: intent)
                #expect(abs(engine.player.currentTime().seconds - offset) < 0.05)
                // 时间轴就绪即位于起播位置（弹幕、字幕从这里排起），起播处的系统跳变不算用户操作。
                #expect(abs(engine.currentTimelineSnapshot.positionSeconds - offset) < 0.05)

                let outcome = await engine.beginPlayback(identity: identity, intent: intent)
                guard case .resumed(let startedPosition, _) = outcome else {
                    Issue.record("起播位置 \(offset) 未报告续播：\(outcome)")
                    return
                }
                #expect(abs(startedPosition - offset) < 0.05)
                try await waitUntilTimeControlStatus(of: engine.player, is: .playing)
                try await waitForTimeline(of: engine) { snapshot in
                    snapshot.positionSeconds > offset + 0.2
                }
            }

            // 从起播位置回到开头仍按普通 seek 工作。
            #expect(engine.requestSeek(to: .zero))
            try await waitForTimeline(of: engine) { snapshot in
                snapshot.positionSeconds < 0.3
            }
        }

        /// 没有音轨的 DASH 稿件（录屏之类）也能就绪并播放：master 只有视频 variant，不要求原声。
        @Test
        @MainActor
        func dashItemWithoutAudioTracksPlays() async throws {
            let fixture = try makeFourSecondMedia(host: "no-audio.fixture.bilivideo.com")
            let engine = makeFixtureEngine(
                bridge: makeFixtureBridge(FixtureRangeTransport(media: fixture.media))
            )
            engine.player.isMuted = true
            defer { engine.stop() }
            let identity = PlaybackItemIdentity(bvid: "BV1NoAudioFixture", cid: 900_011)
            let request = PlaybackRequest(
                media: .dash(
                    PlaybackManifest(videoRepresentations: [fixture.video], audioTracks: [])
                )
            )
            let intent = PlaybackLoadIntent()
            // 没有音轨时播放时钟靠视频渲染推进：不接显示目标的 player 会一直停在
            // WaitingToMinimizeStalls。App 里由 AVPlayerView 提供这个目标，这里用 AVPlayerLayer 代替。
            let videoLayer = AVPlayerLayer(player: engine.player)
            defer { videoLayer.player = nil }

            try await engine.load(request, identity: identity, intent: intent)
            _ = await engine.beginPlayback(identity: identity, intent: intent)

            try await waitUntilTimeControlStatus(of: engine.player, is: .playing)
            try await waitForTimeline(of: engine) { snapshot in
                snapshot.positionSeconds > 0.2
            }
        }

        /// 主阶梯（生产中是 HEVC）的 item 在就绪前失败时，同一次 load 换用回退阶梯（AVC）重建并就绪。
        ///
        /// 主阶梯用 init 被破坏的媒体模拟解码器不接受。
        @Test
        @MainActor
        func failedPrimaryLadderFallsBackOnceBeforeReady() async throws {
            let host = "ladder-fallback.fixture.bilivideo.com"
            let fixture = try makeFourSecondMedia(host: host)
            let goodVideoData = try #require(fixture.media[fixture.video.primaryURL])
            var brokenVideoData = goodVideoData
            let movie = try #require(firstTopLevelBox(named: "moov", in: brokenVideoData))
            brokenVideoData.replaceSubrange(
                (movie.offset + 8)..<(movie.offset + movie.size),
                with: Data(repeating: 0xFF, count: movie.size - 8)
            )
            let brokenURL = try #require(URL(string: "https://\(host)/broken-video"))
            let broken = try makeFixtureTrack(
                id: 120,
                kind: .video,
                codecs: "hvc1.1.6.L120.90",
                bandwidth: 100_000,
                data: brokenVideoData,
                primaryURL: brokenURL,
                videoAttributes: fixture.video.videoAttributes
            ).representation
            var media = fixture.media
            media[brokenURL] = brokenVideoData
            let transport = FixtureRangeTransport(media: media)
            let engine = makeFixtureEngine(bridge: makeFixtureBridge(transport))
            engine.player.isMuted = true
            defer { engine.stop() }
            let identity = PlaybackItemIdentity(bvid: "BV1LadderFallback", cid: 900_012)
            let request = PlaybackRequest(
                media: .dash(
                    PlaybackManifest(
                        videoRepresentations: [broken],
                        fallbackVideoRepresentations: [fixture.video],
                        audioTracks: [.original(representations: [fixture.audio])]
                    )
                )
            )

            try await engine.load(request, identity: identity, intent: PlaybackLoadIntent())

            #expect(engine.player.currentItem?.status == .readyToPlay)
            let requestedPaths = await transport.requests.map(\.url.path)
            #expect(requestedPaths.contains("/broken-video"))
            #expect(requestedPaths.contains(fixture.video.primaryURL.path))
        }

        /// 媒体索引的全部候选都失败时，短码按候选顺序写出节点类别与原因，host 与 query 不出现。
        @Test
        @MainActor
        func indexFailureCarriesDiagnosticWithoutAddresses() async throws {
            let fixture = try makeFourSecondMedia(host: "diagnostic.fixture.bilivideo.com")
            let videoData = try #require(fixture.media[fixture.video.primaryURL])
            let primary = try #require(
                URL(string: "https://upos-diagnostic.fixture.bilivideo.com/video?upsig=fixture")
            )
            let backup = try #require(
                URL(string: "https://edge-diagnostic.fixture.bilivideo.com/video?upsig=fixture")
            )
            let video = try makeFixtureTrack(
                id: 80,
                kind: .video,
                codecs: "avc1.4d400c",
                bandwidth: 100_000,
                data: videoData,
                primaryURL: primary,
                backupURLs: [backup],
                videoAttributes: fixture.video.videoAttributes
            ).representation
            let engine = makeFixtureEngine(
                bridge: makeFixtureBridge(
                    FixtureRangeTransport(media: fixture.media, failingURLs: [primary, backup])
                )
            )
            defer { engine.stop() }
            let request = PlaybackRequest(
                media: .dash(
                    PlaybackManifest(
                        videoRepresentations: [video],
                        audioTracks: [.original(representations: [fixture.audio])]
                    )
                )
            )

            let error = await #expect(throws: PlaybackPreparationError.self) {
                try await engine.load(
                    request,
                    identity: PlaybackItemIdentity(bvid: "BV1DiagnosticFixture", cid: 900_013),
                    intent: PlaybackLoadIntent()
                )
            }

            #expect(error?.diagnostic.code == "INDEX UPOS:HTTP403 EDGE:HTTP403")
            #expect(engine.currentTimelineSnapshot.state == .failed)
        }

        /// 默认音轨只有调度地址时，先读换到普通镜像的同一地址并固定为它的来源，调度地址的 302 不再让起播失败。
        @Test
        @MainActor
        func dispatchOnlyAudioStartsFromRewrittenMirror() async throws {
            let fixture = try makeFourSecondMedia(host: "dispatch.fixture.bilivideo.com")
            let audioData = try #require(fixture.media[fixture.audio.primaryURL])
            let dispatch = try #require(
                URL(
                    string: "https://upos-sz-302fixture.bilivideo.com/upgcxcode/a.m4s?upsig=fixture"
                )
            )
            let mirror = try #require(
                URL(
                    string: "https://upos-sz-mirrorali.bilivideo.com/upgcxcode/a.m4s?upsig=fixture"
                )
            )
            let audio = try makeFixtureTrack(
                id: 30_280,
                kind: .audio,
                codecs: "mp4a.40.2",
                bandwidth: 32_000,
                data: audioData,
                primaryURL: dispatch
            ).representation
            var media = fixture.media
            media[mirror] = audioData
            let transport = FixtureRangeTransport(media: media, failingURLs: [dispatch])
            let engine = makeFixtureEngine(bridge: makeFixtureBridge(transport))
            engine.player.isMuted = true
            defer { engine.stop() }
            let request = PlaybackRequest(
                media: .dash(
                    PlaybackManifest(
                        videoRepresentations: [fixture.video],
                        audioTracks: [.original(representations: [audio])]
                    )
                )
            )

            try await engine.load(
                request,
                identity: PlaybackItemIdentity(bvid: "BV1DispatchFixture", cid: 900_015),
                intent: PlaybackLoadIntent()
            )

            let requestedURLs = await transport.requests.map(\.url)
            #expect(requestedURLs.contains(mirror))
            #expect(!requestedURLs.contains(dispatch))
        }

        /// 只有 `os=mcdn` 调度地址的默认音轨跟随一跳重定向到来源策略允许的节点，之后的 Range 只发往那个节点，
        /// 不再经过调度地址（同一路媒体的字节不来自两个节点）。
        @Test
        @MainActor
        func redirectedAudioPinsResolvedNodeForLaterRanges() async throws {
            let fixture = try makeFourSecondMedia(host: "redirect.fixture.bilivideo.com")
            let audioData = try #require(fixture.media[fixture.audio.primaryURL])
            let dispatch = try #require(
                URL(
                    string:
                        "https://upos-sz-mirrorcos.fixture.bilivideo.com/upgcxcode/a.m4s?os=mcdn&upsig=fixture"
                )
            )
            let node = try #require(
                URL(string: "https://node.mcdn.fixture.bilivideo.com/upgcxcode/a.m4s?upsig=fixture")
            )
            let audio = try makeFixtureTrack(
                id: 30_280,
                kind: .audio,
                codecs: "mp4a.40.2",
                bandwidth: 32_000,
                data: audioData,
                primaryURL: dispatch
            ).representation
            var media = fixture.media
            media[node] = audioData
            let transport = FixtureRangeTransport(media: media, redirects: [dispatch: [node]])
            let engine = makeFixtureEngine(bridge: makeFixtureBridge(transport))
            engine.player.isMuted = true
            defer { engine.stop() }
            let request = PlaybackRequest(
                media: .dash(
                    PlaybackManifest(
                        videoRepresentations: [fixture.video],
                        audioTracks: [.original(representations: [audio])]
                    )
                )
            )

            try await engine.load(
                request,
                identity: PlaybackItemIdentity(bvid: "BV1RedirectFixture", cid: 900_016),
                intent: PlaybackLoadIntent()
            )

            let requestedURLs = await transport.requests.map(\.url)
            #expect(requestedURLs.filter { $0 == dispatch }.count == 1)
            #expect(requestedURLs.filter { $0 == node }.count > 1)
        }

        /// 媒体索引读取成功、之后的媒体 Range 失败时 item 在就绪前失败：短码是播放器阶段，并带上这次 loopback
        /// 会话记下的上游失败（必须在释放会话之前读出）。
        ///
        /// 依赖文档没写的系统行为：AVPlayer 对 loopback 的 502 会重试约 30 秒后才让 item 失败，所以这个测试较慢。
        @Test
        @MainActor
        func mediaFailureBeforeReadyCarriesUpstreamFailures() async throws {
            let fixture = try makeFourSecondMedia(host: "upos-media-failure.fixture.bilivideo.com")
            let engine = makeFixtureEngine(
                bridge: makeFixtureBridge(
                    FixtureRangeTransport(
                        media: fixture.media,
                        failingURLIndexRanges: [
                            fixture.video.primaryURL: fixture.video.segmentBase.index
                        ]
                    )
                )
            )
            defer { engine.stop() }
            let request = PlaybackRequest(
                media: .dash(
                    PlaybackManifest(
                        videoRepresentations: [fixture.video],
                        audioTracks: [.original(representations: [fixture.audio])]
                    )
                )
            )

            let error = await #expect(throws: PlaybackPreparationError.self) {
                try await engine.load(
                    request,
                    identity: PlaybackItemIdentity(bvid: "BV1MediaFailureFixture", cid: 900_014),
                    intent: PlaybackLoadIntent()
                )
            }

            #expect(error?.diagnostic.stage == .player)
            #expect(error?.diagnostic.details.contains(.source(.upos, .httpStatus(403))) == true)
        }

        @Test
        @MainActor
        func engineBeginPlaybackIsIntentGuardedAndRestartsOnce() async throws {
            let fixture = try makeFourSecondMedia(host: "begin-playback.fixture.bilivideo.com")
            let engine = makeFixtureEngine(
                bridge: makeFixtureBridge(FixtureRangeTransport(media: fixture.media))
            )
            engine.player.isMuted = true
            defer { engine.stop() }
            let identity = PlaybackItemIdentity(
                bvid: "BV1BeginPlaybackFixture",
                cid: 900_002
            )
            let request = PlaybackRequest(
                media: .dash(
                    PlaybackManifest(
                        videoRepresentations: [fixture.video],
                        audioTracks: [
                            .original(representations: [fixture.audio])
                        ]
                    )
                )
            )

            // 过期 intent、过期 identity 或已观察到的用户暂停都不能自动起播。
            let loadIntent = PlaybackLoadIntent()
            try await engine.load(request, identity: identity, intent: loadIntent)
            #expect(
                await engine.beginPlayback(
                    identity: identity,
                    intent: PlaybackLoadIntent()
                ) == .rejected
            )
            #expect(
                await engine.beginPlayback(
                    identity: PlaybackItemIdentity(
                        bvid: "BV1StalePlayback",
                        cid: identity.cid
                    ),
                    intent: loadIntent
                ) == .rejected
            )
            engine.pause()
            #expect(
                await engine.beginPlayback(
                    identity: identity,
                    intent: loadIntent
                ) == .rejected
            )

            // 起播前的用户 seek 同样优先于自动起播。
            engine.stop()
            let seekedIntent = PlaybackLoadIntent()
            try await engine.load(request, identity: identity, intent: seekedIntent)
            let loadedGeneration = engine.currentTimelineSnapshot.discontinuityGeneration
            #expect(engine.requestSeek(to: .milliseconds(100)))
            try await waitForTimeline(of: engine) { snapshot in
                snapshot.discontinuityGeneration > loadedGeneration
                    && abs(snapshot.positionSeconds - 0.1) < 0.05
            }
            #expect(
                await engine.beginPlayback(
                    identity: identity,
                    intent: seekedIntent
                ) == .rejected
            )

            // 同一 intent 最多起播一次。
            engine.stop()
            let playableIntent = PlaybackLoadIntent()
            try await engine.load(request, identity: identity, intent: playableIntent)
            #expect(
                await engine.beginPlayback(
                    identity: identity,
                    intent: playableIntent
                ) == .startedAtBeginning
            )
            #expect(
                await engine.beginPlayback(
                    identity: identity,
                    intent: playableIntent
                ) == .rejected
            )
            try await waitUntilTimeControlStatus(of: engine.player, is: .playing)

            // 从 playlist 起播位置续播；token 只允许一次“从头播放”，重叠调用只有一个成功。
            engine.stop()
            let resumeIntent = PlaybackLoadIntent()
            try await engine.load(
                PlaybackRequest(
                    media: request.media,
                    mediaHeaders: request.mediaHeaders,
                    startPositionSeconds: 1.37
                ),
                identity: identity,
                intent: resumeIntent
            )
            let resumeOutcome = await engine.beginPlayback(
                identity: identity,
                intent: resumeIntent
            )
            guard case .resumed(let resumedPosition, let resumeToken) = resumeOutcome else {
                Issue.record("从起播位置就绪的 item 未报告续播：\(resumeOutcome)")
                return
            }
            #expect(abs(resumedPosition - 1.37) < 0.05)
            try await waitUntilTimeControlStatus(of: engine.player, is: .playing)

            async let firstRestart = engine.restartFromBeginning(
                identity: identity,
                intent: resumeIntent,
                resumeToken: resumeToken
            )
            async let overlappingRestart = engine.restartFromBeginning(
                identity: identity,
                intent: resumeIntent,
                resumeToken: resumeToken
            )
            let restartResults = await [firstRestart, overlappingRestart]
            #expect(restartResults.filter { $0 }.count == 1)
            #expect(
                !(await engine.restartFromBeginning(
                    identity: identity,
                    intent: resumeIntent,
                    resumeToken: resumeToken
                ))
            )

            // 单集循环的重播只在停在结尾时成立：播放中拒绝，播完后回到开头继续播放。
            #expect(!(await engine.replayFromBeginning(identity: identity, intent: resumeIntent)))
            let duration = try #require(engine.currentTimelineSnapshot.durationSeconds)
            #expect(engine.requestSeek(to: .seconds(max(duration - 0.3, 0))))
            try await waitForTimeline(of: engine) { $0.state == .ended }
            #expect(
                !(await engine.replayFromBeginning(identity: identity, intent: PlaybackLoadIntent()))
            )
            #expect(await engine.replayFromBeginning(identity: identity, intent: resumeIntent))
            try await waitForTimeline(of: engine) { snapshot in
                snapshot.state == .playing && snapshot.positionSeconds < duration / 2
            }
        }
    }
}
