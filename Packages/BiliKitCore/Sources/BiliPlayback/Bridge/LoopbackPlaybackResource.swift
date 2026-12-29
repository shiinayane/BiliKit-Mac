import BiliModels
import BiliNetworking
import Foundation
import Synchronization

/// DASH 分段的远端来源：构造时校验来源与正长度，见 SECURITY-MODEL §4、§5。
///
/// `sourceURL` 是 SIDX 读取成功的地址：接口给出的候选或它重定向到的最后一跳，按
/// `BiliMediaCDNURLPolicy.allowsSource` 复核。
public struct LoopbackRemoteResource: Sendable, Equatable {
    public let sourceURL: URL
    public let contentLength: Int64
    public let contentType: String
    public let headers: [String: String]

    /// 仅随该 route 存活，文件长度和来源与索引一起固定，见 SECURITY-MODEL §5。
    fileprivate private(set) var initialization: Data?

    /// 仅指定视频档的媒体正文可以分块，起点之前的 init 和索引保持单次读取。
    fileprivate private(set) var serialMediaStart: Int64?

    /// 桥接层仅为已有完整文件长度的索引登记音视频路由。
    init(
        index: LoadedSegmentIndex,
        contentLength: Int64,
        contentType: String,
        headers: [String: String]
    ) throws {
        try self.init(
            sourceURL: index.sourceURL,
            contentLength: contentLength,
            contentType: contentType,
            headers: headers
        )
        initialization = index.initialization
    }

    /// 由播放桥按 SIDX 最终命中的主机登记视频路由，线路偏好不保证该来源可用。
    init(
        video: LoadedVideoVariant,
        dynamicRange: VideoDynamicRangeMetadata?,
        headers: [String: String]
    ) throws {
        try self.init(
            index: video.index,
            contentLength: video.completeMediaLength,
            contentType: video.representation.mimeType,
            headers: headers
        )
        // PQ 和 HLG 也可能是杜比视界的基础层，排除带杜比补充编码或指定编码的 init。
        if video.representation.id == MediaRepresentation.hdrTrueColorID,
            let dynamicRange, dynamicRange.supplementalCodecs == nil,
            dynamicRange.requiredCodecs == nil,
            PlaybackSourceClassifier.category(for: sourceURL) == .akamai
        {
            serialMediaStart = video.index.index.references.first?.byteRange.start
        }
    }

    public init(
        sourceURL: URL,
        contentLength: Int64,
        contentType: String,
        headers: [String: String] = [:]
    ) throws {
        guard BiliMediaCDNURLPolicy().allowsSource(sourceURL) else {
            throw LoopbackPlaybackServerError.invalidRemoteSource
        }
        guard contentLength > 0 else {
            throw LoopbackPlaybackServerError.invalidContentLength(contentLength)
        }

        self.sourceURL = sourceURL
        self.contentLength = contentLength
        self.contentType = contentType
        self.headers = headers
    }
}

/// 单个 progressive item 的来源选择状态。
///
/// 首个通过响应头验证的上游地址（候选或它重定向到的最后一跳）会固定给后续 Range，之后不再跟随重定向；
/// 选中的来源只经 `Mutex` 读写。
public final class LoopbackProgressiveResource: Sendable, Equatable {
    public let candidateURLs: [URL]
    public let contentLength: Int64
    public let contentType: String
    public let allowedUpstreamContentTypes: Set<String>
    public let headers: [String: String]

    private let selectedSourceURL = Mutex<URL?>(nil)

    public init(
        candidateURLs: [URL],
        contentLength: Int64,
        contentType: String,
        allowsOctetStreamWithContainerEvidence: Bool,
        headers: [String: String] = [:]
    ) throws {
        let mediaURLPolicy = BiliMediaCDNURLPolicy()
        guard !candidateURLs.isEmpty,
            candidateURLs.allSatisfy(mediaURLPolicy.allowsSource)
        else {
            throw LoopbackPlaybackServerError.invalidProgressiveSource
        }
        guard contentLength > 0 else {
            throw LoopbackPlaybackServerError.invalidContentLength(contentLength)
        }
        guard contentType.caseInsensitiveCompare("video/mp4") == .orderedSame else {
            throw LoopbackPlaybackServerError.invalidProgressiveSource
        }
        self.candidateURLs = candidateURLs
        self.contentLength = contentLength
        self.contentType = contentType.lowercased()
        var allowed = Set([self.contentType])
        // 上游 Content-Type 只接受 `video/mp4`；调用方已有 MP4 容器证据时另外接受
        // `application/octet-stream`，见 SECURITY-MODEL §4。
        if allowsOctetStreamWithContainerEvidence {
            allowed.insert("application/octet-stream")
        }
        allowedUpstreamContentTypes = allowed
        self.headers = headers.removingCredentialAndRangeHeaders()
    }

    public static func == (
        lhs: LoopbackProgressiveResource,
        rhs: LoopbackProgressiveResource
    ) -> Bool {
        lhs === rhs
    }

    /// 已固定来源时只剩它且不跟随重定向，否则按顺序返回全部候选并允许跟随；同一次锁内读出。
    var eligibleSources: (urls: [URL], followsRedirects: Bool) {
        selectedSourceURL.withLock { selectedSourceURL in
            selectedSourceURL.map { ([$0], false) } ?? (candidateURLs, true)
        }
    }

    /// 由 server 在上游响应头通过验证、向 AVPlayer 发出 206 之前调用；`resolved` 是实际回了 206 的地址。
    ///
    /// 首个调用胜出，`resolved` 固定给后续 Range，之后只有同一地址返回 true；返回 false 时 server
    /// 放弃这个上游响应，改向已固定的地址重放一次同一 Range。`resolved` 可能来自重定向，固定前再过一次
    /// `allowsSource`，见 SECURITY-MODEL §4。
    func select(candidate: URL, resolved: URL) -> Bool {
        selectedSourceURL.withLock { selectedSourceURL in
            if let selectedSourceURL {
                return selectedSourceURL == resolved
            }
            guard candidateURLs.contains(candidate),
                BiliMediaCDNURLPolicy().allowsSource(resolved)
            else { return false }
            selectedSourceURL = resolved
            return true
        }
    }
}

/// 生成资源的配置错误、生成正文长度不合规与重试次数用尽。
public enum LoopbackGeneratedResourceError: Error, Sendable, Equatable {
    case invalidMaximumContentLength(Int)
    case invalidMaximumLoadAttempts(Int)
    case invalidGeneratedContentLength(Int)
    case loadAttemptsExhausted
}

/// 首次请求时生成正文；成功后只缓存于当前 loopback 会话，失败可由后续请求重试。
///
/// 拥有在途生成 Task 与缓存正文，状态只经 `Mutex` 访问：Task 在锁内创建并登记，等待在锁外。
/// generation 在每次开始生成与 `cancel()` 时递增；生成结束时与之比对，不一致即丢弃结果，旧生成不会
/// 写回缓存或清掉新的在途 Task。`cancel()` 之后的请求都以取消失败。
public final class LoopbackGeneratedResource: Sendable, Equatable {
    public let contentType: String

    /// 锁内状态：generation、剩余生成次数、是否已作废、缓存正文与在途生成 Task（见类型注释）。
    private struct State {
        var generation: UInt64 = 0
        var remainingLoadAttempts: Int
        var invalidated = false
        var cachedBody: Data?
        var loadTask: Task<Data, any Error>?
    }

    private let state: Mutex<State>
    private let maximumContentLength: Int
    private let loader: @Sendable () async throws -> Data

    public init(
        contentType: String,
        maximumContentLength: Int,
        maximumLoadAttempts: Int = 2,
        loader: @escaping @Sendable () async throws -> Data
    ) throws {
        guard maximumContentLength > 0 else {
            throw LoopbackGeneratedResourceError.invalidMaximumContentLength(
                maximumContentLength
            )
        }
        guard maximumLoadAttempts > 0 else {
            throw LoopbackGeneratedResourceError.invalidMaximumLoadAttempts(
                maximumLoadAttempts
            )
        }
        self.contentType = contentType
        self.maximumContentLength = maximumContentLength
        state = Mutex(State(remainingLoadAttempts: maximumLoadAttempts))
        self.loader = loader
    }

    public static func == (
        lhs: LoopbackGeneratedResource,
        rhs: LoopbackGeneratedResource
    ) -> Bool {
        lhs === rhs
    }

    /// 由 server 在响应前调用：有缓存直接返回，有在途生成就等它，否则在剩余次数内开始一次新生成。
    ///
    /// `cancel()` 之后或次数用尽时失败；生成出的正文为空或超过上限也算失败。
    func resolve() async throws -> Data {
        let pending = state.withLock { state -> (UInt64, Task<Data, any Error>, Data?) in
            guard !state.invalidated else {
                return (state.generation, Task { throw CancellationError() }, nil)
            }
            if let cachedBody = state.cachedBody {
                let cached = cachedBody
                return (state.generation, Task { cached }, cached)
            }
            if let loadTask = state.loadTask {
                return (state.generation, loadTask, nil)
            }
            guard state.remainingLoadAttempts > 0 else {
                return (
                    state.generation,
                    Task {
                        throw LoopbackGeneratedResourceError.loadAttemptsExhausted
                    },
                    nil
                )
            }
            state.remainingLoadAttempts -= 1
            state.generation &+= 1
            let loadGeneration = state.generation
            let task = Task {
                try await generateAndCache(generation: loadGeneration)
            }
            state.loadTask = task
            return (state.generation, task, nil)
        }
        if let cached = pending.2 {
            return cached
        }

        let body = try await pending.1.value
        try Task.checkCancellation()
        return body
    }

    private func generateAndCache(generation loadGeneration: UInt64) async throws -> Data {
        do {
            let body = try await loader()
            guard !body.isEmpty, body.count <= maximumContentLength else {
                throw LoopbackGeneratedResourceError.invalidGeneratedContentLength(
                    body.count
                )
            }
            let accepted = state.withLock { state -> Bool in
                guard state.generation == loadGeneration, !state.invalidated else {
                    return false
                }
                state.cachedBody = body
                state.loadTask = nil
                return true
            }
            guard accepted else { throw CancellationError() }
            return body
        } catch {
            state.withLock { state in
                if state.generation == loadGeneration {
                    state.loadTask = nil
                }
            }
            throw error
        }
    }

    /// 由 server `stop` 调用：作废缓存并取消在途生成，之后的 `resolve` 都以取消失败。
    func cancel() {
        let task = state.withLock { state -> Task<Data, any Error>? in
            state.generation &+= 1
            state.invalidated = true
            state.cachedBody = nil
            let task = state.loadTask
            state.loadTask = nil
            return task
        }
        task?.cancel()
    }
}

/// loopback route 背后的资源：内存正文、DASH 远端分段、按需生成的正文或 progressive 文件。
public enum LoopbackPlaybackResource: Sendable, Equatable {
    case inMemory(data: Data, contentType: String)
    case remote(LoopbackRemoteResource)
    case generated(LoopbackGeneratedResource)
    case progressive(LoopbackProgressiveResource)

    /// Akamai 长请求在首段之后可能显著降速，8 MiB 保留首段吞吐，也限制串行请求的额外往返。
    private static let akamaiBlockLength: Int64 = 8 * 1_024 * 1_024

    /// server 已按完整文件长度验证请求区间；DASH 只复用精确命中的 init，其他区间不拼接，见 SECURITY-MODEL §5。
    func localBody(for range: HTTPByteRange?) -> Data? {
        switch self {
        case .inMemory(let data, _):
            guard let range else { return data }
            return data.subdata(in: Int(range.start)..<(Int(range.endInclusive) + 1))
        case .remote(let remote):
            guard let range, range.start == 0, let data = remote.initialization,
                range.length == UInt64(data.count)
            else { return nil }
            return data
        case .generated, .progressive:
            return nil
        }
    }

    /// 服务一个下游 Range，逐块等待上游读取和下游写入完成，沿用连接 Task 的取消。
    ///
    /// 调用方只在首块回送原请求的响应头。每块都须验证同一来源、完整长度和精确区间，见 SECURITY-MODEL §4、§5。
    func forEachUpstreamRange(
        in range: HTTPByteRange,
        forward: (HTTPByteRange) async throws -> Void
    ) async throws {
        guard case .remote(let remote) = self,
            let mediaStart = remote.serialMediaStart,
            range.start >= mediaStart, range.length > Self.akamaiBlockLength
        else {
            return try await forward(range)
        }
        var start = range.start
        while true {
            try Task.checkCancellation()
            // 先计算剩余跨度，避免接近 Int64.max 的末块先相加再截断时溢出。
            let end = start + min(range.endInclusive - start, Self.akamaiBlockLength - 1)
            try await forward(HTTPByteRange(start: start, endInclusive: end))
            if end == range.endInclusive { return }
            start = end + 1
        }
    }

    /// `.generated` 没有固定长度，server 必须先 `resolve` 成内存正文再取。
    var contentLength: Int64 {
        switch self {
        case .inMemory(let data, _):
            Int64(data.count)
        case .remote(let resource):
            resource.contentLength
        case .generated:
            preconditionFailure("Generated resources must be resolved before responding")
        case .progressive(let resource):
            resource.contentLength
        }
    }

    var contentType: String {
        switch self {
        case .inMemory(_, let contentType):
            contentType
        case .remote(let resource):
            resource.contentType
        case .generated(let resource):
            resource.contentType
        case .progressive(let resource):
            resource.contentType
        }
    }
}

/// 一条待登记的 route：session path 下的相对路径与它的资源，供成批原子登记。
public struct LoopbackRouteRegistration: Sendable, Equatable {
    public let relativePath: String
    public let resource: LoopbackPlaybackResource

    public init(
        relativePath: String,
        resource: LoopbackPlaybackResource
    ) {
        self.relativePath = relativePath
        self.resource = resource
    }
}

/// loopback server 的启动、route 登记、请求解析与来源校验错误。
public enum LoopbackPlaybackServerError: Error, Sendable, Equatable {
    case invalidContentLength(Int64)
    case invalidRoute(String)
    case duplicateRoute(String)
    case notStarted
    case listenerFailed(String)
    case invalidHTTPRequest
    case invalidProgressiveSource
    case invalidRemoteSource
}
