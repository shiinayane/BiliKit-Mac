import BiliApplication
import BiliModels
import BiliNetworking
import Foundation
import SwiftProtobuf
import Testing

@testable import BiliAPI

/// 固定弹幕分段契约：WBI 签名请求 `seg.so`，JSON 状态与 HTML 在 protobuf 解码前识别为受限或凭据失效，
/// 空、截断与超限正文失败关闭，412 间歇风控等待后用同一个 key 重试一次、任何组合最多请求两次；
/// 解码只留支持的模式与非空正文，字号、颜色、大会员渐变与高赞位按白名单映射。
@Suite(.timeLimit(.minutes(1)))
struct BiliDanmakuRepositoryTests {
    private let identity = PlaybackItemIdentity(
        bvid: "BV1DanmakuFixture",
        cid: 700_001
    )

    @Test
    func productionDecoderMapsMinimalFixtureAndBuildsWBIAnonymousRequest() async throws {
        let transport = StubTransport(
            responses: [
                try fixtureResponse("nav"),
                try hexFixtureResponse("danmaku-segment-minimal")
            ]
        )
        let client = BiliAPIClient(
            transport: transport,
            timestampProvider: { 1_700_000_000 }
        )
        let repository = BiliDanmakuRepository(client: client)

        let segment = try await repository.segment(index: 1, for: identity)
        let event = try #require(segment.events.first)

        #expect(segment.index == 1)
        #expect(segment.events.count == 1)
        #expect(event.id == "fixture-1001")
        #expect(event.timeSeconds == 1.5)
        #expect(event.mode == .scrolling)
        #expect(event.text == "fixture danmaku")
        #expect(event.fontSize == 25)
        #expect(event.colorRGB == 0xFF_FF_FF)
        #expect(event.colorStyle == .solid)
        #expect(event.weight == 5)
        #expect(event.description == "DanmakuEvent(redacted)")

        let requests = transport.capturedRequests()
        #expect(
            requests.map(\.url.path) == [
                StubTransport.wbiNavPath,
                "/x/v2/dm/wbi/web/seg.so"
            ]
        )
        #expect(requests[0].headers["Cookie"] == nil)
        let request = requests[1]
        let query = try #require(
            URLComponents(
                url: request.url,
                resolvingAgainstBaseURL: false
            )?.queryItems
        )
        #expect(
            Set(query.map(\.name)) == [
                "type", "oid", "segment_index", "wts", "w_rid"
            ]
        )
        #expect(query.first(where: { $0.name == "type" })?.value == "1")
        #expect(query.first(where: { $0.name == "oid" })?.value == "700001")
        #expect(query.first(where: { $0.name == "segment_index" })?.value == "1")
        #expect(query.first(where: { $0.name == "wts" })?.value == "1700000000")
        #expect(query.first(where: { $0.name == "w_rid" })?.value?.count == 32)
        #expect(request.headers["Accept"] == "application/octet-stream")
        #expect(request.headers["Cookie"] == nil)
    }

    /// JSON 状态在 protobuf 解码前识别；-101 与其他读取一样，只有带凭据的请求才算凭据失效。
    @Test(
        arguments: [
            (StubAuthorizer?.some(StubAuthorizer()), DanmakuApplicationError.authenticationInvalid),
            (nil, .unavailable)
        ]
    )
    func remoteAuthenticationInvalidationIsRecognizedBeforeProtobufDecoding(
        authorizer: StubAuthorizer?,
        expected: DanmakuApplicationError
    ) async throws {
        let repository = BiliDanmakuRepository(
            client: BiliAPIClient(
                transport: StubTransport(
                    responses: [jsonResponse(#"{"code":-101,"message":"fixture"}"#)],
                    answersWBINavOnce: true
                ),
                requestAuthorizer: authorizer,
                timestampProvider: { 1_700_000_000 }
            )
        )

        await #expect(throws: expected) {
            try await repository.segment(index: 1, for: identity)
        }
    }

    @Test
    func truncatedFixtureFailsClosed() async throws {
        let repository = try repository(
            response: try hexFixtureResponse("danmaku-segment-truncated")
        )

        await #expect(throws: DanmakuApplicationError.invalidResponse) {
            try await repository.segment(index: 1, for: identity)
        }
    }

    @Test(
        arguments: [
            jsonResponse(#"{"code":-412}"#),
            HTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "application/octet-stream"],
                body: Data(" \n{\"code\":-412}\n".utf8)
            ),
            HTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "application/octet-stream"],
                body: Data(" \n<!doctype html><title>blocked</title>".utf8)
            )
        ]
    )
    func errorBodiesAndWrongContentTypesFailBeforeDecoder(
        response: HTTPResponse
    ) async throws {
        let repository = try repository(response: response)
        await #expect(throws: DanmakuApplicationError.requestRestricted) {
            try await repository.segment(index: 1, for: identity)
        }
    }

    static let failureCases: [(StubAuthorizer.Outcome, HTTPResponse, DanmakuApplicationError)] = [
        (.authorize, jsonResponse("", statusCode: 403), .requestRestricted),
        (.authorize, jsonResponse(#"{"code":-352,"message":"fixture"}"#), .requestRestricted),
        (.authorize, htmlRiskControlResponse(), .requestRestricted),
        (.authorize, jsonResponse("", statusCode: 500), .unavailable),
        (.authorize, jsonResponse(#"{"code":-500,"message":"fixture"}"#), .unavailable),
        (.fail(.unavailable), jsonResponse("{}"), .unavailable)
    ]

    @Test(arguments: failureCases)
    func segmentFailuresMapToDanmakuApplicationError(
        authorization: StubAuthorizer.Outcome,
        response: HTTPResponse,
        expected: DanmakuApplicationError
    ) async throws {
        let repository = BiliDanmakuRepository(
            client: BiliAPIClient(
                transport: StubTransport(
                    responses: [response],
                    answersWBINavOnce: true
                ),
                requestAuthorizer: StubAuthorizer(authorization),
                timestampProvider: { 1_700_000_000 }
            )
        )

        await #expect(throws: expected) {
            try await repository.segment(index: 1, for: identity)
        }
    }

    /// 被 412 间歇风控的分段等一会儿用同一个 key 再请求一次，恢复后正常返回。
    @Test
    func intermittent412IsRetriedOnceAfterDelayWithoutRefreshingKey() async throws {
        let transport = StubTransport(
            responses: [
                try fixtureResponse("nav"),
                jsonResponse("", statusCode: 412),
                try hexFixtureResponse("danmaku-segment-minimal")
            ]
        )
        let repository = BiliDanmakuRepository(
            client: BiliAPIClient(transport: transport, timestampProvider: { 1_700_000_000 })
        )

        let segment = try await repository.segment(index: 1, for: identity)

        #expect(segment.events.count == 1)
        #expect(
            transport.capturedRequests().map(\.url.path) == [
                StubTransport.wbiNavPath,
                "/x/v2/dm/wbi/web/seg.so",
                "/x/v2/dm/wbi/web/seg.so"
            ]
        )
    }

    /// 重试后仍被拒按受限失败关闭；换 key 重试与 412 延迟重试共用一次重试机会，任何组合最多请求两次。
    @Test(arguments: RestrictedRejection.allCases)
    func restrictedSegmentIsRequestedAtMostTwice(rejection: RestrictedRejection) async throws {
        let transport = StubTransport(
            responses: [try fixtureResponse("nav")] + (try rejection.responses())
        )
        let repository = BiliDanmakuRepository(
            client: BiliAPIClient(transport: transport, timestampProvider: { 1_700_000_000 })
        )

        await #expect(throws: DanmakuApplicationError.requestRestricted) {
            try await repository.segment(index: 1, for: identity)
        }
        #expect(
            transport.capturedRequests().map(\.url.path)
                == [StubTransport.wbiNavPath] + rejection.expectedPaths
        )
    }

    enum RestrictedRejection: CaseIterable, Sendable {
        case repeated412
        case repeatedSignatureRejection
        case signatureRejectionThen412
        case intermittent412ThenSignatureRejection

        func responses() throws -> [HTTPResponse] {
            switch self {
            case .repeated412:
                [jsonResponse("", statusCode: 412), jsonResponse("", statusCode: 412)]
            case .repeatedSignatureRejection:
                [
                    jsonResponse(#"{"code":-403,"message":"fixture"}"#),
                    try fixtureResponse("nav-refreshed"),
                    jsonResponse(#"{"code":-403,"message":"fixture"}"#)
                ]
            case .signatureRejectionThen412:
                [
                    jsonResponse(#"{"code":-403,"message":"fixture"}"#),
                    try fixtureResponse("nav-refreshed"),
                    jsonResponse("", statusCode: 412)
                ]
            case .intermittent412ThenSignatureRejection:
                [
                    jsonResponse("", statusCode: 412),
                    jsonResponse(#"{"code":-403,"message":"fixture"}"#)
                ]
            }
        }

        var expectedPaths: [String] {
            switch self {
            case .repeated412, .intermittent412ThenSignatureRejection:
                ["/x/v2/dm/wbi/web/seg.so", "/x/v2/dm/wbi/web/seg.so"]
            case .repeatedSignatureRejection, .signatureRejectionThen412:
                ["/x/v2/dm/wbi/web/seg.so", StubTransport.wbiNavPath, "/x/v2/dm/wbi/web/seg.so"]
            }
        }
    }

    @Test
    func protobufContentTypeIsMatchedInAnyHeaderCase() async throws {
        let fixture = try hexFixtureResponse("danmaku-segment-minimal")
        let repository = try repository(
            response: HTTPResponse(
                statusCode: 200,
                headers: ["content-type": "Application/Octet-Stream"],
                body: fixture.body
            )
        )

        let segment = try await repository.segment(index: 1, for: identity)

        #expect(!segment.events.isEmpty)
    }

    @Test
    func validProtobufLengthByteThatLooksLikeJSONIsAccepted() async throws {
        var element = Bilikit_Danmaku_Element()
        element.id = 1
        element.progressMilliseconds = 1_000
        element.mode = 1
        element.fontSize = 25
        element.colorRgb = 0xFF_FF_FF
        element.content = String(repeating: "x", count: 96)
        element.weight = 5
        element.idString = "fixture"

        let encodedElement = try element.serializedData()
        #expect(encodedElement.count == 123)

        var payload = Bilikit_Danmaku_SegmentReply()
        payload.elements = [element]
        let body = try payload.serializedData()
        #expect(body.starts(with: [0x0A, 0x7B]))

        let repository = try repository(
            response: HTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "application/octet-stream"],
                body: body
            )
        )
        let segment = try await repository.segment(index: 1, for: identity)

        #expect(segment.events.count == 1)
        #expect(segment.events.first?.id == "fixture")
    }

    @Test
    func emptyAndOversizedResponsesFailClosed() async throws {
        let responses = [
            HTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "application/octet-stream"],
                body: Data()
            ),
            HTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": "application/octet-stream"],
                body: Data(repeating: 0, count: 2 * 1_024 * 1_024 + 1)
            )
        ]

        for response in responses {
            let repository = try repository(response: response)
            await #expect(throws: DanmakuApplicationError.invalidResponse) {
                try await repository.segment(index: 1, for: identity)
            }
        }
    }

    @Test
    func decoderDropsUnsupportedModesAndBlankContent() async throws {
        var unsupported = Bilikit_Danmaku_Element()
        unsupported.id = 1
        unsupported.progressMilliseconds = 1_000
        unsupported.mode = 7
        unsupported.fontSize = 25
        unsupported.colorRgb = 0xFF_FF_FF
        unsupported.content = "advanced fixture"
        var valid = unsupported
        valid.id = 2
        valid.idString = "fixture-valid"
        valid.mode = 5
        valid.content = "top fixture"
        var blank = valid
        blank.id = 3
        blank.idString = "fixture-blank"
        blank.content = "\u{00A0}\n"
        var payload = Bilikit_Danmaku_SegmentReply()
        payload.elements = [unsupported, blank, valid]

        let events = try DanmakuPayloadDecoder.events(
            from: payload.serializedData()
        )
        #expect(events.count == 1)
        #expect(events.first?.mode == .top)

        payload.elements = [blank]
        let blankEvents = try DanmakuPayloadDecoder.events(
            from: payload.serializedData()
        )
        #expect(blankEvents.isEmpty)
    }

    @Test
    func decoderStillRejectsMissingRequiredFields() throws {
        var missingID = Bilikit_Danmaku_Element()
        missingID.progressMilliseconds = 1_000
        missingID.mode = 1
        missingID.fontSize = 25
        missingID.colorRgb = 0xFF_FF_FF
        missingID.content = "fixture text"
        var payload = Bilikit_Danmaku_SegmentReply()
        payload.elements = [missingID]

        #expect(throws: BiliAPIError.invalidDanmakuData) {
            try DanmakuPayloadDecoder.events(from: payload.serializedData())
        }
    }

    @Test
    func decoderNormalizesBaseColorRGBWithoutDroppingTheEvent() throws {
        var element = Bilikit_Danmaku_Element()
        element.id = 4
        element.progressMilliseconds = 1_000
        element.mode = 1
        element.fontSize = 25
        element.colorRgb = 0xAB12_3456
        element.content = "colored fixture"
        var payload = Bilikit_Danmaku_SegmentReply()
        payload.elements = [element]

        let events = try DanmakuPayloadDecoder.events(
            from: payload.serializedData()
        )
        let event = try #require(events.first)

        #expect(events.count == 1)
        #expect(event.colorRGB == 0x12_3456)
    }

    /// 字段 24 只认大会员渐变 60001；缺失或其他彩色类型按普通弹幕显示。
    @Test(
        arguments: [
            (Int32(60_001), DanmakuColorStyle.vipGradient),
            (0, .solid),
            (60_002, .solid)
        ]
    )
    func decoderMapsOnlyTheVIPGradientColorfulType(
        colorful: Int32,
        expected: DanmakuColorStyle
    ) throws {
        var element = Bilikit_Danmaku_Element()
        element.id = 5
        element.progressMilliseconds = 1_000
        element.mode = 1
        element.fontSize = 25
        element.colorRgb = 0xFF_FFFF
        element.content = "colorful fixture"
        element.colorful = colorful
        var payload = Bilikit_Danmaku_SegmentReply()
        payload.elements = [element]

        let event = try #require(
            try DanmakuPayloadDecoder.events(from: payload.serializedData()).first
        )

        #expect(event.colorStyle == expected)
        #expect(event.colorRGB == 0xFF_FFFF)
    }

    @Test
    func airborneRequiresAnExplicitMatchingTimestamp() throws {
        var reply = Bilikit_Danmaku_SegmentReply()
        for action in [
            "airborne:705000", "", "airborne:1000", "airborne:705000&url=x", "airborne:705001"
        ] {
            var element = Bilikit_Danmaku_Element()
            element.id = Int64(reply.elements.count + 1)
            element.mode = 1
            element.content = "🕐空降11：45"
            element.action = action
            reply.elements.append(element)
        }
        let events = try DanmakuPayloadDecoder.events(from: reply.serializedData())
        #expect(events.count == reply.elements.count)
        #expect(events.first?.airborneSeconds == 705)
        #expect(events.dropFirst().allSatisfy { $0.airborneSeconds == nil })
    }

    /// 字段 13 只认 bit2 为高赞；保护、直播等其他位不影响。
    @Test(
        arguments: [
            (Int32(0b100), true),
            (0b111, true),
            (0b011, false),
            (0, false)
        ]
    )
    func decoderMapsOnlyTheHighLikeAttributeBit(attributes: Int32, expected: Bool) throws {
        var element = Bilikit_Danmaku_Element()
        element.id = 6
        element.progressMilliseconds = 1_000
        element.mode = 1
        element.fontSize = 25
        element.content = "high like fixture"
        element.attributes = attributes
        var payload = Bilikit_Danmaku_SegmentReply()
        payload.elements = [element]

        let event = try #require(
            try DanmakuPayloadDecoder.events(from: payload.serializedData()).first
        )

        #expect(event.isHighLike == expected)
    }

    @Test
    func decoderUsesOnlySupportedReceivedFontSizes() throws {
        let sizes: [Int32] = [0, 12, 18, 25, 36, 45, 64]
        var payload = Bilikit_Danmaku_SegmentReply()
        payload.elements = sizes.enumerated().map { index, fontSize in
            var element = Bilikit_Danmaku_Element()
            element.id = Int64(index + 1)
            element.progressMilliseconds = 1_000
            element.mode = 1
            element.fontSize = fontSize
            element.colorRgb = 0xFF_FF_FF
            element.content = "font size fixture"
            return element
        }

        let events = try DanmakuPayloadDecoder.events(
            from: payload.serializedData()
        )

        #expect(events.map(\.fontSize) == [25, 25, 18, 25, 36, 25, 25])
    }

    private func repository(response: HTTPResponse) throws -> BiliDanmakuRepository {
        BiliDanmakuRepository(
            client: BiliAPIClient(
                transport: StubTransport(
                    responses: [
                        response
                    ],
                    answersWBINavOnce: true
                ),
                timestampProvider: { 1_700_000_000 }
            )
        )
    }
}
