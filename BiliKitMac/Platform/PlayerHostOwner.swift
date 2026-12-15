import AppKit
import BiliApplication

/// 窗口持有一个播放器宿主，页面卸载时只摘下它，换片兼容处理见 ARCHITECTURE「播放页布局」。
///
/// 持有画中画交接和写入结果的显示入口，每个新宿主都接到同一份。player、弹幕 renderer 与 controller 归窗口组装。
/// 换宿主时先拆旧的再建新的，避免两套观察与弹幕时钟同时绑定。关窗时由 `WindowComposition.close()` 在关闭播放
/// 之后调用 `close()`；之后的迟到挂载只得到不留住的临时宿主，由容器卸载时拆除。
@MainActor
final class PlayerHostOwner {
    /// 仅在已验证悬停后控制条不再自动隐藏的系统上承担重建成本，见 ARCHITECTURE「播放页布局」。
    static let needsHostReplacement: Bool = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return version.majorVersion == 27 && version.minorVersion == 3
    }()

    private var host: NativePlayerHostView?
    private var hostIdentity: PlaybackItemIdentity?
    private var isClosed = false
    /// 窗口的画中画状态与「还原」交接；宿主创建前就在，导航在窗口组装时接上。
    let pictureInPicture = PlayerPictureInPicture()
    /// 窗口的写入结果交给播放器的一面；窗口组装在构造写入协调者后接上，宿主创建时交给它。
    var writeResults: PlayerWriteResults?

    /// 容器挂载和更新时传入已安装的媒体身份，加载中和失败时的 nil 不抹掉上一次成功安装的身份。
    ///
    /// 全屏和画中画交接期间保留旧身份，等 AVKit 归还视图后由容器按最新身份重新判断。
    func host(
        for identity: PlaybackItemIdentity?,
        making make: () -> NativePlayerHostView
    ) -> NativePlayerHostView {
        if Self.needsHostReplacement, let identity, !isClosed {
            if let host, let hostIdentity, hostIdentity != identity {
                guard !host.presentation.isDetached else { return host }
                discardHost()
            }
            hostIdentity = identity
        }
        if let host { return host }
        let created = make()
        if !isClosed {
            created.pictureInPicture = pictureInPicture
            created.writeResults = writeResults
            host = created
        }
        return created
    }

    /// `view` 是否是本 owner 留住的宿主；容器卸载时据此决定只摘下还是整个拆除。
    func retains(_ view: NativePlayerHostView) -> Bool {
        host === view
    }

    /// 关窗时调用一次，重复调用不再动作。
    func close() {
        guard !isClosed else { return }
        isClosed = true
        discardHost()
    }

    private func discardHost() {
        host?.tearDown()
        host?.removeFromSuperview()
        host = nil
        hostIdentity = nil
    }
}

/// 窗口的写入结果交给播放器的一面：AVKit 独立全屏时结果改在播放器上显示，主窗口底部的胶囊在全屏窗口里看不到。
///
/// 由窗口组装用写入协调者构造，经 `PlayerHostOwner` 交给宿主。读取的几项都在浮层求值或按键时调用，读的是写入协调者的
/// Observable 状态（结果变化会让浮层刷新）：`isOnPlayer` 是结果此刻是否显示在播放器上，`latestSequence` 是最新一条结果的
/// 序号（不论显示在哪），`current` 只在结果显示在播放器上时给出正在显示的那条。`presentOnPlayer` 由宿主在进入、退出全屏、
/// 挂上与摘下播放页、拆除时调用；不在播放页上时必须交回窗口，否则全屏中离开播放页会把之后的结果都留在已不显示的播放器上。
struct PlayerWriteResults {
    let isOnPlayer: @MainActor () -> Bool
    let latestSequence: @MainActor () -> UInt64
    let current: @MainActor () -> AccountWriteReport?
    let presentOnPlayer: @MainActor (Bool) -> Void
}
