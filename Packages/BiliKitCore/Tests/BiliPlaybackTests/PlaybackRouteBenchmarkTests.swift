import BiliModels
import BiliNetworking
import Foundation
import Testing

@testable import BiliPlayback

/// 线路改写只替换 bilivideo 主机并逐字保留签名，测速只用有界的 SIDX 分段探测候选线路。
///
/// 覆盖 `BilivideoRoute` 的主机替换、`PlaybackSourceOrdering` 的候选顺序（手动线路只加在最前且不改音频，
/// 类别偏好稳定分区）、`PlaybackDispatchOrdering` 把 P2P 节点、代理地址与调度地址依次排到最后、没有普通地址时先补一个
/// 可用的镜像地址，以及 `BilivideoRouteBenchmark` 的候选池与请求预算、重复测速的平均与成功计数，
/// SIDX 布局或完整长度对不上的候选判为不可用。
@Suite(.timeLimit(.minutes(1)))
struct PlaybackRouteBenchmarkTests {
    @Test
    func routeReplacementKeepsSignedSuffixByteForByte() throws {
        let source = try #require(
            URL(
                string:
                    "https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/a%2Fb.m4s?deadline=1&token=a%2Bb%2Fz&n=hello+world"
            )
        )

        let result = try #require(
            BilivideoRoute.tencentOverseas.replacingHost(in: source)
        )

        #expect(result.host == BilivideoRoute.tencentOverseas.host)
        #expect(
            result.absoluteString
                == "https://upos-sz-mirrorcosov.bilivideo.com/upgcxcode/a%2Fb.m4s?deadline=1&token=a%2Bb%2Fz&n=hello+world"
        )
    }

    @Test
    func routeReplacementRejectsAkamaiTemplate() throws {
        let source = try #require(
            URL(
                string: "https://upos-hz-mirrorakam.akamaized.net/video.m4s?hdnts=secret"
            )
        )
        #expect(BilivideoRoute.tencentMainland.replacingHost(in: source) == nil)
    }

    @Test
    func manualRouteAddsExperimentalFirstAndKeepsOriginalCandidatesExact() throws {
        let original = try makeRepresentation(includesAkamai: true)
        let result = PlaybackSourceOrdering.applying(
            .experimentalBilivideoRoute(.tencentOverseas),
            to: original
        )

        #expect(result.primaryURL.host == BilivideoRoute.tencentOverseas.host)
        #expect(Array(result.urlCandidates.dropFirst()) == original.urlCandidates)
        #expect(result.primaryURL.path == original.primaryURL.path)
        #expect(result.primaryURL.query == original.primaryURL.query)
    }

    /// 手动线路不拿 P2P 节点或 proxy-tf 代理地址当模板：它们的路径换到镜像上无效，改用其后的源站地址。
    @Test(arguments: [
        "https://xy1x2x3x4xy.mcdn.bilivideo.cn/v1/resource/v.m4s?upsig=p",
        "https://proxy-tf-all-ws.bilivideo.com/?url=https%3A%2F%2Fxy1x2x3x4xy.mcdn.bilivideo.cn%3A4483%2Fv"
    ])
    func manualRouteSkipsNodeAndProxyAsTemplate(skipped: String) throws {
        let p2p = try #require(URL(string: skipped))
        let mirror = try #require(
            URL(string: "https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/v.m4s?upsig=b")
        )
        let original = try makeRepresentation()
        let representation = MediaRepresentation(
            id: original.id,
            kind: .video,
            codecs: original.codecs,
            mimeType: original.mimeType,
            bandwidth: original.bandwidth,
            videoAttributes: original.videoAttributes,
            primaryURL: p2p,
            backupURLs: [mirror],
            segmentBase: original.segmentBase
        )

        let result = PlaybackSourceOrdering.applying(
            .experimentalBilivideoRoute(.tencentOverseas),
            to: representation
        )

        #expect(result.primaryURL == BilivideoRoute.tencentOverseas.replacingHost(in: mirror))
        #expect(Array(result.urlCandidates.dropFirst()) == [p2p, mirror])
    }

    @Test
    func manualRouteDoesNotChangeAudio() throws {
        let video = try makeRepresentation(includesAkamai: true)
        let audio = MediaRepresentation(
            id: video.id,
            kind: .audio,
            codecs: video.codecs,
            mimeType: video.mimeType,
            bandwidth: video.bandwidth,
            videoAttributes: nil,
            primaryURL: video.primaryURL,
            backupURLs: video.backupURLs,
            segmentBase: video.segmentBase
        )
        #expect(
            PlaybackSourceOrdering.applying(
                .experimentalBilivideoRoute(.huaweiMainland),
                to: audio
            ) == audio
        )
    }

    @Test
    func serverDefaultAndMissingCategoryKeepExactCandidateOrder() throws {
        let original = try makeRepresentation()
        #expect(
            PlaybackSourceOrdering.applying(.serverDefault, to: original)
                == original
        )
        #expect(
            PlaybackSourceOrdering.applying(.category(.akamai), to: original)
                == original
        )
    }

    @Test
    func originalCategoryPreferenceUsesStablePartition() throws {
        let original = try makeRepresentation(includesAkamai: true)
        let result = PlaybackSourceOrdering.applying(
            .category(.akamai),
            to: original
        )
        #expect(result.urlCandidates.last == original.primaryURL)
        #expect(Set(result.urlCandidates) == Set(original.urlCandidates))
    }

    /// B 站主机族的普通地址在前、陌生的第三方主机其次，P2P 节点、proxy-tf 代理地址与调度地址依次按原序排到最后、
    /// 不丢弃；没有 B 站主机族的普通地址时，能换成普通镜像的那条先插一个镜像地址（签名逐字保留，排在陌生主机之前），
    /// 换了 host 仍是调度地址（`os=mcdn` 在签名里，不能去掉）时不插。
    @Test(
        arguments: [
            (
                [
                    "https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/v.m4s?os=mcdn&upsig=a",
                    "https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/v.m4s?os=bcache&upsig=b",
                    "https://upos-hz-mirrorakam.akamaized.net/upgcxcode/v.m4s?hdnts=c"
                ],
                [
                    "https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/v.m4s?os=bcache&upsig=b",
                    "https://upos-hz-mirrorakam.akamaized.net/upgcxcode/v.m4s?hdnts=c",
                    "https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/v.m4s?os=mcdn&upsig=a"
                ]
            ),
            (
                ["https://upos-sz-302fixture.bilivideo.com/upgcxcode/v.m4s?os=upos&upsig=a%2Fb"],
                [
                    "https://upos-sz-mirrorali.bilivideo.com/upgcxcode/v.m4s?os=upos&upsig=a%2Fb",
                    "https://upos-sz-302fixture.bilivideo.com/upgcxcode/v.m4s?os=upos&upsig=a%2Fb"
                ]
            ),
            (
                ["https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/v.m4s?os=mcdn&upsig=a"],
                ["https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/v.m4s?os=mcdn&upsig=a"]
            ),
            (
                [
                    "https://upos-sz-302fixture.bilivideo.com/upgcxcode/v.m4s?os=upos&upsig=a",
                    "https://proxy-tf-all-ws.bilivideo.com/?url=https%3A%2F%2Fxy1x2x3x4xy.mcdn.bilivideo.cn%3A4483%2Fv",
                    "https://xy1x2x3x4xy.mcdn.bilivideo.cn/upgcxcode/v.m4s?upsig=p",
                    "https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/v.m4s?os=bcache&upsig=b"
                ],
                [
                    "https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/v.m4s?os=bcache&upsig=b",
                    "https://xy1x2x3x4xy.mcdn.bilivideo.cn/upgcxcode/v.m4s?upsig=p",
                    "https://proxy-tf-all-ws.bilivideo.com/?url=https%3A%2F%2Fxy1x2x3x4xy.mcdn.bilivideo.cn%3A4483%2Fv",
                    "https://upos-sz-302fixture.bilivideo.com/upgcxcode/v.m4s?os=upos&upsig=a"
                ]
            ),
            (
                [
                    "https://proxy-tf-all-ws.bilivideo.com/?url=https%3A%2F%2Fxy1x2x3x4xy.mcdn.bilivideo.cn%3A4483%2Fv",
                    "https://upos-sz-302fixture.bilivideo.com/upgcxcode/v.m4s?os=upos&upsig=a"
                ],
                [
                    "https://upos-sz-mirrorali.bilivideo.com/upgcxcode/v.m4s?os=upos&upsig=a",
                    "https://proxy-tf-all-ws.bilivideo.com/?url=https%3A%2F%2Fxy1x2x3x4xy.mcdn.bilivideo.cn%3A4483%2Fv",
                    "https://upos-sz-302fixture.bilivideo.com/upgcxcode/v.m4s?os=upos&upsig=a"
                ]
            ),
            (
                [
                    "https://proxy-tf-all-ws.bilivideo.com/?url=https%3A%2F%2Fx.mcdn.bilivideo.cn%3A4483%2Fupgcxcode%2Fv.m4s"
                ],
                [
                    "https://upos-sz-mirrorali.bilivideo.com/upgcxcode/v.m4s",
                    "https://proxy-tf-all-ws.bilivideo.com/?url=https%3A%2F%2Fx.mcdn.bilivideo.cn%3A4483%2Fupgcxcode%2Fv.m4s"
                ]
            ),
            (
                [
                    "https://upos-sz-302fixture.bilivideo.com/upgcxcode/v.m4s?os=upos&upsig=a",
                    "https://proxy-tf-all-ws.bilivideo.com/upgcxcode/v.m4s?upsig=m"
                ],
                [
                    "https://proxy-tf-all-ws.bilivideo.com/upgcxcode/v.m4s?upsig=m",
                    "https://upos-sz-302fixture.bilivideo.com/upgcxcode/v.m4s?os=upos&upsig=a"
                ]
            ),
            (
                ["https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/v.m4s?os=bcache&upsig=b"],
                ["https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/v.m4s?os=bcache&upsig=b"]
            ),
            (
                [
                    "https://edge.cdn.example/upgcxcode/v.m4s?upsig=e",
                    "https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/v.m4s?os=bcache&upsig=b"
                ],
                [
                    "https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/v.m4s?os=bcache&upsig=b",
                    "https://edge.cdn.example/upgcxcode/v.m4s?upsig=e"
                ]
            ),
            (
                [
                    "https://edge.cdn.example/upgcxcode/v.m4s?upsig=e",
                    "https://upos-sz-302fixture.bilivideo.com/upgcxcode/v.m4s?os=upos&upsig=a"
                ],
                [
                    "https://upos-sz-mirrorali.bilivideo.com/upgcxcode/v.m4s?os=upos&upsig=a",
                    "https://edge.cdn.example/upgcxcode/v.m4s?upsig=e",
                    "https://upos-sz-302fixture.bilivideo.com/upgcxcode/v.m4s?os=upos&upsig=a"
                ]
            )
        ] as [([String], [String])]
    )
    func dispatchCandidatesMoveLastAndGainMirrorWhenAlone(
        candidates: [String],
        expected: [String]
    ) throws {
        let result = PlaybackDispatchOrdering.ordered(
            try candidates.map { try #require(URL(string: $0)) }
        )
        #expect(result.map(\.absoluteString) == expected)
    }

    @Test
    func unifiedPoolUsesOriginalAkamaiAndGeneratesOnlyBilivideoRoutes() async throws {
        let fetcher = RouteBenchmarkRangeFetcher()
        let runner = BilivideoRouteBenchmark(rangeFetcher: fetcher)
        let representation = try makeRepresentation(includesAkamai: true)

        let results = try await runner.benchmarkUnifiedPool(
            template: representation,
            headers: [:]
        )
        let calls = await fetcher.calls

        let candidateCount = PlaybackRouteTarget.allCases.count
        #expect(results.count == candidateCount)
        #expect(calls.count == 1 + candidateCount * 4)
        #expect(calls[0].host == "upos-sz-mirrordefault.bilivideo.com")
        #expect(calls[1..<5].allSatisfy { $0.host == "upos-hz-mirrorakam.akamaized.net" })
        #expect(calls.dropFirst(5).allSatisfy { $0.host.hasSuffix(".bilivideo.com") })
        #expect(
            calls.dropFirst().allSatisfy {
                $0.host != "upos-sz-mirrordefault.bilivideo.com"
            }
        )
    }

    @Test
    func repeatedBenchmarkAveragesSuccessfulThroughputAndExpandsProgress() async throws {
        let fetcher = RouteBenchmarkRangeFetcher(mediaDurationsByRun: [1, 1, 3, 3])
        let progress = RouteBenchmarkProgressRecorder()
        let runner = BilivideoRouteBenchmark(rangeFetcher: fetcher)
        let repetitions = 2

        let results = try await runner.benchmarkUnifiedPool(
            template: makeRepresentation(includesAkamai: true),
            headers: [:],
            repetitions: repetitions
        ) { completed, total in
            await progress.record(completed: completed, total: total)
        }

        let candidateCount = PlaybackRouteTarget.allCases.count
        let mediaBits = Double(4 * 1_024 * 1_024) * 8
        let expectedAverage = 2 / (1 / (mediaBits / 1) + 1 / (mediaBits / 3))
        #expect(await fetcher.calls.count == repetitions * (1 + candidateCount * 4))
        #expect(
            await progress.latest == (candidateCount * repetitions, candidateCount * repetitions)
        )
        #expect(
            results.allSatisfy { result in
                result.successfulRuns == repetitions
                    && result.totalRuns == repetitions
                    && abs((result.effectiveBitsPerSecond ?? 0) - expectedAverage) < 0.001
            }
        )
    }

    @Test
    func failedRoundIsExcludedFromAverageButKeptInSuccessCount() async throws {
        let akamaiHost = "upos-hz-mirrorakam.akamaized.net"
        let fetcher = RouteBenchmarkRangeFetcher(
            mediaDurationsByRun: [1, 1, 2, 2, 3, 3],
            failedMediaRun: (host: akamaiHost, index: 2)
        )
        let results = try await BilivideoRouteBenchmark(rangeFetcher: fetcher)
            .benchmarkUnifiedPool(
                template: makeRepresentation(includesAkamai: true),
                headers: [:],
                repetitions: 3
            )
        let result = try #require(results.first(where: { $0.target == .serverAkamai }))
        let mediaBits = Double(4 * 1_024 * 1_024) * 8

        #expect(result.successfulRuns == 2)
        #expect(result.totalRuns == 3)
        #expect(
            abs(
                (result.effectiveBitsPerSecond ?? 0) - 2
                    / (1 / (mediaBits / 1) + 1 / (mediaBits / 3))
            )
                < 0.001
        )
    }

    @Test
    func unsupportedRepetitionCountFailsBeforeNetwork() async throws {
        let fetcher = RouteBenchmarkRangeFetcher()
        let runner = BilivideoRouteBenchmark(rangeFetcher: fetcher)

        await #expect(throws: BilivideoRouteBenchmarkError.invalidRepetitionCount(4)) {
            try await runner.benchmarkUnifiedPool(
                template: makeRepresentation(includesAkamai: true),
                headers: [:],
                repetitions: 4
            )
        }
        #expect(await fetcher.calls.isEmpty)
    }

    @Test
    func probeUsesSpreadWholeSIDXReferencesWithoutExceedingTenMiB() async throws {
        let completeLength: Int64 = 20_000_000
        let fetcher = RouteBenchmarkRangeFetcher(completeLength: completeLength)
        let runner = BilivideoRouteBenchmark(rangeFetcher: fetcher)

        let results = try await runner.benchmarkUnifiedPool(
            template: makeRepresentation(includesAkamai: true),
            headers: [:]
        )
        let calls = await fetcher.calls
        let mediaCalls = calls.filter { $0.range.start >= 108 }
        let expectedMediaRanges = [
            try HTTPByteRange(start: 108, endInclusive: 4_194_411),
            try HTTPByteRange(start: 8_388_716, endInclusive: 12_583_019)
        ]

        #expect(results.allSatisfy { $0.succeeded })
        #expect(
            mediaCalls.allSatisfy {
                expectedMediaRanges.contains($0.range)
                    && $0.range.length <= BilivideoRouteBenchmark.maximumMediaProbeBytes
            }
        )
        for candidateIndex in PlaybackRouteTarget.allCases.indices {
            let candidateStart = 1 + candidateIndex * 4
            let bodyCalls = calls[(candidateStart + 1)..<(candidateStart + 4)]
            #expect(
                bodyCalls.map(\.range.length).reduce(0, +)
                    <= BilivideoRouteBenchmark.maximumMediaProbeBytes
            )
        }
        #expect(calls.allSatisfy { $0.range.endInclusive < completeLength })
    }

    @Test
    func candidateWithDifferentParsedSIDXLayoutIsUnavailableBeforeMediaRequests() async throws {
        let mismatchedHost = BilivideoRoute.huaweiMainlandB.host
        let fetcher = RouteBenchmarkRangeFetcher(mismatchedIndexHost: mismatchedHost)
        let runner = BilivideoRouteBenchmark(rangeFetcher: fetcher)

        let results = try await runner.benchmarkUnifiedPool(
            template: makeRepresentation(includesAkamai: true),
            headers: [:]
        )
        let mismatched = results.first(where: {
            $0.target == .bilivideo(.huaweiMainlandB)
        })
        let mismatchedCalls = await fetcher.calls.filter { $0.host == mismatchedHost }
        let expectedIndexRange = try HTTPByteRange(start: 40, endInclusive: 107)

        #expect(mismatched?.succeeded == false)
        #expect(mismatchedCalls.count == 1)
        #expect(mismatchedCalls.first?.range == expectedIndexRange)
    }

    @Test(arguments: [false, true])
    func candidateWithDriftingCompleteLengthIsUnavailable(
        mismatchOnlyForMedia: Bool
    ) async throws {
        let mismatchedHost = BilivideoRoute.huaweiMainlandB.host
        let fetcher = RouteBenchmarkRangeFetcher(
            mismatchedCompleteLengthHost: mismatchedHost,
            mismatchOnlyForMedia: mismatchOnlyForMedia
        )

        let results = try await BilivideoRouteBenchmark(rangeFetcher: fetcher)
            .benchmarkUnifiedPool(
                template: makeRepresentation(includesAkamai: true),
                headers: [:]
            )
        let result = results.first {
            $0.target == .bilivideo(.huaweiMainlandB)
        }
        let calls = await fetcher.calls.filter { $0.host == mismatchedHost }

        #expect(result?.succeeded == false)
        #expect(calls.count == (mismatchOnlyForMedia ? 3 : 2))
    }

    @Test
    func oversizedIndexIsRejectedBeforeAnyNetworkRequest() async throws {
        let fetcher = RouteBenchmarkRangeFetcher()
        let runner = BilivideoRouteBenchmark(rangeFetcher: fetcher)
        let base = try makeRepresentation(includesAkamai: true)
        let oversized = MediaRepresentation(
            id: base.id,
            kind: base.kind,
            codecs: base.codecs,
            mimeType: base.mimeType,
            bandwidth: base.bandwidth,
            videoAttributes: base.videoAttributes,
            primaryURL: base.primaryURL,
            backupURLs: base.backupURLs,
            segmentBase: SegmentBase(
                initialization: try MediaByteRange(start: 0, endInclusive: 39),
                index: try MediaByteRange(
                    start: 40,
                    endInclusive: 40
                        + Int64(BilivideoRouteBenchmark.maximumIndexBytes)
                )
            )
        )

        await #expect(throws: BilivideoRouteBenchmarkError.invalidProbeRange) {
            try await runner.benchmarkUnifiedPool(template: oversized, headers: [:])
        }
        #expect(await fetcher.calls.isEmpty)
    }

    private func makeRepresentation(includesAkamai: Bool = false) throws -> MediaRepresentation {
        let akamai = try #require(
            URL(string: "https://upos-hz-mirrorakam.akamaized.net/video.m4s?hdnts=original")
        )
        return MediaRepresentation(
            id: 80,
            kind: .video,
            codecs: "avc1.640028",
            mimeType: "video/mp4",
            bandwidth: 8_000_000,
            videoAttributes: try VideoRepresentationAttributes(
                width: 1_920,
                height: 1_080,
                frameRate: 60
            ),
            primaryURL: try #require(
                URL(
                    string:
                        "https://upos-sz-mirrordefault.bilivideo.com/video.m4s?token=original"
                )
            ),
            backupURLs: includesAkamai ? [akamai] : [],
            segmentBase: SegmentBase(
                initialization: try MediaByteRange(start: 0, endInclusive: 39),
                index: try MediaByteRange(start: 40, endInclusive: 107)
            )
        )
    }
}

private actor RouteBenchmarkRangeFetcher: HTTPBoundedRangeFetching {
    private static let indexBody: Data = {
        let hexadecimal =
            "00000044736964780000000000000001000003e8000000000000000000000003"
            + "00400000000007d0900000000040000000000bb81000000a"
            + "0040000000000fa01000000a"
        return Data(
            stride(from: 0, to: hexadecimal.count, by: 2).compactMap { offset in
                let start = hexadecimal.index(hexadecimal.startIndex, offsetBy: offset)
                let end = hexadecimal.index(start, offsetBy: 2)
                return UInt8(hexadecimal[start..<end], radix: 16)
            }
        )
    }()

    struct Call: Sendable {
        let host: String
        let range: HTTPByteRange
    }

    private(set) var calls: [Call] = []
    private let completeLength: Int64
    private let mismatchedIndexHost: String?
    private let mismatchedCompleteLengthHost: String?
    private let mismatchOnlyForMedia: Bool
    private let mediaDurationsByRun: [Double]?
    private let failedMediaRun: (host: String, index: Int)?
    private var mediaRequestCounts: [String: Int] = [:]

    init(
        completeLength: Int64 = 32 * 1_024 * 1_024,
        mismatchedIndexHost: String? = nil,
        mismatchedCompleteLengthHost: String? = nil,
        mismatchOnlyForMedia: Bool = false,
        mediaDurationsByRun: [Double]? = nil,
        failedMediaRun: (host: String, index: Int)? = nil
    ) {
        self.completeLength = completeLength
        self.mismatchedIndexHost = mismatchedIndexHost
        self.mismatchedCompleteLengthHost = mismatchedCompleteLengthHost
        self.mismatchOnlyForMedia = mismatchOnlyForMedia
        self.mediaDurationsByRun = mediaDurationsByRun
        self.failedMediaRun = failedMediaRun
    }

    func fetch(
        from url: URL,
        range: HTTPByteRange,
        headers: [String: String],
        collectBody: Bool
    ) async throws -> HTTPBoundedRangeResult {
        let host = url.host ?? ""
        calls.append(Call(host: host, range: range))
        let isMedia = range.start >= 108
        let routeIndex =
            BilivideoRoute.allCases.firstIndex(where: {
                $0.host == host
            }) ?? 0
        let requestDuration: Double
        if isMedia, let mediaDurationsByRun, !mediaDurationsByRun.isEmpty {
            let runIndex = mediaRequestCounts[host, default: 0]
            mediaRequestCounts[host] = runIndex + 1
            if failedMediaRun?.host == host, failedMediaRun?.index == runIndex {
                throw RouteBenchmarkFixtureError.failedRound
            }
            requestDuration = mediaDurationsByRun[min(runIndex, mediaDurationsByRun.count - 1)]
        } else {
            requestDuration =
                Double(
                    BilivideoRoute.allCases.count - routeIndex
                ) / 10
        }
        var body = Self.indexBody
        if collectBody, host == mismatchedIndexHost {
            body[19] = 0xe9
        }
        let responseCompleteLength =
            host == mismatchedCompleteLengthHost
                && !collectBody
                && (isMedia || !mismatchOnlyForMedia)
            ? completeLength + 1 : completeLength
        return HTTPBoundedRangeResult(
            contentRange: try HTTPContentRange(
                start: range.start,
                endInclusive: range.endInclusive,
                completeLength: responseCompleteLength
            ),
            body: collectBody ? body : nil,
            byteCount: range.length,
            requestDurationSeconds: requestDuration
        )
    }
}

private enum RouteBenchmarkFixtureError: Error {
    case failedRound
}

private actor RouteBenchmarkProgressRecorder {
    private(set) var latest = (0, 0)

    func record(completed: Int, total: Int) {
        latest = (completed, total)
    }
}

extension BilivideoRouteBenchmark {
    /// 用同一模板作为 `repetitions` 个样本测一轮；只是测试里构造样本数组的简写。
    fileprivate func benchmarkUnifiedPool(
        template: MediaRepresentation,
        headers: [String: String],
        repetitions: Int = 1,
        progress: @escaping @Sendable (Int, Int) async -> Void = { _, _ in }
    ) async throws -> [PlaybackRouteMeasurement] {
        try await benchmarkUnifiedPool(
            samples: Array(
                repeating: PlaybackRouteBenchmarkSample(template: template, headers: headers),
                count: repetitions
            ),
            progress: progress
        )
    }
}
