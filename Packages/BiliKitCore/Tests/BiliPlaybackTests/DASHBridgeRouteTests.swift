@preconcurrency import AVFoundation
import BiliApplication
import BiliModels
import BiliNetworking
import Foundation
import Testing

@testable import BiliPlayback

// Swift Testing macros reference their diagnostic comment type without qualification.
private typealias Comment = Testing.Comment

/// DASH→HLS bridge 只发布能完整播放的路线，非法输入在启动 server 之前拒绝。
///
/// 覆盖 I-frame 引用完整 SIDX 分段、语义音轨角色校验、SIDX 读取前的媒体来源白名单复核（见 SECURITY-MODEL §4）、
/// AI 配音的长度与时间线校验、音频格式不跨 CDN 借用、loopback 复用同源 init 和合并失败时的回退，
/// 以及视频档读取失败时丢档、全部失败时报首档错误、取消不算失败。
@Suite(.serialized, .timeLimit(.minutes(2)))
struct DASHBridgeRouteTests {
    @Test
    func bridgeIFramePlaylistAddressesFullSIDXFragments() async throws {
        let videoData = try markingTypeOneSAP(
            in: fixtureBase64Data(
                named: "video-avc-128x72-4s-global-sidx.mp4"
            )
        )
        let audioData = try fixtureBase64Data(
            named: "audio-aac-4s-global-sidx.mp4"
        )
        let videoURL = try #require(
            URL(string: "https://iframe-full-fragment.fixture.bilivideo.com/video.mp4")
        )
        let audioURL = try #require(
            URL(string: "https://iframe-full-fragment.fixture.bilivideo.com/audio.mp4")
        )
        let videoFixture = try makeFixtureTrack(
            id: 64,
            kind: .video,
            codecs: "avc1.4d400a",
            bandwidth: 50_000,
            data: videoData,
            primaryURL: videoURL
        )
        let audio = try makeFixtureTrack(
            id: 30_280,
            kind: .audio,
            codecs: "mp4a.40.2",
            bandwidth: 32_000,
            data: audioData,
            primaryURL: audioURL
        ).representation
        let bridge = makeFixtureBridge(
            FixtureRangeTransport(
                media: [videoURL: videoData, audioURL: audioData]
            )
        )

        let prepared = try await bridge.prepare(
            videos: [videoFixture.representation],
            audioTracks: [makeSelectedAudioTrack(representation: audio)],
            headers: [:],
            subtitleSource: nil
        )
        defer { prepared.stop() }
        let master = try await fetchText(prepared.url)
        let iFramePlaylistURL = prepared.url.deletingLastPathComponent()
            .appending(path: "video/64-iframe.m3u8")
        let iFramePlaylist = try await fetchText(iFramePlaylistURL)
        let byteRangePrefix = "#EXT-X-BYTERANGE:"
        let iFrameByteRanges = iFramePlaylist.split(separator: "\n")
            .filter { $0.hasPrefix(byteRangePrefix) }
            .map { String($0.dropFirst(byteRangePrefix.count)) }
        let fullFragmentByteRanges = videoFixture.index.references.map {
            let range = $0.byteRange
            return "\(range.endInclusive - range.start + 1)@\(range.start)"
        }

        #expect(
            master.contains(
                #"URI="\#(iFramePlaylistURL.absoluteString)""#
            )
        )
        #expect(iFramePlaylist.contains("#EXT-X-I-FRAMES-ONLY"))
        #expect(!fullFragmentByteRanges.isEmpty)
        #expect(iFrameByteRanges == fullFragmentByteRanges)
    }

    enum InvalidAudioRole: CaseIterable, Sendable {
        case videoRepresentationInAudioTrack
        case originalNotAutoselect
        case extraOriginalTrack
        case machineGeneratedWithoutLanguage
        case defaultMachineGeneratedTrack
    }

    @Test(arguments: InvalidAudioRole.allCases)
    func bridgeRejectsInvalidAudioRolesBeforeStartingServer(
        _ role: InvalidAudioRole
    ) async throws {
        let video = try makeFixtureTrack(
            id: 80,
            kind: .video,
            codecs: "avc1.4d400b",
            bandwidth: 50_000,
            data: try fixtureData(named: "video-avc")
        ).representation
        let audio = try makeFixtureTrack(
            id: 30_280,
            kind: .audio,
            codecs: "mp4a.40.2",
            bandwidth: 96_000,
            data: try fixtureData(named: "audio-aac")
        ).representation
        let registry = LoopbackServerRegistry()
        let bridge = makeFixtureBridge(FixtureRangeTransport(media: [:]), serversIn: registry)
        let original = makeSelectedAudioTrack(representation: audio)
        let audioTracks: [SelectedPlaybackAudioTrack]
        let expectedError: DASHToHLSBridgeError
        switch role {
        case .videoRepresentationInAudioTrack:
            audioTracks = [
                SelectedPlaybackAudioTrack(track: original.track, representation: video)
            ]
            expectedError = .invalidAudioTrackSelection(
                trackID: "original",
                representationID: video.id
            )
        case .originalNotAutoselect:
            audioTracks = [makeSelectedAudioTrack(isAutoselect: false, representation: audio)]
            expectedError = .unsupportedAudioTrackRole("original")
        case .extraOriginalTrack:
            audioTracks = [
                original,
                makeSelectedAudioTrack(trackID: "extra", isDefault: false, representation: audio)
            ]
            expectedError = .unsupportedAudioTrackRole("extra")
        case .machineGeneratedWithoutLanguage:
            audioTracks = [
                original,
                makeSelectedAudioTrack(
                    trackID: "machine-generated:en",
                    role: .machineGenerated,
                    isDefault: false,
                    representation: audio
                )
            ]
            expectedError = .unsupportedAudioTrackRole("machine-generated:en")
        case .defaultMachineGeneratedTrack:
            audioTracks = [
                original,
                makeSelectedAudioTrack(
                    trackID: "machine-generated:en",
                    languageTag: "en",
                    role: .machineGenerated,
                    representation: audio
                )
            ]
            expectedError = .unsupportedAudioTrackRole("machine-generated:en")
        }

        await #expect(throws: expectedError) {
            try await bridge.prepare(
                videos: [video],
                audioTracks: audioTracks,
                headers: [:],
                subtitleSource: nil
            )
        }
        #expect(registry.servers.isEmpty)
    }

    /// 媒体来源在 DTO 映射后仍可能被线路偏好改写；bridge 在首个 SIDX 请求前再按公共 HTTPS 底线复核。
    @Test(arguments: [false, true])
    func bridgeRejectsDisallowedSegmentSourceBeforeAnyUpstreamRequest(
        disallowsAudio: Bool
    ) async throws {
        let allowed = try #require(
            URL(string: "https://media.fixture.bilivideo.com/segment.mp4")
        )
        let disallowed = try #require(
            URL(string: "https://192.168.1.2/segment.mp4")
        )
        let video = try makeFixtureTrack(
            id: 80,
            kind: .video,
            codecs: "avc1.4d400b",
            bandwidth: 50_000,
            data: try fixtureData(named: "video-avc"),
            primaryURL: allowed,
            backupURLs: disallowsAudio ? [] : [disallowed]
        ).representation
        let audio = try makeFixtureTrack(
            id: 30_280,
            kind: .audio,
            codecs: "mp4a.40.2",
            bandwidth: 96_000,
            data: try fixtureData(named: "audio-aac"),
            primaryURL: disallowsAudio ? disallowed : allowed
        ).representation
        let transport = FixtureRangeTransport(media: [:])
        let registry = LoopbackServerRegistry()
        let bridge = makeFixtureBridge(transport, serversIn: registry)

        await #expect(
            throws: DASHToHLSBridgeError.disallowedMediaSource(
                representationID: disallowsAudio ? audio.id : video.id
            )
        ) {
            try await bridge.prepare(
                videos: [video],
                audioTracks: [makeSelectedAudioTrack(representation: audio)],
                headers: [:],
                subtitleSource: nil
            )
        }
        #expect(await transport.requests.isEmpty)
        #expect(registry.servers.isEmpty)
    }

    @Test
    func bridgePublishesOriginalAndMachineGeneratedAudioRoutes() async throws {
        let videoData = try fixtureData(named: "video-avc")
        let audioData = try fixtureData(named: "audio-aac")
        let videoURL = try #require(
            URL(string: "https://multi-audio.fixture.bilivideo.com/video")
        )
        let originalURL = try #require(
            URL(string: "https://multi-audio.fixture.bilivideo.com/original")
        )
        let aiURL = try #require(
            URL(string: "https://multi-audio.fixture.bilivideo.com/ai-en")
        )
        let video = try makeFixtureTrack(
            id: 80,
            kind: .video,
            codecs: "avc1.4d400b",
            bandwidth: 50_000,
            data: videoData,
            primaryURL: videoURL
        ).representation
        let original = try makeFixtureTrack(
            id: 30_280,
            kind: .audio,
            codecs: "mp4a.40.2",
            bandwidth: 96_000,
            data: audioData,
            primaryURL: originalURL
        ).representation
        let ai = try makeFixtureTrack(
            id: 30_280,
            kind: .audio,
            codecs: "mp4a.40.2",
            bandwidth: 96_000,
            data: audioData,
            primaryURL: aiURL
        ).representation
        let transport = FixtureRangeTransport(
            media: [
                videoURL: videoData,
                originalURL: audioData,
                aiURL: audioData
            ]
        )
        let bridge = makeFixtureBridge(transport)

        let prepared = try await bridge.prepare(
            videos: [video],
            audioTracks: [
                makeSelectedAudioTrack(representation: original),
                makeSelectedAudioTrack(
                    trackID: "machine-generated:en",
                    displayName: "English（AI）",
                    languageTag: "en",
                    role: .machineGenerated,
                    isDefault: false,
                    isAutoselect: false,
                    representation: ai
                )
            ],
            headers: [:],
            subtitleSource: nil
        )
        defer { prepared.stop() }
        let masterData = try await URLSession.shared.data(from: prepared.url).0
        let master = try #require(String(data: masterData, encoding: .utf8))

        #expect(master.contains(#"GROUP-ID="audio-30280",NAME="原声""#))
        #expect(
            master.contains(
                #"NAME="English（AI）",LANGUAGE="en",CHARACTERISTICS="public.machine-generated""#
            )
        )
        #expect(master.contains("/audio/0/30280.m3u8"))
        #expect(master.contains("/audio/1/30280.m3u8"))
        #expect(!master.contains("public.translation"))

        prepared.stop()
        let fallbackTransport = FixtureRangeTransport(
            media: [
                videoURL: videoData,
                originalURL: audioData,
                aiURL: audioData
            ],
            unknownLengthURLs: [aiURL]
        )
        let fallbackBridge = makeFixtureBridge(fallbackTransport)
        let fallbackPrepared = try await fallbackBridge.prepare(
            videos: [video],
            audioTracks: [
                makeSelectedAudioTrack(representation: original),
                makeSelectedAudioTrack(
                    trackID: "machine-generated:en",
                    displayName: "English（AI）",
                    languageTag: "en",
                    role: .machineGenerated,
                    isDefault: false,
                    isAutoselect: false,
                    representation: ai
                )
            ],
            headers: [:],
            subtitleSource: nil
        )
        defer { fallbackPrepared.stop() }
        let fallbackData = try await URLSession.shared.data(
            from: fallbackPrepared.url
        ).0
        let fallbackMaster = try #require(
            String(data: fallbackData, encoding: .utf8)
        )
        #expect(fallbackMaster.contains(#"GROUP-ID="audio-30280",NAME="原声""#))
        #expect(!fallbackMaster.contains("English（AI）"))
    }

    @Test
    func bridgeOmitsMachineGeneratedAudioWithShiftedTimeline() async throws {
        let videoData = try fixtureData(named: "video-avc")
        let originalData = try fixtureData(named: "audio-aac")
        let shiftedAIData = try settingSIDXEarliestPresentationTime(
            90,
            in: originalData
        )
        let videoURL = try #require(
            URL(string: "https://multi-audio-timeline.fixture.bilivideo.com/video")
        )
        let originalURL = try #require(
            URL(string: "https://multi-audio-timeline.fixture.bilivideo.com/original")
        )
        let aiURL = try #require(
            URL(string: "https://multi-audio-timeline.fixture.bilivideo.com/ai-en")
        )
        let video = try makeFixtureTrack(
            id: 80,
            kind: .video,
            codecs: "avc1.4d400b",
            bandwidth: 50_000,
            data: videoData,
            primaryURL: videoURL
        ).representation
        let original = try makeFixtureTrack(
            id: 30_280,
            kind: .audio,
            codecs: "mp4a.40.2",
            bandwidth: 96_000,
            data: originalData,
            primaryURL: originalURL
        ).representation
        let ai = try makeFixtureTrack(
            id: 30_280,
            kind: .audio,
            codecs: "mp4a.40.2",
            bandwidth: 96_000,
            data: shiftedAIData,
            primaryURL: aiURL
        ).representation
        let bridge = makeFixtureBridge(
            FixtureRangeTransport(
                media: [
                    videoURL: videoData,
                    originalURL: originalData,
                    aiURL: shiftedAIData
                ]
            )
        )

        let prepared = try await bridge.prepare(
            videos: [video],
            audioTracks: [
                makeSelectedAudioTrack(representation: original),
                makeSelectedAudioTrack(
                    trackID: "machine-generated:en",
                    displayName: "English（AI）",
                    languageTag: "en",
                    role: .machineGenerated,
                    isDefault: false,
                    isAutoselect: false,
                    representation: ai
                )
            ],
            headers: [:],
            subtitleSource: nil
        )
        defer { prepared.stop() }
        let masterData = try await URLSession.shared.data(from: prepared.url).0
        let master = try #require(String(data: masterData, encoding: .utf8))

        #expect(master.contains(#"GROUP-ID="audio-30280",NAME="原声""#))
        #expect(!master.contains("English（AI）"))
        #expect(!master.contains("/audio/1/30280.m3u8"))
    }

    @Test
    func bridgeDoesNotBorrowAudioFormatFromDifferentCDN() async throws {
        let videoData = try fixtureData(named: "video-avc")
        let audioData = try fixtureData(named: "audio-aac")
        var primaryAudioData = audioData
        let movieBox = try #require(
            firstTopLevelBox(named: "moov", in: primaryAudioData)
        )
        primaryAudioData.replaceSubrange(
            (movieBox.offset + 4)..<(movieBox.offset + 8),
            with: Data("free".utf8)
        )

        let videoURL = try #require(
            URL(string: "https://format-source.fixture.bilivideo.com/video")
        )
        let primaryAudioURL = try #require(
            URL(string: "https://format-source.fixture.bilivideo.com/audio-primary")
        )
        let backupAudioURL = try #require(
            URL(string: "https://format-source.fixture.bilivideo.com/audio-backup")
        )
        let video = try makeFixtureTrack(
            id: 80,
            kind: .video,
            codecs: "avc1.4d400b",
            bandwidth: 50_000,
            data: videoData,
            primaryURL: videoURL
        ).representation
        let audio = try makeFixtureTrack(
            id: 30_280,
            kind: .audio,
            codecs: "mp4a.40.2",
            bandwidth: 96_000,
            data: audioData,
            primaryURL: primaryAudioURL,
            backupURLs: [backupAudioURL]
        ).representation
        let transport = FixtureRangeTransport(
            media: [
                videoURL: videoData,
                primaryAudioURL: primaryAudioData,
                backupAudioURL: audioData
            ]
        )
        let bridge = makeFixtureBridge(transport)

        let prepared = try await bridge.prepare(
            videos: [video],
            audioTracks: [makeSelectedAudioTrack(representation: audio)],
            headers: [:],
            subtitleSource: nil
        )
        defer { prepared.stop() }
        let masterData = try await URLSession.shared.data(from: prepared.url).0
        let master = try #require(String(data: masterData, encoding: .utf8))
        let requests = await transport.requests

        #expect(!master.contains("CHANNELS="))
        #expect(!master.contains("BIT-DEPTH="))
        #expect(!master.contains("SAMPLE-RATE="))
        #expect(requests.contains { $0.url == primaryAudioURL })
        #expect(requests.allSatisfy { $0.url != backupAudioURL })
    }

    @Test(arguments: [false, true])
    func adjacentInitializationServesExactRangesAndFallsBackWhenRejected(reject: Bool) async throws
    {
        let fixture = try makeFourSecondMedia(host: "init.fixture.bilivideo.com")
        let video = fixture.video
        let audio = fixture.audio
        let combined = "bytes=0-\(video.segmentBase.index.endInclusive)"
        let transport = FixtureRangeTransport(
            media: fixture.media,
            failingRangeHeaders: reject ? [video.primaryURL: [combined]] : [:]
        )
        let prepared = try await makeFixtureBridge(transport).prepare(
            videos: [video],
            audioTracks: [makeSelectedAudioTrack(representation: audio)],
            headers: [:],
            subtitleSource: nil
        )
        defer { prepared.stop() }

        for (track, path) in [(video, "media/video/80.mp4"), (audio, "media/audio/0/30280.mp4")] {
            let data = try #require(fixture.media[track.primaryURL])
            let url = prepared.url.deletingLastPathComponent().appending(path: path)
            var request = URLRequest(url: url)
            let end = track.segmentBase.initialization.endInclusive
            request.setValue("bytes=0-\(end)", forHTTPHeaderField: "Range")
            let (body, response) = try await URLSession.shared.data(for: request)
            let http = try #require(response as? HTTPURLResponse)
            #expect(http.statusCode == 206)
            #expect(
                http.value(forHTTPHeaderField: "Content-Range") == "bytes 0-\(end)/\(data.count)"
            )
            #expect(body == data.prefix(Int(end) + 1))
            let ranges = await transport.requests.filter { $0.url == track.primaryURL }.compactMap {
                $0.headers["Range"]
            }
            let index = track.segmentBase.index
            if reject && track.kind == .video {
                #expect(
                    ranges == [
                        combined, "bytes=\(index.start)-\(index.endInclusive)", "bytes=0-\(end)"
                    ]
                )
            } else {
                #expect(ranges == ["bytes=0-\(index.endInclusive)"])

                // 同样从零开始但越过 init 的请求必须完整转发，不能拿缓存前缀拼接。
                let overlap = "bytes=0-\(end + 1)"
                request.setValue(overlap, forHTTPHeaderField: "Range")
                let (extended, _) = try await URLSession.shared.data(for: request)
                #expect(extended == data.prefix(Int(end) + 2))
                #expect(await transport.requests.last?.headers["Range"] == overlap)
            }
        }
    }

    @Test
    func bridgeKeepsSuccessfulCDNsForLoopbackMediaRanges() async throws {
        let videoData = try fixtureData(named: "video-avc")
        let audioData = try fixtureData(named: "audio-aac")
        let primaryVideo = try #require(URL(string: "https://primary.fixture.bilivideo.com/video"))
        let backupVideo = try #require(URL(string: "https://backup.fixture.bilivideo.com/video"))
        let primaryAudio = try #require(URL(string: "https://primary.fixture.bilivideo.com/audio"))
        let backupAudio = try #require(URL(string: "https://backup.fixture.bilivideo.com/audio"))
        let video = try makeFixtureTrack(
            id: 80,
            kind: .video,
            codecs: "avc1.4d400b",
            bandwidth: 50_000,
            data: videoData,
            primaryURL: primaryVideo,
            backupURLs: [backupVideo]
        ).representation
        let audio = try makeFixtureTrack(
            id: 30_280,
            kind: .audio,
            codecs: "mp4a.40.2",
            bandwidth: 96_000,
            data: audioData,
            primaryURL: primaryAudio,
            backupURLs: [backupAudio]
        ).representation
        let transport = FixtureRangeTransport(
            media: [
                backupVideo: videoData,
                backupAudio: audioData
            ],
            failingURLs: [primaryVideo, primaryAudio]
        )
        let bridge = makeFixtureBridge(transport)

        let prepared = try await bridge.prepare(
            videos: [video],
            audioTracks: [makeSelectedAudioTrack(representation: audio)],
            headers: [:],
            subtitleSource: nil
        )
        defer { prepared.stop() }
        let preparationRequestCount = await transport.requests.count
        let sessionRoot = prepared.url.deletingLastPathComponent()
        for mediaPath in ["media/video/80.mp4", "media/audio/0/30280.mp4"] {
            var request = URLRequest(url: sessionRoot.appending(path: mediaPath))
            request.setValue("bytes=0-99", forHTTPHeaderField: "Range")
            let (body, response) = try await URLSession.shared.data(for: request)
            #expect((response as? HTTPURLResponse)?.statusCode == 206)
            #expect(body.count == 100)
        }

        let requests = await transport.requests
        #expect(
            requests.dropFirst(preparationRequestCount).map(\.url)
                == [backupVideo, backupAudio]
        )
        for (primary, backup) in [(primaryVideo, backupVideo), (primaryAudio, backupAudio)] {
            let sources = requests.map(\.url).filter { $0 == primary || $0 == backup }
            #expect(sources.first == primary)
            #expect(sources.drop(while: { $0 == primary }).allSatisfy { $0 == backup })
        }
    }

    /// 某一档视频 SIDX 全部候选失败时丢弃该档，其余档照常发布。
    @Test
    func bridgeDropsVideoTierWhoseIndexFailsAndKeepsOthers() async throws {
        let tiers = try makeTwoVideoTiers()
        let transport = FixtureRangeTransport(
            media: tiers.media,
            failingURLs: [tiers.highURL]
        )

        let prepared = try await makeFixtureBridge(transport).prepare(
            videos: [tiers.high, tiers.low],
            audioTracks: [makeSelectedAudioTrack(representation: tiers.audio)],
            headers: [:],
            subtitleSource: nil
        )
        defer { prepared.stop() }
        let master = try await fetchText(prepared.url)

        #expect(master.contains("video/\(tiers.low.id).m3u8"))
        #expect(!master.contains("video/\(tiers.high.id)"))
        let lowPlaylist = prepared.url.deletingLastPathComponent()
            .appending(path: "video/\(tiers.low.id).m3u8")
        #expect(try await fetchText(lowPlaylist).contains("#EXTINF"))
    }

    @Test
    func bridgeFailsWithFirstTierErrorWhenEveryVideoIndexFails() async throws {
        let tiers = try makeTwoVideoTiers()
        let transport = FixtureRangeTransport(
            media: tiers.media,
            failingURLs: [tiers.highURL, tiers.lowURL]
        )
        let registry = LoopbackServerRegistry()
        let bridge = makeFixtureBridge(transport, serversIn: registry)

        await #expect(
            throws: HTTPRangeClientError.allCandidatesFailed([
                HTTPRangeAttempt(url: tiers.highURL, failure: .statusCode(403))
            ])
        ) {
            try await bridge.prepare(
                videos: [tiers.high, tiers.low],
                audioTracks: [makeSelectedAudioTrack(representation: tiers.audio)],
                headers: [:],
                subtitleSource: nil
            )
        }
        #expect(registry.servers.isEmpty)
    }

    /// 取消某一档的 SIDX 读取不是该档失败：不能丢弃它后用其余档继续起播。
    @Test
    func bridgeCancellationDuringVideoIndexIsNotTreatedAsTierFailure() async throws {
        let tiers = try makeTwoVideoTiers()
        let transport = FixtureRangeTransport(
            media: tiers.media,
            // 配置的区间不是实际 SIDX 区间，因此 high 档的 SIDX 读取挂起到取消。
            blockingURLIndexRanges: [tiers.highURL: try MediaByteRange(start: 0, endInclusive: 0)]
        )
        let registry = LoopbackServerRegistry()
        let bridge = makeFixtureBridge(transport, serversIn: registry)

        let preparation = Task {
            try await bridge.prepare(
                videos: [tiers.high, tiers.low],
                audioTracks: [makeSelectedAudioTrack(representation: tiers.audio)],
                headers: [:],
                subtitleSource: nil
            )
        }
        await transport.waitForBlockedRequest()
        preparation.cancel()

        await #expect(throws: CancellationError.self) {
            try await preparation.value
        }
        #expect(await transport.cancelledBlockedRequestCount == 1)
        #expect(await transport.requests.filter { $0.url == tiers.highURL }.count == 1)
        #expect(registry.servers.isEmpty)
    }

    private func makeTwoVideoTiers() throws -> (
        high: MediaRepresentation,
        low: MediaRepresentation,
        audio: MediaRepresentation,
        highURL: URL,
        lowURL: URL,
        media: [URL: Data]
    ) {
        let videoData = try fixtureData(named: "video-avc")
        let audioData = try fixtureData(named: "audio-aac")
        let highURL = try #require(URL(string: "https://high.fixture.bilivideo.com/video"))
        let lowURL = try #require(URL(string: "https://low.fixture.bilivideo.com/video"))
        let audioURL = try #require(URL(string: "https://audio.fixture.bilivideo.com/audio"))
        let high = try makeFixtureTrack(
            id: 80,
            kind: .video,
            codecs: "avc1.4d400b",
            bandwidth: 80_000,
            data: videoData,
            primaryURL: highURL
        ).representation
        let low = try makeFixtureTrack(
            id: 64,
            kind: .video,
            codecs: "avc1.4d400b",
            bandwidth: 50_000,
            data: videoData,
            primaryURL: lowURL
        ).representation
        let audio = try makeFixtureTrack(
            id: 30_280,
            kind: .audio,
            codecs: "mp4a.40.2",
            bandwidth: 96_000,
            data: audioData,
            primaryURL: audioURL
        ).representation
        return (
            high,
            low,
            audio,
            highURL,
            lowURL,
            [highURL: videoData, lowURL: videoData, audioURL: audioData]
        )
    }

    private func markingTypeOneSAP(in data: Data) throws -> Data {
        var result = data
        let sidx = try #require(firstTopLevelBox(named: "sidx", in: result))
        let version = result[sidx.offset + 8]
        let entriesOffset: Int
        switch version {
        case 0:
            entriesOffset = sidx.offset + 32
        case 1:
            entriesOffset = sidx.offset + 40
        default:
            throw PlaybackFixtureError.invalidFixture
        }
        let referenceCountOffset = entriesOffset - 2
        let referenceCount =
            Int(result[referenceCountOffset]) << 8
            | Int(result[referenceCountOffset + 1])
        guard referenceCount > 0,
            entriesOffset + referenceCount * 12 <= sidx.offset + sidx.size
        else {
            throw PlaybackFixtureError.invalidFixture
        }
        for referenceIndex in 0..<referenceCount {
            let sapOffset = entriesOffset + referenceIndex * 12 + 8
            guard result[sapOffset] & 0x80 != 0 else {
                throw PlaybackFixtureError.invalidFixture
            }
            result[sapOffset] = (result[sapOffset] & 0x8f) | 0x10
        }
        return result
    }
}
