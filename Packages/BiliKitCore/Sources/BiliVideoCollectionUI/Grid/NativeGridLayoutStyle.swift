import AppKit
import BiliUI

/// 原生网格的两种排法：等高卡片的多列网格（`CardGridGeometry`），或按内容测高、限宽居中的单列（动态信息流）。
///
/// 网格里与排法有关的判断（能否渲染、键盘一行几张、建哪种布局、是否近尾）只经这里，不在各处按排法分支。
package enum NativeGridLayoutStyle: Sendable {
    case cards(CardGridGeometry)
    /// 单列：条目宽度不超过 `maximumItemWidth`、在视口里居中，窄于它时随视口收窄；行高由卡片种类的
    /// `measuredHeight(of:width:)` 给出，布局是 `NativeMeasuredColumnLayout`。
    case measuredColumn(maximumItemWidth: CGFloat)

    func isRenderableViewport(width: CGFloat) -> Bool {
        switch self {
        case .cards(let geometry):
            geometry.isRenderableViewport(width: width)
        case .measuredColumn:
            width.isFinite && width >= NativeMeasuredColumnLayout<String>.minimumViewportWidth
        }
    }

    /// 键盘上下移动选择时一行的张数。
    func rowLength(forWidth width: CGFloat) -> Int {
        switch self {
        case .cards(let geometry): geometry.columnCount(for: width)
        case .measuredColumn: 1
        }
    }

    /// 视野底边是否接近内容底部；单列按布局给出的内容高度判断（改宽度后待精测期间是估算值，只影响提前多少翻页）。
    ///
    /// `extraHeight` 是首行之上与末行之下额外让出的高度，多列网格按它算内容高度，单列的布局已含这两段。
    @MainActor
    func isNearEnd(
        layout: NSCollectionViewLayout,
        itemCount: Int,
        width: CGFloat,
        visibleMaximumY: CGFloat,
        viewportHeight: CGFloat,
        extraHeight: CGFloat
    ) -> Bool {
        switch self {
        case .cards(let geometry):
            return geometry.isNearEnd(
                itemCount: itemCount,
                width: width,
                visibleMaximumY: visibleMaximumY,
                viewportHeight: viewportHeight,
                extraHeight: extraHeight
            )
        case .measuredColumn:
            guard itemCount > 0, visibleMaximumY.isFinite, viewportHeight.isFinite,
                viewportHeight > 0
            else { return false }
            let remaining = layout.collectionViewContentSize.height - visibleMaximumY
            return remaining < viewportHeight * CardGridGeometry.nearEndViewportMultiple
        }
    }
}
