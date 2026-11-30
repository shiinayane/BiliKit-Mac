import AppKit
import BiliApplication
import BiliLibraryFeature

/// 一个窗口的新动态数轮询：App 在前台时按 `pollInterval` 读，回到前台时距上次超过 `activationGap` 补读一次，账户范围变化
/// （登录、换号、登出）时由侧栏经 `refreshForAccountChange` 立即对齐。
///
/// 每个窗口一份，由 `WindowComposition` 构造；`start` 在窗口打开时、`stop` 在关窗时调用。拥有前台轮询 Task、回到前台的
/// 补读 Task 与通知 observer，`stop` 先移除 observer（之后不会再起补读）再取消两个 Task。数值归进程级的
/// `DynamicUnreadCounter`：多个窗口各自轮询，计数器按上次发出读取的时刻与在途标记把它们合并成一份请求。App 在后台、
/// 未登录时不发请求。只在主线程使用。用 AppKit 是为了 App 前后台状态（`NSApplication`），SwiftUI 的 scenePhase 在 macOS
/// 上按窗口而不按 App。
@MainActor
final class DynamicUnreadPolling {
    /// 前台轮询的间隔：动态更新不像消息那样要即时，十分钟一次足够让侧栏角标跟上；调短会多发账户读取（多窗口也只合并成
    /// 一份），调长则新动态要更久才显示。
    static let pollInterval: Duration = .seconds(10 * 60)
    /// 回到前台时补读的最短间隔：切走两分钟以上再回来就读一次，来回切换窗口不会每次都发请求。
    static let activationGap: Duration = .seconds(2 * 60)
    /// 轮询 Task 醒来看一次的间隔；读不读由计数器按 `pollInterval` 判断，它只决定前台轮询最多晚多久。
    private static let tick: Duration = .seconds(60)

    private let counter: DynamicUnreadCounter
    private let accountScope: @MainActor () -> AccountSessionScope
    private let read: @MainActor () async throws -> Int
    private var pollTask: Task<Void, Never>?
    private var activationTask: Task<Void, Never>?
    private var activationObserver: (any NSObjectProtocol)?

    init(
        counter: DynamicUnreadCounter,
        accountScope: @escaping @MainActor () -> AccountSessionScope,
        read: @escaping @MainActor () async throws -> Int
    ) {
        self.counter = counter
        self.accountScope = accountScope
        self.read = read
    }

    func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                if NSApp.isActive { await self?.refresh(minimumGap: Self.pollInterval) }
                try? await Task.sleep(for: Self.tick)
            }
        }
        // 主队列投递，处理在主线程上。
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.activationTask == nil else { return }
                self.activationTask = Task { [weak self] in
                    await self?.refresh(minimumGap: Self.activationGap)
                    self?.activationTask = nil
                }
            }
        }
    }

    func stop() {
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
        activationObserver = nil
        activationTask?.cancel()
        activationTask = nil
        pollTask?.cancel()
        pollTask = nil
    }

    /// 侧栏「动态」行尾角标的文字；读进程级计数器，SwiftUI 视图读它时随数值变化刷新。
    var badgeText: String? { counter.badgeText }

    /// 侧栏出现与窗口账户范围变化时调用：换了账户（计数器清空了上次读取时刻）就立即读，同一账户按 `pollInterval` 节流；
    /// 登出时只清空、不发请求。
    func refreshForAccountChange() async {
        await refresh(minimumGap: Self.pollInterval)
    }

    private func refresh(minimumGap: Duration) async {
        await counter.refresh(for: accountScope(), minimumGap: minimumGap, read: read)
    }
}
