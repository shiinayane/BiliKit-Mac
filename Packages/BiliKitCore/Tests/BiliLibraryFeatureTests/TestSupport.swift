import BiliApplication
import BiliModels
import Foundation
import Testing

@testable import BiliLibraryFeature

/// 本 target 共用的等待替身；各测试文件不再各自复制。

/// 可等待的事件计数：记录端 `signal()`，等待端挂起到计数达到目标；等待所在 Task 被取消时抛出
/// `CancellationError`。
actor TestEventCounter {
    private struct Waiter {
        let expectedCount: Int
        let continuation: CheckedContinuation<Void, any Error>
    }

    private var count = 0
    private var waiters: [UUID: Waiter] = [:]

    func signal() {
        count += 1
        let ready = waiters.filter { count >= $0.value.expectedCount }
        for (id, waiter) in ready where waiters.removeValue(forKey: id) != nil {
            waiter.continuation.resume()
        }
    }

    func wait(until expectedCount: Int) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if count >= expectedCount {
                    continuation.resume()
                } else if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters[id] = Waiter(
                        expectedCount: expectedCount,
                        continuation: continuation
                    )
                }
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(id)
            }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        waiters.removeValue(forKey: id)?.continuation.resume(
            throwing: CancellationError()
        )
    }
}

/// 资料库字符串目录里 `key` 的译文；卡片格式化测试按简体中文构造展示，默认取简体中文。
func localized(
    _ key: String.LocalizationValue,
    locale: Locale = Locale(identifier: "zh-Hans")
) -> String {
    String(localized: key, bundle: LibraryFeatureStrings.bundle, locale: locale)
}

func token(_ value: Int) -> WatchHistoryContinuation {
    WatchHistoryContinuation(rawValue: "fixture-\(value)")
}

/// UseCase 跳过 3 个空页后把第 4 个空页的 continuation 交给用户显式继续。
func emptyPagesEnding(
    at manual: WatchHistoryContinuation
) -> [Result<WatchHistoryPage, any Error>] {
    [token(901), token(902), token(903), manual].map {
        .success(WatchHistoryPage(items: [], continuation: $0))
    }
}

/// 列表模型的游标：默认条件（「全部」、不搜索）下的这一页位置。
func historyRequest(_ continuation: WatchHistoryContinuation) -> WatchHistoryRequest {
    WatchHistoryRequest(continuation: continuation)
}

func item(_ bvid: String) -> WatchHistoryItem {
    WatchHistoryItem(
        id: bvid,
        title: "手写历史条目",
        coverURL: nil,
        owner: VideoOwner(id: 1, name: "测试作者"),
        viewedAt: Date(timeIntervalSince1970: 1_700_000_000),
        content: .video(bvid: bvid, progressSeconds: 10, durationSeconds: 100, firstPageCID: nil)
    )
}

/// 本 target 唯一的观看历史仓库替身：按序返回结果，可让指定调用挂起到测试放行。
actor HistoryRepositoryStub: WatchHistoryRepository {
    private var results: [Result<WatchHistoryPage, any Error>]
    private let suspendedCalls: Set<Int>
    private var callCount = 0
    private var continuations: [WatchHistoryContinuation?] = []
    /// 每次读取的条件，按调用顺序。
    private(set) var queries: [WatchHistoryQuery] = []
    private let callEvents = TestEventCounter()
    private let cancellationEvents = TestEventCounter()
    private var releaseWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]
    private var releasedCalls: Set<Int> = []

    init(
        results: [Result<WatchHistoryPage, any Error>],
        suspendedCalls: Set<Int> = []
    ) {
        self.results = results
        self.suspendedCalls = suspendedCalls
    }

    func watchHistory(
        _ query: WatchHistoryQuery,
        after continuation: WatchHistoryContinuation?,
        pageSize: Int
    ) async throws -> WatchHistoryPage {
        callCount += 1
        let currentCall = callCount
        continuations.append(continuation)
        queries.append(query)
        await callEvents.signal()
        guard !results.isEmpty else { throw ContentApplicationError.invalidResponse }
        let result = results.removeFirst()
        if suspendedCalls.contains(currentCall), !releasedCalls.contains(currentCall) {
            // 挂起期间忽略取消以模拟迟到结果，但记录取消事件供测试确认旧请求已被取消。
            await withTaskCancellationHandler {
                await withCheckedContinuation {
                    releaseWaiters[currentCall, default: []].append($0)
                }
            } onCancel: {
                Task { await self.cancellationEvents.signal() }
            }
        }
        return try result.get()
    }

    func observedContinuations() -> [WatchHistoryContinuation?] {
        continuations
    }

    func waitUntilCallCount(_ expectedCount: Int) async throws {
        do {
            try await callEvents.wait(until: expectedCount)
        } catch {
            releaseAllCalls()
            throw error
        }
    }

    func waitUntilCancellationCount(_ expectedCount: Int) async throws {
        do {
            try await cancellationEvents.wait(until: expectedCount)
        } catch {
            releaseAllCalls()
            throw error
        }
    }

    func releaseCall(_ call: Int) {
        releasedCalls.insert(call)
        let pending = releaseWaiters.removeValue(forKey: call) ?? []
        for waiter in pending {
            waiter.resume()
        }
    }

    private func releaseAllCalls() {
        releasedCalls.formUnion(suspendedCalls)
        let pending = releaseWaiters.values.flatMap { $0 }
        releaseWaiters.removeAll(keepingCapacity: false)
        for waiter in pending {
            waiter.resume()
        }
    }
}

func laterItem(
    _ bvid: String,
    unavailability: LibraryItemUnavailability? = nil
) -> WatchLaterItem {
    WatchLaterItem(
        bvid: bvid,
        title: "手写稍后再看条目",
        coverURL: nil,
        owner: VideoOwner(id: 1, name: "测试作者"),
        durationSeconds: 100,
        progress: .notStarted,
        addedAt: Date(timeIntervalSince1970: 1_700_000_000),
        unavailability: unavailability
    )
}

func laterPage(
    _ bvids: [String],
    page: Int,
    next: Int?,
    total: Int = 0
) -> Result<WatchLaterPage, any Error> {
    .success(
        WatchLaterPage(
            items: bvids.map { laterItem($0) },
            pageNumber: page,
            nextPageNumber: next,
            totalCount: total
        )
    )
}

/// 本 target 唯一的稍后再看仓库替身：按序返回结果并记录请求，可让指定调用挂起到测试放行。
actor WatchLaterRepositoryStub: WatchLaterRepository {
    private var results: [Result<WatchLaterPage, any Error>]
    private let suspendedCalls: Set<Int>
    private var callCount = 0
    private(set) var requests: [WatchLaterRequest] = []
    var requestedPages: [Int] { requests.map(\.page) }
    private let callEvents = TestEventCounter()
    private var releaseWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var releasedCalls: Set<Int> = []

    init(results: [Result<WatchLaterPage, any Error>], suspendedCalls: Set<Int> = []) {
        self.results = results
        self.suspendedCalls = suspendedCalls
    }

    func watchLater(request: WatchLaterRequest) async throws -> WatchLaterPage {
        callCount += 1
        let currentCall = callCount
        requests.append(request)
        await callEvents.signal()
        guard !results.isEmpty else { throw ContentApplicationError.invalidResponse }
        let result = results.removeFirst()
        if suspendedCalls.contains(currentCall), !releasedCalls.contains(currentCall) {
            // 挂起期间忽略取消以模拟迟到结果。
            await withCheckedContinuation { releaseWaiters[currentCall] = $0 }
        }
        return try result.get()
    }

    func waitUntilCallCount(_ expectedCount: Int) async throws {
        try await callEvents.wait(until: expectedCount)
    }

    func releaseCall(_ call: Int) {
        releasedCalls.insert(call)
        releaseWaiters.removeValue(forKey: call)?.resume()
    }
}

/// 一条视频动态：动态 ID 与视频的 BV 号分开给，重复视频也能有不同的动态。
func dynamicItem(id: String, bvid: String) throws -> DynamicItem {
    DynamicItem(
        id: try #require(DynamicID(rawValue: id)),
        content: DynamicContent(
            author: DynamicAuthor(memberID: 1, name: "动态作者"),
            body: .video(DynamicVideo(bvid: bvid, title: "动态视频 \(bvid)"))
        ),
        stats: DynamicStats(forwardCount: 0, commentCount: 0, likeCount: 0, viewerLiked: false)
    )
}

/// 本 target 唯一的动态流仓库替身：按序返回结果并记录请求的游标，可让指定调用挂起到测试放行；未读数恒为 0。
actor DynamicFeedRepositoryStub: DynamicFeedRepository {
    private var results: [Result<DynamicFeedRemotePage, any Error>]
    private let suspendedCalls: Set<Int>
    private(set) var cursors: [DynamicFeedCursor] = []
    private let callEvents = TestEventCounter()
    private var releaseWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
    private var releasedCalls: Set<Int> = []

    init(results: [Result<DynamicFeedRemotePage, any Error>], suspendedCalls: Set<Int> = []) {
        self.results = results
        self.suspendedCalls = suspendedCalls
    }

    func page(_ cursor: DynamicFeedCursor) async throws -> DynamicFeedRemotePage {
        cursors.append(cursor)
        let currentCall = cursors.count
        await callEvents.signal()
        guard !results.isEmpty else { throw ContentApplicationError.invalidResponse }
        let result = results.removeFirst()
        if suspendedCalls.contains(currentCall), !releasedCalls.contains(currentCall) {
            // 挂起期间忽略取消以模拟迟到结果。
            await withCheckedContinuation { releaseWaiters[currentCall] = $0 }
        }
        return try result.get()
    }

    func waitUntilCallCount(_ expectedCount: Int) async throws {
        try await callEvents.wait(until: expectedCount)
    }

    func releaseCall(_ call: Int) {
        releasedCalls.insert(call)
        releaseWaiters.removeValue(forKey: call)?.resume()
    }

    func unreadCount() async throws -> Int {
        0
    }
}

/// 本 target 唯一的专栏正文仓库替身：按动态 ID 返回结果，`suspendedIDs` 里的读取挂起到测试放行；记录请求与返回的次数。
actor DynamicArticleRepositoryStub: DynamicArticleRepository {
    private let results: [String: DynamicArticleReading]
    private var suspendedIDs: Set<String>
    private var waiters: [String: CheckedContinuation<Void, Never>] = [:]
    private(set) var requestedIDs: [String] = []
    private let callEvents = TestEventCounter()
    private let returnEvents = TestEventCounter()

    init(results: [String: DynamicArticleReading], suspendedIDs: Set<String> = []) {
        self.results = results
        self.suspendedIDs = suspendedIDs
    }

    func article(id: DynamicID) async throws -> DynamicArticleReading {
        requestedIDs.append(id.rawValue)
        await callEvents.signal()
        if suspendedIDs.contains(id.rawValue) {
            await withCheckedContinuation { waiters[id.rawValue] = $0 }
        }
        defer { Task { await returnEvents.signal() } }
        guard let result = results[id.rawValue] else { throw ContentApplicationError.unavailable }
        return result
    }

    func release(_ id: String) {
        suspendedIDs.remove(id)
        waiters.removeValue(forKey: id)?.resume()
    }

    func waitUntilCallCount(_ expectedCount: Int) async throws {
        try await callEvents.wait(until: expectedCount)
    }

    func waitUntilReturnCount(_ expectedCount: Int) async throws {
        try await returnEvents.wait(until: expectedCount)
    }
}

/// 本 target 唯一的评论仓库替身：每次读取都失败（动态详情的测试不看评论）。
struct CommentRepositoryStub: CommentRepository {
    func rootComments(
        for subject: CommentSubjectIdentity,
        sort: CommentSort,
        after continuation: CommentContinuation?
    ) async throws -> CommentRootPage {
        throw CommentReadError.unavailable
    }

    func replies(
        for subject: CommentSubjectIdentity,
        rootID: CommentID,
        page: Int,
        pageSize: Int
    ) async throws -> CommentReplyPage {
        throw CommentReadError.unavailable
    }

    func dialog(
        for subject: CommentSubjectIdentity,
        rootID: CommentID,
        dialogID: CommentID,
        fromFloor: Int?,
        pageSize: Int
    ) async throws -> CommentDialogPage {
        throw CommentReadError.unavailable
    }
}
