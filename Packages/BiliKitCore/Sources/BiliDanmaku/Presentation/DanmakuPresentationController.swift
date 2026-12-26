import BiliApplication
import BiliModels
import Foundation

/// 弹幕呈现端：把会话给出的分段、设置与时间线快照变成 backend 上的画面。
///
/// 同一组已缓存分段与设置下，画面是媒体时间与窗口尺寸的纯函数：布局表（`DanmakuLayoutCoordinator`）
/// 给出每条弹幕的车道与时长，`DanmakuMaterializer` 让 backend 上的 layer 等于此刻取景框里应有的集合，
/// layer 的运动由时钟层按播放 item 的 timebase 驱动。暂停、倍速与缓冲都不需要这里处理。
///
/// 单一时间源：在屏集合、何时对齐、步长、迟到纹理与腾纹理字节都按时钟层此刻的显示时间 D(now)
/// （`DanmakuDisplayClock`，宿主接管 surface 时交来）计算，与画面上弹幕运动的是同一条线。时间线快照与时钟层
/// 之间有偏差（seek 起播时快照领先、卡顿时快照速率仍是 1、未缓冲拖动时快照领先几十秒、4x 跳变风暴时快照
/// 回跳），按快照算会让屏上集合与画面错开。快照只剩两个用途：确认 identity，以及作为「该检查一下了」的
/// 节拍；时钟层写入后经 `displayClockDidChange(ownerID:)` 触发同一次检查（暂停中 seek 没有后续快照）。每个
/// 入口只读一次 D，作为参数传给 materializer，不在下游再读；读不到 D（时钟从未绑定、换绑后新纪元还没写入、
/// 没有接管 surface 的时钟）时什么都不做，等下一次触发。
///
/// 主线程求值晚于上屏：按 D(now) 删掉「已走完」的弹幕要晚一到几帧才上屏，这期间时钟若被往回改写（速率 0
/// 时往回 seek、换绑），这些弹幕会提前缺席，直到唤醒触发的下一次对齐补回来。已挂上的 layer 只在自己的动画
/// 区间里可见，所以错误只可能是缺席，不会错位或多余。
///
/// 取景框：布局表按规划画布排一次，规划尺寸取承载窗口的屏幕尺寸与窗口尺寸的较大者（逐个维度）。规划
/// 尺寸、backing scale 或设置变化时整张重排；布局表每次替换（整张重排或分段到达）都在同一次调用里对齐，
/// 在屏的弹幕原位换车道（见 `DanmakuMaterializer`）。窗口尺寸只决定露出布局表的哪一部分，变化时不重排，只
/// 移动 backend 的锚定边并按新取景框对齐（见 docs/ARCHITECTURE.md「弹幕」）。
///
/// 拥有布局 coordinator、materializer、布局设置（规划尺寸、速度、显示区域、密度、过滤）、窗口尺寸与 surface owner；
/// 不拥有 layer 与纹理（backend），也不拥有时间线与分段加载（`DanmakuSession`）。surface owner ID 防止
/// 旧 `AVPlayerView` 的迟到 resize/detach 操作清空新宿主。换 identity、`stopPresentation`、接管或交还
/// surface 时清屏；关闭弹幕时清屏但保留布局表，打开时按当前时刻挂上。
///
/// 何时对齐只看 D 与上次对齐时的 D（`reconciledDisplayTime`），不识别 seek 或拖动，也不读不连续代号：D 落在
/// [上次对齐时的 D, 它 + `reconcileStride`) 里时，屏上已挂的就是此刻应有的，什么都不做；落在这之外
/// （按步长推进、向前跳出或回跳）都是同一次对齐，缓存命中的纹理在同一次调用里挂上，其余各自就绪时出现。
/// 恢复播放、向前的 timebase 重锚与缓冲恢复时 D 还在步长里，什么都不做（起播与卡顿恢复时 timebase 的后退由
/// 时钟层原地等待吸收，D 不回跳）。弹幕不隐藏也不清屏，屏上的 layer 一直跟随媒体时间。
@MainActor
public final class DanmakuPresentationController: DanmakuPresentationSink {
    /// 两次对齐之间至少相隔的媒体时长：D 落在 [上次对齐时的 D, 上次对齐时的 D + 它) 里时不对齐。
    ///
    /// 检查由周期快照（`PlaybackTimelineSnapshot.periodicSnapshotsPerMediaSecond`）与时钟写入触发，不必每次都
    /// reconcile。上次对齐挂上了进场时间不晚于「上次对齐时的 D + `DanmakuMaterializer.lookaheadSeconds`」的弹幕，
    /// 所以步长加相邻两次检查的间隔必须短于前瞻，余下的时间留给即将进场的弹幕栅格化；这段余量没有常量，
    /// 取决于密度。检查间隔没有上界：弹幕会话经只保留最新值的 AsyncStream 收快照，主线程忙时快照会被合并，
    /// 卡顿越过「前瞻 − 步长」时，卡顿期间进场的弹幕在下一次对齐才请求纹理，之后逐条出现。调小增加主线程
    /// 开销，调大则走完的 layer 留得更久、留给准备纹理的时间更少。
    static let reconcileStride = 1.0

    private let backend: any DanmakuRenderingBackend
    private let coordinator = DanmakuLayoutCoordinator()
    private let materializer: DanmakuMaterializer
    /// 当前 surface owner 的时钟，D(now) 的唯一来源；与 materializer 共享，它在纹理异步完成时自己读。
    private let clockBox: DisplayClockBox
    /// 窗口（取景框）尺寸（point）；尚未布局时为 0，这时什么都不显示。
    private var surfaceWidth = 0.0
    private var surfaceHeight = 0.0
    /// 规划画布尺寸（point），布局表按它排；不小于窗口尺寸，尚未布局时为 0，这时不布局。
    private var planningWidth = 0.0
    private var planningHeight = 0.0
    private var speedLevel = DanmakuSpeedLevel.default
    private var displayArea = DanmakuDisplayArea.default
    private var density = DanmakuDensity.default
    private var filter = DanmakuFilter()
    private var isEnabled = true
    /// 当前呈现的播放 identity；变化时清屏并丢弃布局表。
    private var identity: PlaybackItemIdentity?
    /// 当前持有 surface 的 overlay；只有它的尺寸更新与 detach 生效。
    private var surfaceOwnerID: UUID?
    /// 当前 surface 的 backing scale；纹理与测量都按它计算。
    private var backingScale = DanmakuTextureRasterizer.defaultBackingScale
    /// 最近一次快照；只用来确认已有当前 identity 的时间线（换 item 后要等新 item 的快照），不提供位置。
    private var latestSnapshot: PlaybackTimelineSnapshot?
    /// 最近一次对齐时的 D，步长从这里算起。
    ///
    /// 为 nil 时下一次检查一定对齐。任何一次 reconcile 都更新它，换 identity、停止、换 item、接管与交还
    /// surface 时清掉。
    private var reconciledDisplayTime: Double?
    /// 会话交来的互动弹幕卡片与它所属的 identity；`stopPresentation` 时清空，换 identity 时保留（会话可能在新视频的
    /// 第一个快照之前就交来）。
    private var commandCards: (identity: PlaybackItemIdentity, cards: [DanmakuCommandCard])?
    /// 已交给 backend 的卡片；与应显示的相同时不重复交。
    private var presentedCommandCards: [DanmakuCommandCard] = []

    /// 窗口与屏幕尺寸由接管 surface 的宿主经 `updateSurface` 给出，之前不布局。
    public init(backend: any DanmakuRenderingBackend) {
        self.backend = backend
        let clockBox = DisplayClockBox()
        self.clockBox = clockBox
        materializer = DanmakuMaterializer(backend: backend) {
            clockBox.clock?.displayTime()
        }
        coordinator.tableDidChange = { [weak self] in
            self?.reconcileAtDisplayTime()
        }
    }

    /// 当前布局表；reconcile 按它挂上弹幕。
    var layoutTable: [Int: DanmakuSegmentLayout] { coordinator.table }

    /// 当前窗口在规划画布上的取景框；可见车道数与规划车道数用同一个显示区域比例。
    var viewport: DanmakuViewport {
        DanmakuViewport(
            width: surfaceWidth,
            height: surfaceHeight,
            displayAreaFraction: displayArea.fraction
        )
    }

    public func apply(_ snapshot: PlaybackTimelineSnapshot) {
        guard let snapshotIdentity = snapshot.identity else {
            stopPresentation()
            return
        }
        if identity != snapshotIdentity {
            identity = snapshotIdentity
            resetTimelineState()
        }
        if latestSnapshot?.discontinuityGeneration != snapshot.discontinuityGeneration {
            backend.resetHover()
        }
        latestSnapshot = snapshot
        refreshCommandCards()
        evaluate()
    }

    /// 浮层悬停与点击前复核当前 item 的实际可播时长，避免跳到试看范围外。
    ///
    /// 见 SECURITY-MODEL §4。
    public func acceptsAirborne(seconds: Int) -> Bool {
        canReconcile
            && DanmakuSegmentCache.acceptsAirborne(
                seconds: seconds,
                duration: latestSnapshot?.durationSeconds
            )
    }

    public func displayTime() -> Double? {
        clockBox.clock?.displayTime()
    }

    /// 时钟层写入了新的直线（速率变化、时间跳变、换绑后的第一次同步）：按新的 D(now) 检查一次；只接受当前 owner。
    ///
    /// 由宿主在主线程调用，多次写入可能合并成一次；暂停中 seek 时没有后续快照，靠它对齐。
    public func displayClockDidChange(ownerID: UUID) {
        guard surfaceOwnerID == ownerID else { return }
        refreshCommandCards()
        evaluate()
    }

    /// 按此刻的 D 决定是否对齐：D 不在 [上次对齐时的 D, 它 + 步长) 里就对齐一次。
    private func evaluate() {
        guard canReconcile, let displayTime = clockBox.clock?.displayTime() else { return }
        if let reconciled = reconciledDisplayTime,
            displayTime >= reconciled,
            displayTime < reconciled + Self.reconcileStride
        {
            return
        }
        reconcile(at: displayTime)
    }

    public func setSegments(
        _ segments: [Int: [DanmakuEvent]],
        for identity: PlaybackItemIdentity
    ) {
        guard self.identity == identity else { return }
        coordinator.setSegments(segments)
    }

    public func setCommandCards(
        _ cards: [DanmakuCommandCard],
        for identity: PlaybackItemIdentity
    ) {
        commandCards = (identity, cards)
        refreshCommandCards()
    }

    public func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        refreshCommandCards()
        if enabled {
            reconcileAtDisplayTime()
        } else {
            materializer.clear()
        }
    }

    public func setFilter(_ filter: DanmakuFilter) {
        guard self.filter != filter else { return }
        self.filter = filter
        updateLayoutParameters()
    }

    public func setSpeedLevel(_ speedLevel: DanmakuSpeedLevel) {
        guard self.speedLevel != speedLevel else { return }
        self.speedLevel = speedLevel
        updateLayoutParameters()
    }

    public func setOpacity(_ opacity: DanmakuOpacity) {
        backend.setOpacity(opacity)
    }

    public func setDisplayArea(_ displayArea: DanmakuDisplayArea) {
        guard self.displayArea != displayArea else { return }
        self.displayArea = displayArea
        updateLayoutParameters()
    }

    public func setDensity(_ density: DanmakuDensity) {
        guard self.density != density else { return }
        self.density = density
        updateLayoutParameters()
    }

    public func stopPresentation() {
        identity = nil
        commandCards = nil
        resetTimelineState()
        backend.stop()
    }

    /// 新 overlay 接管 surface：记下 owner 与它的时钟、清屏，再按此刻的 D 挂上；同一 owner 重复调用是空操作。
    ///
    /// 控制器持有 `clock` 直到交还；时钟回调宿主时只弱引用宿主，不经过控制器，所以不成环。
    public func attachSurface(ownerID: UUID, clock: any DanmakuDisplayClock) {
        guard surfaceOwnerID != ownerID else { return }
        surfaceOwnerID = ownerID
        clockBox.clock = clock
        reconciledDisplayTime = nil
        materializer.clear()
        refreshCommandCards()
        reconcileAtDisplayTime()
    }

    /// 只有当前 owner 能交还 surface，交还时清屏并放下它的时钟；返回是否生效。
    @discardableResult
    public func detachSurface(ownerID: UUID) -> Bool {
        guard surfaceOwnerID == ownerID else { return false }
        surfaceOwnerID = nil
        clockBox.clock = nil
        reconciledDisplayTime = nil
        materializer.clear()
        refreshCommandCards()
        return true
    }

    /// 时钟层即将换绑到另一个播放 item：先清屏，再由宿主换绑；只接受当前 owner。
    ///
    /// 时钟层换绑后时间立刻按新 item 走，旧 layer 留着会在新时间线上错位，所以必须先清。布局表保留
    /// （同一视频换线路或清晰度时仍然有效）。上次对齐时的 D 清掉，新 item 有 D 之后的第一次检查一定对齐。
    /// 最近快照也清掉，等新 item 自己的快照来确认 identity：换的若是另一个视频，旧快照的 identity 仍是旧视频，
    /// 留着的话新 item 的 D 一到就会把旧视频的布局表按新视频的时刻挂上，要等新视频的快照到达、换 identity
    /// 时才清掉。宿主随后换绑时钟，新 timebase 第一次写入之前读不到 D；新 item 的快照与新纪元的 D 都有了之后
    /// （哪个后到由哪个触发检查）按 D 对齐，纹理多半还在缓存里，一次整屏挂上。
    public func playerItemWillChange(ownerID: UUID) {
        guard surfaceOwnerID == ownerID else { return }
        materializer.clear()
        latestSnapshot = nil
        reconciledDisplayTime = nil
        refreshCommandCards()
    }

    /// 只接受当前 owner 的尺寸更新：`width`/`height` 是窗口里弹幕画面的尺寸，`screenWidth`/`screenHeight`
    /// 是承载窗口的屏幕尺寸（point，宿主取不到屏幕时传 0）。
    ///
    /// 规划尺寸逐个维度取屏幕与窗口的较大者，所以窗口跨屏变得比屏幕大时，新表排好后也不会露出规划画布
    /// 之外；规划尺寸或 scale 变了才整张重排。窗口尺寸变化本身只移动锚定边并按新取景框对齐：放大时补上
    /// 新露出的、正在飞的弹幕（缺纹理的就绪后出现），缩小时立即移除被裁掉的。
    ///
    /// 窗口比旧规划尺寸大（换到更大的屏幕、跨屏拖大）时，新表排好之前滚动弹幕在 x = 窗口宽 − 旧规划宽处
    /// 提前消失，新表排好后原位换车道；换到更大的屏幕时整张重排一次，跨屏拖大时每次变大都重排。
    public func updateSurface(
        width: Double,
        height: Double,
        screenWidth: Double,
        screenHeight: Double,
        backingScale: Double,
        ownerID: UUID
    ) {
        guard surfaceOwnerID == ownerID else { return }
        let displayTime = clockBox.clock?.displayTime()
        let normalizedScale = DanmakuTextureRasterizer.normalizedBackingScale(backingScale)
        self.backingScale = normalizedScale
        // backend 换 scale 时静默取消在途准备（不回调），materializer 随后作废对应的记录；两步之间不得发准备
        // 请求，否则它们被取消吞掉、记录永远不清（见 `DanmakuMaterializer.setBackingScale`）。
        backend.updateSurfaceSize(width: width, height: height, backingScale: normalizedScale)
        materializer.setBackingScale(normalizedScale)
        surfaceWidth = width
        surfaceHeight = height
        planningWidth = Self.planningExtent(window: width, screen: screenWidth)
        planningHeight = Self.planningExtent(window: height, screen: screenHeight)
        updateLayoutParameters()
        if let displayTime {
            reconcile(at: displayTime)
        }
    }

    /// 规划画布在一个维度上的长度：屏幕与窗口的较大者；无效值按 0 处理。
    private static func planningExtent(window: Double, screen: Double) -> Double {
        max(window.isFinite ? window : 0, screen.isFinite ? screen : 0, 0)
    }

    /// 是否可以对齐：已有当前 identity 的快照且弹幕开着；另外还要读得到 D，由各入口自己读。
    private var canReconcile: Bool {
        identity != nil && latestSnapshot?.identity == identity && isEnabled
    }

    /// 读一次此刻的 D，再按它 reconcile；读不到时什么都不做。
    ///
    /// 用于不经 `evaluate` 的入口：布局表替换、打开弹幕、接管 surface。
    private func reconcileAtDisplayTime() {
        guard let displayTime = clockBox.clock?.displayTime() else { return }
        reconcile(at: displayTime)
    }

    /// 布局表在 `displayTime`（入口读到的 D）时刻应有的弹幕挂到 backend 上；不满足 `canReconcile` 时什么都不做。
    private func reconcile(at displayTime: Double) {
        guard canReconcile else { return }
        reconciledDisplayTime = displayTime
        materializer.reconcile(table: layoutTable, displayTime: displayTime, viewport: viewport)
    }

    /// 换 identity 或停止：丢弃布局表与时间线状态并清屏。
    private func resetTimelineState() {
        coordinator.reset()
        materializer.clear()
        latestSnapshot = nil
        reconciledDisplayTime = nil
        refreshCommandCards()
    }

    /// 应显示的卡片：弹幕开着、已有当前 identity 的时间线、时钟读得到 D、卡片属于这个 identity；否则一张都不显示。
    ///
    /// 换 item 时最近快照已清，卡片先撤下，等新 item 的快照确认 identity 再显示。换视频时时钟层先解绑、停在旧视频
    /// 最后的时刻且不发布 D，卡片要等新 item 的 D 有了（`displayClockDidChange`）才交，否则会按旧视频的时刻挂上、
    /// 冻在加载画面上；与弹幕“读不到 D 时什么都不挂”同一条规则。
    private func refreshCommandCards() {
        var desired: [DanmakuCommandCard] = []
        if isEnabled,
            let identity,
            latestSnapshot?.identity == identity,
            clockBox.clock?.displayTime() != nil,
            let commandCards,
            commandCards.identity == identity
        {
            desired = commandCards.cards
        }
        guard desired != presentedCommandCards else { return }
        presentedCommandCards = desired
        backend.setCommandCards(desired)
    }

    /// 把当前设置与规划尺寸交给布局 coordinator；与上次相同时 coordinator 什么都不做，画面尚未布局
    /// （尺寸为 0）时不布局。
    private func updateLayoutParameters() {
        let configuration = DanmakuLaneConfiguration(
            planningWidth: planningWidth,
            planningHeight: planningHeight,
            displayArea: displayArea,
            density: density
        )
        let parameters =
            configuration.isValid
            ? DanmakuLayoutParameters(
                configuration: configuration,
                speedLevel: speedLevel,
                backingScale: backingScale,
                filter: filter
            ) : nil
        coordinator.setParameters(parameters)
    }
}

/// 呈现控制器与 materializer 共用的当前时钟引用，只在主线程读写；控制器是唯一写入者（接管与交还 surface）。
@MainActor
final class DisplayClockBox {
    var clock: (any DanmakuDisplayClock)?
}
