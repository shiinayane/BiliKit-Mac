import AppKit
import BiliUI

/// 网格与横排能渲染的卡片展示值：按 `id` 去重与激活，按值比对决定是否重配可见卡片。
///
/// 只携带渲染要的、已格式化的数据（视频卡片 `NativeVideoCardPresentation`、人物卡片 `NativePersonCardPresentation`）；
/// 业务判断与文案由 Feature 给出。
package protocol NativeGridCardPresentation: Identifiable, Equatable, Sendable where ID == String {
    /// 能否激活；网格与横排的激活入口、鼠标选中与按下高亮都只看它。
    var isActivatable: Bool { get }
}

/// 网格与横排卡片集合项的共同一面：键盘选择框、外观刷新、拆除与正显示的图。
///
/// 网格与横排按它遍历已实例化的卡片（`NSCollectionView.visibleCardItems`），不关心卡片种类；UP 主空间的投稿行不实现它。
@MainActor
package protocol NativeCardCollectionItem: NativeHoverableCollectionItem,
    NativeVideoMenuTargetItem
{
    /// 卡片此刻显示着的图，按图片地址；保活的网格摘下前经它取走（`NativeVideoGridHeldImages`）。
    var displayedImages: [URL: CGImage] { get }
    /// 放掉正显示的图：取消取图、清空图片位与卡片上的图，展示值、配置代次与回调不变；再次配置时按缺图补发取图。
    ///
    /// 由 `NSCollectionView.cardDidEndDisplaying` 在卡片被回收时调用，保活的网格离开窗口之前也对视野外的卡片调用
    /// （离开窗口的回收不经 `didEndDisplaying`）。
    func releaseDisplayedImages()
    func setKeyboardFocusVisible(_ isVisible: Bool)
    /// 系统辅助功能显示选项（提高对比度、降低透明度）或外观变化后重画。
    func refreshEnvironmentAppearance()
    /// 复用前与拆除时调用：取消取图、递增配置代次、清空内容与回调。
    func invalidate()
}

/// 一种卡片的集合项：按展示值配置自己的外观、读屏描述与取图。
///
/// 网格与横排先按 `reuseIdentifier` 注册它，数据源每次取出或内容变化时调 `configure`；`hoverChanged` 报告卡片自己的
/// tracking area 看到的悬停变化，`activation` 是读屏按下的激活（参数是卡片 ID），点击与回车由集合视图处理。
///
/// `Context` 是卡片从窗口拿到、展示值里放不下的依赖（动态卡片的正文渲染器、评论图片的取图与点开头像、视频、链接的
/// 动作），由调用方经 `NativeGridView` 的 `context` 交给网格，网格原样交给 `configure` 与种类的测高；视频与人物卡片
/// 没有，是 `Void`。`imagePipeline` 是网格包过的取图 port（保活摘下时替视野内卡片留图，`NativeVideoGridHeldImages`），
/// 封面与头像都应经它取，`Context` 里的取图只给它分不出的用途。网格每次 `update` 都换上调用方最新的 context，但只对
/// 展示值变了的卡片重新 `configure`：context 里的动作要经稳定的引用转发，不能指望每次更新都换到卡片上。
@MainActor
package protocol NativeGridCardItem: NativeCardCollectionItem {
    associatedtype Presentation: NativeGridCardPresentation
    associatedtype Context = Void

    static var reuseIdentifier: NSUserInterfaceItemIdentifier { get }

    func configure(
        presentation: Presentation,
        context: Context,
        imagePipeline: any NativeVideoImageLoading,
        hoverChanged: @escaping (Self, Bool) -> Void,
        activation: @escaping (String) -> Void
    )
}

/// `NativeGridView` 的一种卡片：集合项（连同它的展示值）与排法。
///
/// 网格自己拥有保活、滚动位置恢复、近尾翻页、尾部状态、顶部附加视图、回顶与键盘选择；卡片种类只给出这两样，
/// 读屏描述、取图与外观都在集合项里，菜单由调用方按展示值经 `cardMenu` 给出。排法是测高单列的种类另给
/// `measuredHeight(of:width:context:)`。
///
/// `SendableMetatype`：网格在主线程的属性初始化里读 `layoutStyle`，种类的遵从不能是隔离的。
package protocol NativeGridCardKind: SendableMetatype {
    associatedtype Item: NativeGridCardItem

    static var layoutStyle: NativeGridLayoutStyle { get }

    /// 测高单列里一张卡片在 `width` 下的高度；网格每次排到它（含改宽度后的精测）都调用，实现自己负责缓存。
    ///
    /// 只有 `layoutStyle` 是 `.measuredColumn` 的种类会被调用，多列网格的种类用默认实现。`context` 与交给集合项
    /// `configure` 的是同一个：测量必须与卡片排版走同一份计算（同一个正文渲染器），否则测出的行高与画出来的不一致。
    @MainActor
    static func measuredHeight(
        of presentation: Item.Presentation,
        width: CGFloat,
        context: Item.Context
    ) -> CGFloat
}

extension NativeGridCardKind {
    @MainActor
    package static func measuredHeight(
        of presentation: Item.Presentation,
        width: CGFloat,
        context: Item.Context
    ) -> CGFloat {
        1
    }
}

/// 视频卡片：BiliUI 的 `CardGridGeometry.video` 与加载骨架共用。
package enum NativeVideoCardKind: NativeGridCardKind {
    package typealias Item = NativeVideoCollectionItem

    package static var layoutStyle: NativeGridLayoutStyle { .cards(.video) }
}
