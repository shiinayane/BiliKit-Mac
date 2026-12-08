import BiliModels
import BiliNetworking
import Foundation

/// 一次 SIDX 读取的结果：成功的来源、`Content-Range` 给出的完整长度（缺失时为 nil）与解析出的索引。
///
/// `sourceURL` 是实际回了 206 的地址（跟随重定向时是最后一跳），也是该 representation 之后 init、分段与 Range 的
/// 唯一来源，不跨来源拼字节。
public struct LoadedSegmentIndex: Sendable, Equatable {
    public let sourceURL: URL
    public let completeMediaLength: Int64?
    public let index: SegmentIndex

    public init(
        sourceURL: URL,
        completeMediaLength: Int64?,
        index: SegmentIndex
    ) {
        self.sourceURL = sourceURL
        self.completeMediaLength = completeMediaLength
        self.index = index
    }
}

/// 从候选 CDN 严格读取并解析 SIDX，同时保留实际成功的来源供媒体代理复用。
///
/// 所有 DASH representation（各档视频、HDR、回退阶梯与全部音频）都经这里选定唯一来源，所以 DASH 的调度地址与
/// P2P 节点降级只在这里做一次，排在线路偏好之后。
/// 超过 `SIDXParser.maximumBoxByteCount` 的 `index_range` 在发起任何请求前失败。
public struct RepresentationIndexLoader: Sendable {
    private let rangeClient: HTTPRangeClient
    private let parser: SIDXParser

    public init(
        rangeClient: HTTPRangeClient = HTTPRangeClient(),
        parser: SIDXParser = SIDXParser()
    ) {
        self.rangeClient = rangeClient
        self.parser = parser
    }

    public func load(
        for representation: MediaRepresentation,
        headers: [String: String] = [:]
    ) async throws -> LoadedSegmentIndex {
        let indexRange = representation.segmentBase.index
        let boxStartOffset = UInt64(indexRange.start)
        let range = try HTTPByteRange(
            start: indexRange.start,
            endInclusive: indexRange.endInclusive
        )
        guard range.length <= UInt64(SIDXParser.maximumBoxByteCount) else {
            throw SIDXParserError.indexTooLarge(byteCount: range.length)
        }
        let response = try await rangeClient.fetch(
            from: PlaybackDispatchOrdering.ordered(representation.urlCandidates),
            range: range,
            headers: headers,
            // 候选可以重定向到媒体来源策略允许的节点；跟随后的最后一跳成为这个 representation 的唯一来源。
            followsMediaRedirects: true,
            // 正文解析不出 SIDX 的候选按失败处理，换下一个候选。
            validateBody: { data in
                (try? parser.parse(
                    data,
                    boxStartOffset: boxStartOffset
                )) != nil
            }
        )
        let index = try parser.parse(
            response.body,
            boxStartOffset: boxStartOffset
        )

        return LoadedSegmentIndex(
            sourceURL: response.sourceURL,
            completeMediaLength: response.contentRange.completeLength,
            index: index
        )
    }
}
