import BiliApplication
import BiliModels
import Foundation
import Observation

/// 侧栏「动态」行尾的新动态数：进程级一份，同一账户的各窗口显示同一个数，任一窗口读了动态列表，各窗口的数一起清零。
///
/// 由 App 的进程组装持有。拥有数值、它属于哪个账户、代次 `generation`、是否有读取在途与上次发出读取的时刻；不拥有读取入口与
/// 定时（各窗口用自己的读取入口调 `refresh`，定时与回到前台由 App 的窗口级轮询驱动），也不持有 Task：读取在调用方的 Task 里
/// await，同一时间只有一个在途，其余调用直接返回。只在主线程使用。
///
/// `generation` 在换账户（`refresh` 带来另一账户或未登录）与开始读动态列表第一页（`beginFeedRead`）时递增：读取开始时记下，
/// 结果回来时不同就丢弃，读列表之前发出、之后才回来的旧数与上一账户的数都不写回。列表读成功后 `finishFeedRead` 只在账户
/// 未变时清零。读取失败不改显示（轮询失败不打扰用户，也不参与账户复核：凭据失效由别处的读取发现，换号时这里随之清空）；
/// 被取消的读取不占用读取间隔。
@MainActor
@Observable
public final class DynamicUnreadCounter {
    /// 读列表第一页时记下的账户；读成功后账户没变才清零。
    public struct FeedRead: Sendable, Equatable {
        let accountID: Int64?
    }

    /// 当前账户的新动态数；未登录、还没读到时为 nil。
    public private(set) var count: Int?

    @ObservationIgnored private var account: AccountSessionScope = .unresolved
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var isReading = false
    @ObservationIgnored private var lastReadStart: ContinuousClock.Instant?
    @ObservationIgnored private let clock = ContinuousClock()

    /// 读哪种列表会让服务端清零新动态数：「全部」与「视频」会（实测：只读「视频」第一页也从 32 清到 0）；只读计数本身
    /// 不清零。「专栏」没测到（实测时计数本来是 0），本地不清零：服务端若也清零，下一次读取会读回 0，只是角标晚一些消失。
    static let clearingFilters: Set<DynamicFeedFilter> = [.all, .video]

    public init() {}

    /// 侧栏角标的文字；没有数或为 0 时为 nil，不显示。
    ///
    /// 到 `displayCap` 及以上显示加号：实测服务端给到 99 就不再往上加。
    public var badgeText: String? {
        guard let count, count > 0 else { return nil }
        return count >= Self.displayCap ? "\(Self.displayCap)+" : "\(count)"
    }

    private static let displayCap = 99

    /// 读一次新动态数；距上次发出读取不到 `minimumGap`、已有读取在途或未登录时不读。
    ///
    /// 先按 `scope` 对齐账户：换成另一账户或登出时清空数值并递增代次；`unresolved`（还在确认）不动。调用方给出窗口此刻的
    /// 账户范围与本窗口的读取入口。
    public func refresh(
        for scope: AccountSessionScope,
        minimumGap: Duration,
        read: () async throws -> Int
    ) async {
        synchronize(scope)
        guard case .signedIn = scope, !isReading else { return }
        let now = clock.now
        if let lastReadStart, now - lastReadStart < minimumGap { return }
        isReading = true
        let previousStart = lastReadStart
        lastReadStart = now
        let started = generation
        defer { isReading = false }
        let number: Int
        do {
            number = try await read()
        } catch {
            // 被取消（发起读取的窗口关了）时什么也没读到：放回间隔，别的窗口下一次轮询照常读。读取失败仍占用间隔，
            // 失败时不加快重试。
            if error is CancellationError || Task.isCancelled { lastReadStart = previousStart }
            return
        }
        guard number >= 0, generation == started else { return }
        count = number
    }

    /// 动态列表开始读第一页：会清零的列表种类返回凭据，并让此刻在途的计数读取作废；`scope` 是窗口此刻的账户范围。
    public func beginFeedRead(
        _ filter: DynamicFeedFilter,
        scope: AccountSessionScope
    ) -> FeedRead? {
        synchronize(scope)
        guard Self.clearingFilters.contains(filter), case .signedIn(let accountID) = account else {
            return nil
        }
        generation &+= 1
        return FeedRead(accountID: accountID)
    }

    /// 第一页读成功：服务端已清零，账户没变时本地也清零。
    public func finishFeedRead(_ read: FeedRead) {
        guard case .signedIn(let accountID) = account, accountID == read.accountID else { return }
        generation &+= 1
        count = 0
    }

    private func synchronize(_ scope: AccountSessionScope) {
        guard scope != .unresolved, scope != account else { return }
        account = scope
        generation &+= 1
        count = nil
        lastReadStart = nil
    }
}
