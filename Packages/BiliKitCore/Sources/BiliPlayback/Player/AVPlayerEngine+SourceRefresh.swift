@preconcurrency import AVFoundation
import BiliApplication
import BiliModels
import Foundation

/// 换源：继续播放与拖动前的过期检查、播放中失败的接手、换源请求，以及在原位置重建 item。
///
/// 只写本 engine 的 `sourceExpiry`、`pendingSourceRefresh`、`failureRefreshIntent`、`sourceRefreshResumesPlayback`
/// 与 `mediaSelectionGroups`，并经 `install` 复用 load 的准备、回退阶梯与清理。换源请求只是事件：重取 playurl 的是
/// 订阅方（`VideoViewModel`），它调用 `refreshSource` 或 `stop`。
extension AVPlayerEngine {
    public func refreshSource(
        _ playback: VideoPlayback,
        identity: PlaybackItemIdentity,
        intent: PlaybackLoadIntent
    ) async throws {
        guard loadIntent == intent,
            timeline.currentSnapshot.identity == identity,
            let item = player.currentItem
        else { throw CancellationError() }
        // 选择要在释放旧 item 前记下；位置与是否播放优先取被推迟的意图（拖动目标、等待期间的暂停）。
        let snapshot = timeline.currentSnapshot
        let continuation = PlaybackSourceContinuation(
            positionSeconds: pendingSourceRefresh?.positionSeconds
                ?? Self.validSeconds(player.currentTime()) ?? snapshot.positionSeconds,
            resumesPlayback: pendingSourceRefresh?.resumesPlayback
                ?? Self.isPlaybackActive(snapshot.state),
            mediaSelection: mediaSelectionGroups.snapshot(
                of: item,
                subtitlePreference: lastSubtitleSelection
            )
        )
        try await install(
            PlaybackRequest(
                media: playback.media,
                mediaHeaders: playback.mediaHeaders,
                startPositionSeconds: continuation.positionSeconds,
                mediaExpiresAt: playback.mediaExpiresAt
            ),
            identity: identity,
            intent: intent,
            continuing: continuation
        )
    }

    /// 继续播放或拖动前的过期检查：地址已过期或即将过期时停住播放器、记下被推迟的意图并请求换源。
    ///
    /// `resumesPlayback` 为 nil 表示沿用当前状态（拖动不改变是否在播放）；`targetSeconds` 为 nil 表示从当前位置继续。
    /// 已在等待换源时只改写被推迟的意图，并再发一次事件：订阅方若已丢弃上一次（例如当时页面还没就绪），用户
    /// 再操作一次仍能触发换源。返回 true 表示这次动作已被接管，调用方不得再动旧 item。
    func deferToSourceRefresh(resumesPlayback: Bool?, targetSeconds: Double?) -> Bool {
        let snapshot = timeline.currentSnapshot
        guard player.currentItem != nil,
            let identity = snapshot.identity,
            let intent = loadIntent,
            pendingSourceRefresh != nil || sourceExpiry.requiresRefresh(at: Date())
        else { return false }
        let pending = PendingSourceRefresh(
            positionSeconds: targetSeconds
                ?? pendingSourceRefresh?.positionSeconds
                ?? Self.validSeconds(player.currentTime()) ?? snapshot.positionSeconds,
            resumesPlayback: resumesPlayback
                ?? pendingSourceRefresh?.resumesPlayback
                ?? Self.isPlaybackActive(snapshot.state)
        )
        requestSourceRefresh(pending, identity: identity, intent: intent)
        return true
    }

    /// adapter 在当前 item 就绪后失败、写 failed 之前调用：已在等待换源、地址已过期或即将过期，或这次加载还没
    /// 因失败换过源时，改为请求换源并返回 true。
    ///
    /// 播放中失败多半是固定的来源节点中途失效或地址过期；重取 playurl 会重新选来源，从原处接续，不必让用户回到
    /// 失败页手动重试。不区分原因：解码等与来源无关的失败换源后会再失败一次，只多一次 playurl 请求。
    ///
    /// 两道上限各管一类，合起来不会循环换源：地址未过期的失败每次加载只接手一次（`failureRefreshIntent`）；地址
    /// 过期引起的失败不受这一次限制（之前因节点失效换过源的长视频播到新地址过期仍要换源），由
    /// `PlaybackSourceExpiry` 保证换源得到的 item 一就绪就在余量内时不再检查。凡是失败引起的换源都记下 intent，
    /// 包括走过期分支的：起播时地址已过期、换源后又失败的 item 按失败报告，代价是它之后的节点失效也不再自动换源。
    /// 已在等待换源时只再发一次事件。失败的 item 留在播放器上直到换源或 `stop`，换源时还要从它读选择；诊断在这里
    /// 取得、随事件交给订阅方。
    func recoverFromSourceFailure(
        _ snapshot: PlaybackTimelineSnapshot,
        error: (any Error)?
    ) -> Bool {
        guard let identity = snapshot.identity,
            let intent = loadIntent,
            pendingSourceRefresh != nil || sourceExpiry.requiresRefresh(at: Date())
                || failureRefreshIntent != intent
        else { return false }
        failureRefreshIntent = intent
        requestSourceRefresh(
            pendingSourceRefresh
                ?? PendingSourceRefresh(
                    positionSeconds: snapshot.positionSeconds,
                    resumesPlayback: Self.isPlaybackActive(snapshot.state)
                ),
            identity: identity,
            intent: intent,
            failureDiagnostic: currentItemFailureDiagnostic(error)
        )
        return true
    }

    /// 就绪 item 的收尾：读选项组；换源时选回音轨与字幕、progressive 定位到原处；建立地址有效期；标记就绪；
    /// 换源前在播放、重建期间也没有暂停的继续播放。
    ///
    /// 选择在标记就绪与开播之前恢复，播放器不会先用默认音轨出声。每次 await 之后比对 generation。
    func finishInstalling(
        _ item: AVPlayerItem,
        expiresAt: Date?,
        isProgressive: Bool,
        continuing continuation: PlaybackSourceContinuation?,
        generation: UUID
    ) async throws {
        let groups =
            isProgressive
            ? NativeMediaSelectionGroups.none
            : await NativeMediaSelectionGroups.load(from: item.asset)
        try requireCurrentLoad(generation)
        mediaSelectionGroups = groups
        if let continuation {
            groups.restore(continuation.mediaSelection, on: item)
            lastSubtitleSelection = continuation.mediaSelection.subtitlePreference
            // progressive 没有 playlist 的起播位置，只能就绪后 seek 回去。
            if isProgressive, continuation.positionSeconds > 0 {
                _ = await seek(to: continuation.positionSeconds, tolerance: .zero)
                try requireCurrentLoad(generation)
            }
        }
        sourceExpiry = PlaybackSourceExpiry(
            expiresAt: expiresAt,
            installedAt: Date(),
            isReplacement: continuation != nil
        )
        timeline.markReady(duration: item.duration)
        if continuation != nil, sourceRefreshResumesPlayback {
            timeline.play()
        }
    }

    private func requestSourceRefresh(
        _ pending: PendingSourceRefresh,
        identity: PlaybackItemIdentity,
        intent: PlaybackLoadIntent,
        failureDiagnostic: PlaybackFailureDiagnostic? = nil
    ) {
        pendingSourceRefresh = pending
        timeline.pause()
        sourceRefreshEvents.yield(
            PlaybackSourceRefreshEvent(
                identity: identity,
                intent: intent,
                positionSeconds: pending.positionSeconds,
                failureDiagnostic: failureDiagnostic
            )
        )
    }

    private func requireCurrentLoad(_ generation: UUID) throws {
        try Task.checkCancellation()
        guard loadGeneration == generation else { throw CancellationError() }
    }

    private static func isPlaybackActive(_ state: PlaybackTimelineState) -> Bool {
        state == .playing || state == .buffering
    }
}
