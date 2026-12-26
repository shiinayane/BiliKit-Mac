import BiliApplication
import BiliModels
import Foundation

/// 准备好的弹幕纹理在 point 下的尺寸（含描边与阴影留白），用于车道准入与运动时长。
public struct DanmakuTextMetrics: Sendable, Equatable {
    public let width: Double
    public let height: Double
}

/// 纹理准备被拒绝的原因。
///
/// `capacity`：未完成请求已满、准备 ID 重复，或被内存压力清掉；`invalidInput`：文本为空或过长、
/// 字号或 backing scale 无效；`oversized`：栅格化失败或纹理超出尺寸与字节上限。
public enum DanmakuPreparationRejectionReason: Sendable, Equatable {
    case capacity
    case invalidInput
    case oversized
}

/// 一次挂上的结果：是否挂上，以及为腾出纹理字节而被移除的弹幕。
public struct DanmakuInstallResult: Sendable, Equatable {
    static let notInstalled = DanmakuInstallResult(isInstalled: false, evictedEventIDs: [])

    public let isInstalled: Bool
    public let evictedEventIDs: [String]
}

/// 纹理准备的结果：就绪时带纹理尺寸，否则带拒绝原因。
public enum DanmakuPreparationResult: Sendable, Equatable {
    case ready(DanmakuTextMetrics)
    case rejected(DanmakuPreparationRejectionReason)
}

/// Renderer 的最小平台 port，由 `DanmakuMaterializer` 驱动。
///
/// 弹幕 layer 按 placement 的媒体时间运动，port 不涉及时钟：暂停、倍速与 seek 由时钟层
/// 处理。`clearAll` 取消在途准备并移除全部 layer；`stop` 同样取消准备并清屏。`updateSurfaceSize`
/// 给的是窗口（取景框）尺寸：只移动滚动、顶部、底部弹幕各自的锚定边，不改任何弹幕的运动，哪些弹幕
/// 该在屏由调用方随后对齐；backing scale 由调用方归一化后传入，变化时取消在途准备。
@MainActor
public protocol DanmakuRenderingBackend: AnyObject {
    /// 按 renderer 当前的 backing scale 准备纹理；完成回调必须返回 MainActor。
    ///
    /// 缓存命中与立即拒绝会在调用内同步回调，调用方必须先登记请求再调用。准备 ID 由调用方
    /// 单调分配、不复用，作废的准备按 ID 丢弃；generation 只由调用方校验。
    func prepare(
        _ event: DanmakuEvent,
        preparationID: UInt64,

        completion:
            @escaping @MainActor @Sendable (
                DanmakuPreparationResult
            ) -> Void
    )

    /// 用已准备好的纹理按 placement 挂上一条弹幕；动画在 placement 的媒体时间开始，挂上时已过了开始
    /// 时间的直接出现在中途应在的位置。同一事件 ID 已在屏时原位换上新纹理与 placement。
    ///
    /// `position` 是此刻的媒体时间，纹理字节超限时据此决定腾出谁：先移除已走完的，已进场的弹幕再挤掉
    /// 还没进场的前瞻弹幕；被移除的 ID 在结果里交回，调用方据此更新记录。没有挂上的原因：纹理字节仍然
    /// 超限、画面尺寸为 0、准备已失效或被淘汰，或 CGImage 创建失败；返回前 renderer 已消费或丢弃这条准备
    /// 记录。
    @discardableResult
    func install(
        _ placement: DanmakuLanePlacement,
        preparationID: UInt64,
        at position: Double
    ) -> DanmakuInstallResult
    /// 已在屏的弹幕换成新的 placement（重排后车道或时长变了），复用原纹理；不在屏时返回 false。
    ///
    /// `DanmakuMaterializer` 只对事件未变的弹幕调用；同 ID 的空降样式变化必须重新准备纹理。
    /// backing scale 变化时，旧图可临时按新车道展示，待新倍率的纹理就绪后替换。
    @discardableResult
    func update(_ placement: DanmakuLanePlacement) -> Bool
    /// 丢弃一条没有挂上的准备记录；对未知 ID 是空操作。
    func discardPreparation(preparationID: UInt64)
    /// 取消全部在途与已就绪未挂上的准备，被取消的请求不再回调。
    func cancelAllPreparations()
    /// 对齐时用单条弹幕的局部时间判断悬停后是否仍可见，未悬停时沿用媒体时间。
    func localTime(eventID: String, displayTime: Double) -> Double
    /// 时间线跳变时消除悬停偏移，防止跳回旧位置时弹幕继续滞后。
    func resetHover()
    func remove(eventID: String)
    func clearAll()
    func setOpacity(_ opacity: DanmakuOpacity)
    /// 换成这一组互动弹幕卡片（空数组即全部移除）；卡片按各自的媒体时间显隐、按窗口尺寸定位，不占车道。
    ///
    /// 由 `DanmakuPresentationController` 在卡片、identity、弹幕开关或时间线变化时调用，内容相同时不重复调用。
    func setCommandCards(_ cards: [DanmakuCommandCard])
    func updateSurfaceSize(
        width: Double,
        height: Double,
        backingScale: Double
    )
    func stop()
}
