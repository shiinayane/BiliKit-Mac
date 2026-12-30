import BiliApplication
import BiliModels
import BiliNetworking
import Foundation
import Testing

@testable import BiliPlayback

/// 固定 HDR 档的发布契约：至多加入一个 HDR 档，有 HDR 档时每个视频档都写 `VIDEO-RANGE`、杜比视界
/// profile 8 带 `SUPPLEMENTAL-CODECS`、profile 5 以 `dvh1` 写 `CODECS` 与 PQ；HDR 档的 init 不是 HDR、
/// 缺帧率、编码与 init 不符或时间轴起点与 SDR 档不同时只丢这一档，SDR 档与字幕照常发布；SIDX 能解析
/// 但有零时长分段时同样只丢这一档。
///
/// 各视频档的 Akamai 大媒体请求在上游串行分块，音频和其他来源保持单次读取。
struct DASHBridgeHDRTests {
    @Test
    func bridgeAddsOneTaggedHDRRungBesideTheSDRLadder() async throws {
        let fixture = try HDRFixture(host: "hdr-rung.fixture.bilivideo.com")

        let master = try await fixture.prepareMaster(
            hdrVideos: [fixture.dolbyVision, fixture.pq]
        )

        #expect(master.contains("video/\(fixture.dolbyVision.id).m3u8"))
        #expect(!master.contains("video/\(fixture.pq.id).m3u8"))
        #expect(master.contains(#"SUPPLEMENTAL-CODECS="dvh1.08.06/db4h",VIDEO-RANGE=HLG"#))
        let streams = master.split(separator: "\n").filter { $0.hasPrefix("#EXT-X-STREAM-INF:") }
        #expect(streams.count == 2)
        #expect(streams.filter { $0.contains("VIDEO-RANGE=SDR") }.count == 1)
        #expect(master.contains("TYPE=SUBTITLES"))
    }

    @Test
    func dolbyVisionProfile5IsPublishedAsPQUnderItsOwnCodec() async throws {
        let fixture = try HDRFixture(host: "hdr-profile5.fixture.bilivideo.com")

        let master = try await fixture.prepareMaster(hdrVideos: [fixture.profile5, fixture.pq])

        let lines = master.split(separator: "\n").map(String.init)
        let stream = try #require(
            lines.firstIndex { $0.hasSuffix("video/\(fixture.profile5.id).m3u8") }
        )
        #expect(lines[stream - 1].contains(#"CODECS="dvh1.05.06,"#))
        #expect(lines[stream - 1].contains("VIDEO-RANGE=PQ"))
        #expect(!master.contains("SUPPLEMENTAL-CODECS"))
        #expect(!master.contains("video/\(fixture.pq.id).m3u8"))
    }

    /// playurl 把 profile 5 标成普通 HEVC 时，照抄进 master 的 `CODECS` 与码流不符，这一档不发布。
    @Test
    func dolbyVisionProfile5LabeledAsHEVCIsSkippedForTheNextCandidate() async throws {
        let fixture = try HDRFixture(host: "hdr-profile5-mislabeled.fixture.bilivideo.com")

        let master = try await fixture.prepareMaster(
            hdrVideos: [fixture.profile5LabeledHEVC, fixture.pq]
        )

        #expect(!master.contains("video/\(fixture.profile5LabeledHEVC.id)"))
        #expect(master.contains("video/\(fixture.pq.id).m3u8"))
    }

    /// 验证分块只依赖最终来源、媒体类型与请求区间，不依赖视频档位。
    enum RangeCase: CaseIterable, Sendable {
        case trueColor, exactThreshold, includesInitialization, otherCDN, dolbyVision,
            sdr, audio
    }

    /// SIDX 重定向后的主机决定是否分块；AVPlayer 始终收到自己请求的一个闭区间。
    @Test(.serialized, arguments: RangeCase.allCases)
    func onlyLargeAkamaiVideoMediaUsesSerialRanges(_ scenario: RangeCase) async throws {
        let fixture = try HDRFixture(
            host: scenario == .otherCDN ? "upos-test.akamaized.net" : "hdr.fixture.bilivideo.com"
        )
        let hdr = scenario == .dolbyVision ? fixture.dolbyVision : fixture.pq
        let track =
            switch scenario {
            case .sdr: fixture.sdr
            case .audio: fixture.audio
            default: hdr
            }
        let source = try #require(
            URL(
                string: scenario == .otherCDN
                    ? "https://edge.fixture.bilivideo.com/media"
                    : "https://upos-edge.akamaized.net/media"
            )
        )
        var media = fixture.media
        var data = try #require(media[track.primaryURL])
        let start =
            scenario == .includesInitialization ? 0 : Int(track.segmentBase.index.endInclusive) + 1
        let threshold = 10 * 1_024 * 1_024
        let length =
            switch scenario {
            case .trueColor: 2 * Self.block + 3
            case .exactThreshold: threshold
            case .dolbyVision: 2 * Self.block
            default: threshold + 1
            }
        data.append(Data(repeating: 0x47, count: Self.block))
        data.append(Data(repeating: 0x89, count: length - Self.block))
        media[source] = data
        let transport = FixtureRangeTransport(
            media: media,
            redirects: [track.primaryURL: [source]]
        )
        let prepared = try await fixture.prepare(transport, hdrVideos: [hdr])
        defer { prepared.stop() }
        let before = await transport.requests.count
        let path = track.kind == .audio ? "media/audio/0" : "media/video"
        let url = prepared.url.deletingLastPathComponent().appending(
            path: "\(path)/\(track.id).mp4"
        )
        var request = URLRequest(url: url)
        let end = start + length - 1
        let range = "bytes=\(start)-\(end)"
        request.setValue(range, forHTTPHeaderField: "Range")

        let (body, response) = try await URLSession.shared.data(for: request)

        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 206)
        #expect(
            http.value(forHTTPHeaderField: "Content-Range") == "bytes \(start)-\(end)/\(data.count)"
        )
        #expect(http.expectedContentLength == Int64(length))
        #expect(body == data.subdata(in: start..<(end + 1)))
        let requests = await transport.requests.dropFirst(before)
        let first = "bytes=\(start)-\(start + Self.block - 1)"
        let expected =
            switch scenario {
            case .trueColor:
                [
                    first,
                    "bytes=\(start + Self.block)-\(start + 2 * Self.block - 1)",
                    "bytes=\(start + 2 * Self.block)-\(end)"
                ]
            case .sdr, .dolbyVision:
                [first, "bytes=\(start + Self.block)-\(end)"]
            default: [range]
            }
        #expect(requests.map { $0.headers["Range"] } == expected)
        #expect(requests.allSatisfy { $0.url == source })
    }

    /// 用外部可见的上游请求边界验证每个完整块与尾块。
    private static let block = 8 * 1_024 * 1_024

    /// 第二块失败或下游断开都必须终止整个响应，不能补发 502 或继续第三块。
    @Test(.serialized, .timeLimit(.minutes(1)), arguments: [false, true])
    func interruptedRangeStopsAtTheCurrentBlock(downstreamCloses: Bool) async throws {
        let fixture = try HDRFixture(host: "upos-hdr.akamaized.net")
        let track = fixture.pq
        let source = track.primaryURL
        var media = fixture.media
        var data = try #require(media[source])
        let start = data.count
        data.append(Data(repeating: 0x47, count: 2 * Self.block + 1))
        media[source] = data
        let second = "bytes=\(start + Self.block)-\(start + 2 * Self.block - 1)"
        let transport = FixtureRangeTransport(
            media: media,
            failingRangeHeaders: downstreamCloses ? [:] : [source: [second]],
            blockingRangeHeaders: downstreamCloses ? [source: [second]] : [:]
        )
        let prepared = try await fixture.prepare(transport, hdrVideos: [track])
        defer { prepared.stop() }
        let before = await transport.requests.count
        let url = prepared.url.deletingLastPathComponent().appending(
            path: "media/video/\(track.id).mp4"
        )
        let port = try #require(url.port)
        let client = try RawLoopbackClient(port: port)
        defer { client.cancel() }
        try await client.connect()
        try await client.send(
            Data(
                ("GET \(url.path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\n"
                    + "Range: bytes=\(start)-\r\n\r\n").utf8
            )
        )

        // 同时读取第一块，避免本地 TCP 背压挡住第二个请求。
        async let received = client.receiveUntilClosed()
        if downstreamCloses {
            await transport.waitForBlockedRequest()
            client.cancel()
            await transport.waitForCancelledBlockedRequests(1)
        }
        let response = await received
        #expect(response.starts(with: Data("HTTP/1.1 206".utf8)))
        if !downstreamCloses {
            let separator = try #require(response.range(of: Data("\r\n\r\n".utf8)))
            #expect(response[separator.upperBound...].count == Self.block)
        }
        let ranges = await transport.requests.dropFirst(before).map { $0.headers["Range"] }
        #expect(ranges == ["bytes=\(start)-\(start + Self.block - 1)", second])
    }

    enum Failure: String, CaseIterable, Sendable {
        case sdrInitialization
        case missingFrameRate
        case shiftedTimeline
        case zeroDurationSegment
    }

    @Test(arguments: Failure.allCases)
    func failedHDRRungIsDroppedWithoutAffectingSDROrSubtitles(_ failure: Failure) async throws {
        let fixture = try HDRFixture(
            host: "hdr-\(failure.rawValue).fixture.bilivideo.com",
            failure: failure
        )

        let master = try await fixture.prepareMaster(hdrVideos: [fixture.dolbyVision])

        #expect(!master.contains("video/\(fixture.dolbyVision.id)"))
        #expect(!master.contains("VIDEO-RANGE"))
        #expect(master.contains("video/\(fixture.sdr.id).m3u8"))
        #expect(master.contains("TYPE=SUBTITLES"))
    }

    /// 一档 SDR（fixture AVC）加 HDR 候选（杜比视界 8.4、HDR 真彩、杜比视界 5 及其编码标错的副本），
    /// HDR 档的 init 是合成的。
    private struct HDRFixture {
        let sdr: MediaRepresentation
        let audio: MediaRepresentation
        let dolbyVision: MediaRepresentation
        let pq: MediaRepresentation
        let profile5: MediaRepresentation
        let profile5LabeledHEVC: MediaRepresentation
        let media: [URL: Data]

        init(host: String, failure: Failure? = nil) throws {
            let base = try makeFourSecondMedia(host: host)
            let baseVideo = try #require(base.media[base.video.primaryURL])
            let dolbyVisionInit =
                failure == .sdrInitialization
                ? makeHEVCInitialization(transfer: 1)
                : makeHEVCInitialization(
                    transfer: 18,
                    dolbyVision: DolbyVisionFixture(profile: 8, level: 6, compatibilityID: 4)
                )
            var dolbyVisionData = try replacingInitialization(in: baseVideo, with: dolbyVisionInit)
            if failure == .shiftedTimeline {
                dolbyVisionData = try shiftingTimelineOrigin(of: dolbyVisionData)
            }
            if failure == .zeroDurationSegment {
                dolbyVisionData = try zeroingFirstSegmentDuration(of: dolbyVisionData)
            }
            let pqData = try replacingInitialization(in: baseVideo, with: makeHEVCInitialization())
            let dolbyVisionURL = try #require(URL(string: "https://\(host)/dolby-vision"))
            let pqURL = try #require(URL(string: "https://\(host)/pq"))
            let frameRate: Double? = failure == .missingFrameRate ? nil : 24
            sdr = base.video
            audio = base.audio
            dolbyVision = try makeFixtureTrack(
                id: 126,
                kind: .video,
                codecs: "hvc1.2.4.L150.90",
                bandwidth: 200_000,
                data: dolbyVisionData,
                primaryURL: dolbyVisionURL,
                videoAttributes: VideoRepresentationAttributes(
                    width: 256,
                    height: 144,
                    frameRate: frameRate
                )
            ).representation
            pq = try makeFixtureTrack(
                id: 125,
                kind: .video,
                codecs: "hvc1.2.4.L150.90",
                bandwidth: 200_000,
                data: pqData,
                primaryURL: pqURL,
                videoAttributes: VideoRepresentationAttributes(
                    width: 256,
                    height: 144,
                    frameRate: 24
                )
            ).representation
            let profile5Data = try replacingInitialization(
                in: baseVideo,
                with: makeHEVCInitialization(
                    sampleEntry: "dvh1",
                    transfer: nil,
                    dolbyVision: DolbyVisionFixture(profile: 5, level: 6, compatibilityID: 0)
                )
            )
            let profile5URL = try #require(URL(string: "https://\(host)/profile5"))
            let profile5Track = { (id: Int, codecs: String) in
                try makeFixtureTrack(
                    id: id,
                    kind: .video,
                    codecs: codecs,
                    bandwidth: 200_000,
                    data: profile5Data,
                    primaryURL: profile5URL,
                    videoAttributes: VideoRepresentationAttributes(
                        width: 256,
                        height: 144,
                        frameRate: 24
                    )
                ).representation
            }
            profile5 = try profile5Track(127, "dvh1.05.06")
            profile5LabeledHEVC = try profile5Track(128, "hev1.1.6.L153.90")
            var media = base.media
            media[dolbyVisionURL] = dolbyVisionData
            media[pqURL] = pqData
            media[profile5URL] = profile5Data
            self.media = media
        }

        func prepareMaster(hdrVideos: [MediaRepresentation]) async throws -> String {
            let prepared = try await prepare(
                FixtureRangeTransport(media: media),
                hdrVideos: hdrVideos
            )
            defer { prepared.stop() }
            return try await fetchText(prepared.url)
        }

        func prepare(
            _ transport: FixtureRangeTransport,
            hdrVideos: [MediaRepresentation]
        ) async throws -> PreparedPlaybackAsset {
            try await makeFixtureBridge(transport).prepare(
                videos: [sdr],
                hdrVideos: hdrVideos,
                audioTracks: [makeSelectedAudioTrack(representation: audio)],
                headers: [:],
                subtitleSource: NativeSubtitleSource(
                    useCase: SubtitleUseCase(
                        repository: FixtureSubtitleRepository(
                            catalog: .tracks([
                                SubtitleTrack(
                                    id: "standard-zh",
                                    languageCode: "zh",
                                    displayName: "中文",
                                    kind: .standard
                                )
                            ])
                        ),
                        reportAuthenticationInvalidation: {}
                    ),
                    identity: PlaybackItemIdentity(bvid: "BV1HDRFixture", cid: 900_020)
                )
            )
        }
    }
}
