@preconcurrency import AVFoundation
import Foundation

/// 等待 item 到 `readyToPlay`；失败时只报告错误类型名，不带 URL 等细节（见 SECURITY-MODEL §8）。
///
/// 诊断短码不从这里的错误取：engine 在释放 item 之前经 `PlaybackFailureClassifier` 从 item 本身读取。
enum AVPlayerItemReadiness {
    static func wait(untilReady item: AVPlayerItem) async throws {
        let (statuses, continuation) = AsyncStream.makeStream(of: AVPlayerItem.Status.self)
        let observation = item.observe(
            \.status,
            options: [.initial, .new]
        ) { observedItem, _ in
            continuation.yield(observedItem.status)
        }
        defer {
            observation.invalidate()
            continuation.finish()
        }

        for await status in statuses {
            try Task.checkCancellation()
            switch status {
            case .readyToPlay:
                return
            case .failed:
                let errorType =
                    item.error.map {
                        String(reflecting: type(of: $0))
                    } ?? "UnknownAVPlayerItemError"
                throw AVPlayerEngineError.itemFailed(errorType: errorType)
            case .unknown:
                continue
            @unknown default:
                throw AVPlayerEngineError.itemFailed(
                    errorType: "UnknownAVPlayerItemStatus"
                )
            }
        }
        throw CancellationError()
    }
}
