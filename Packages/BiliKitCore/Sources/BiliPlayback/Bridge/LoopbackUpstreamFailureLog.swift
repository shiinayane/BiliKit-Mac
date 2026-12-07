import BiliApplication
import Foundation
import Synchronization

/// 一个 loopback 会话最近几次上游媒体请求失败的节点类别与原因，供 item 失败时组成诊断短码。
///
/// 由所属的 `LoopbackPlaybackServer` 拥有，随 server 释放。记录时即经 `PlaybackFailureClassifier` 归类，
/// 不保留 URL；server 各连接的 Task 并发写入、engine 在主线程读取，都经 `Mutex`。见 SECURITY-MODEL §8。
final class LoopbackUpstreamFailureLog: Sendable {
    /// 保留的条数：够看出音视频两路或同一节点的反复失败，加上播放器错误后短码仍在一行左右。
    private static let capacity = 3
    /// 系统播放器等了这么久仍没等到上游响应头就断开时，记为 `STALL`。
    ///
    /// 卡住的节点常常等不到 URLSession 超时，播放器就先放弃，请求只会以取消结束；不记下来就看不出是哪类节点。
    /// 拖动与换档也会取消请求，但正常节点的响应头早已到达；调小会把这些取消误记为卡住，调大会漏掉播放器较早放弃的情形。
    private static let stalledResponseThreshold: Duration = .seconds(5)

    private let entries = Mutex<[PlaybackFailureDiagnostic.Detail]>([])

    /// 按发生顺序，最早的在前。
    var recent: [PlaybackFailureDiagnostic.Detail] {
        entries.withLock { $0 }
    }

    /// 与上一条相同的失败不重复记录，超出容量时丢弃最早的一条。
    func record(_ error: any Error, from url: URL) {
        append(PlaybackFailureClassifier.sourceFailure(error, from: url))
    }

    /// 下游在上游响应头到达之前断开；等待超过 `stalledResponseThreshold` 才记为卡住。
    func recordCancellation(from url: URL, waited: Duration) {
        guard waited >= Self.stalledResponseThreshold else { return }
        append(.source(PlaybackFailureClassifier.sourceKind(for: url), .stalled))
    }

    private func append(_ detail: PlaybackFailureDiagnostic.Detail) {
        entries.withLock { entries in
            guard entries.last != detail else { return }
            entries.append(detail)
            if entries.count > Self.capacity {
                entries.removeFirst()
            }
        }
    }
}
