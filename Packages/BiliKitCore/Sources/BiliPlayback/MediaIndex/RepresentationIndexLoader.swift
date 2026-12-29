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

    /// 同一次已验证的 206 返回的文件头，随本档索引传给格式解析器与 loopback，不能跨来源使用。
    fileprivate(set) var initialization: Data?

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
    /// 普通 init 仅数 KiB；限制每档顺带读取的前缀，避免为未选中的画质拉取大块数据。
    private static let maximumPrefetchedInitializationBytes: Int64 = 64 * 1_024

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
        let candidates = PlaybackDispatchOrdering.ordered(representation.urlCandidates)
        let initialization = representation.segmentBase.initialization
        // 只取紧邻索引的有界文件头，不把中间未声明的媒体字节带入内存，见 SECURITY-MODEL §4。
        if initialization.start == 0, initialization.endInclusive == indexRange.start - 1,
            indexRange.start <= Self.maximumPrefetchedInitializationBytes,
            let first = candidates.first
        {
            do {
                return try await loadWithInitialization(
                    from: first,
                    indexRange: range,
                    headers: headers
                )
            } catch {
                // CDN 可能只接受原始区间。先在首选线路重试单独索引，不因优化失败改变线路优先级。
                if Task.isCancelled || error is CancellationError { throw CancellationError() }
            }
        }
        let response = try await rangeClient.fetch(
            from: candidates,
            range: range,
            headers: headers,
            // 候选可以重定向到第三方 CDN 或节点；跟随后的最后一跳成为这个 representation 的唯一来源。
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

    private func loadWithInitialization(
        from url: URL,
        indexRange: HTTPByteRange,
        headers: [String: String]
    ) async throws -> LoadedSegmentIndex {
        let response = try await rangeClient.fetch(
            from: [url],
            range: HTTPByteRange(start: 0, endInclusive: indexRange.endInclusive),
            headers: headers,
            followsMediaRedirects: true
        )
        try Task.checkCancellation()
        // 只有完整长度已知的精确 206 才能同时用于索引解析与后续 Range 响应，见 SECURITY-MODEL §4、§5。
        guard let length = response.contentRange.completeLength else {
            throw HTTPRangeResponseError.missingCompleteLength
        }
        let split = Int(indexRange.start)
        let index = try parser.parse(
            Data(response.body.dropFirst(split)),
            boxStartOffset: UInt64(indexRange.start)
        )
        var loaded = LoadedSegmentIndex(
            sourceURL: response.sourceURL,
            completeMediaLength: length,
            index: index
        )
        loaded.initialization = Data(response.body.prefix(split))
        return loaded
    }
}
