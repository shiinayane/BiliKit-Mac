import AppKit
import BiliApplication
import BiliVideoCollectionUI

/// 侧栏的单列布局：BiliVideoCollectionUI 的测高单列布局，条目身份是侧栏条目。
///
/// 行高由控制器经 `heightProvider` 提供，测量与行高缓存在本 Feature（下方的缓存键与 `NativePlaybackSidebarTextLayout`）。
typealias NativePlaybackSidebarLayout = NativeMeasuredColumnLayout<NativePlaybackSidebarItemID>

/// 行高缓存的键：条目身份、宽度桶（半点精度）与内容 revision，任一变化都重新测量。
struct NativePlaybackSidebarHeightCacheKey: Hashable {
    let itemID: NativePlaybackSidebarItemID
    let widthBucket: Int
    let revision: Int
}

extension CostBoundedLRUCacheLimits {
    /// 侧栏行高缓存：每条行高的成本记 1，总成本上限即条目上限 2048（identity × 宽度桶 × 内容 revision）。
    ///
    /// 调小则改宽度、滚回或回到旧宽度时更常重新测量；调大只多占少量内存（每项一个 key 与一个 CGFloat）。
    static let sidebarRowHeights = CostBoundedLRUCacheLimits(
        maximumItemCost: 1,
        maximumTotalCost: 2_048
    )
}

/// 侧栏文字的测量与段落样式：测量与显示共用同一段落样式（按字符换行，限行时尾部截断），保证测出的高度与
/// 显示一致。
@MainActor
enum NativePlaybackSidebarTextLayout {
    private static let measurer = NativePlaybackSidebarTextMeasurer()

    static func height(
        _ text: String,
        width: CGFloat,
        font: NSFont,
        maximumLines: Int? = nil
    ) -> CGFloat {
        measurer.height(
            text,
            width: width,
            font: font,
            maximumLines: maximumLines
        )
    }

    static func height(
        _ attributedText: NSAttributedString,
        width: CGFloat
    ) -> CGFloat {
        measurer.height(attributedText, width: width)
    }

    static func singleLineWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    static var paragraphStyle: NSParagraphStyle {
        paragraphStyle(maximumLines: nil)
    }

    static func paragraphStyle(maximumLines: Int?) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = maximumLines == nil ? .byCharWrapping : .byTruncatingTail
        return style
    }
}

/// 复用同一套 TextKit 对象测量文字高度，不为每次测量新建；只在主线程使用。
@MainActor
private final class NativePlaybackSidebarTextMeasurer {
    private let storage = NSTextStorage()
    private let manager = NSLayoutManager()
    private let container = NSTextContainer(size: .zero)

    init() {
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        container.lineFragmentPadding = 0
    }

    func height(
        _ text: String,
        width: CGFloat,
        font: NSFont,
        maximumLines: Int?
    ) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        container.containerSize = NSSize(
            width: max(1, width),
            height: .greatestFiniteMagnitude
        )
        container.maximumNumberOfLines = maximumLines ?? 0
        container.lineBreakMode = maximumLines == nil ? .byCharWrapping : .byTruncatingTail
        storage.setAttributedString(
            NSAttributedString(
                string: text,
                attributes: [
                    .font: font,
                    .paragraphStyle: NativePlaybackSidebarTextLayout.paragraphStyle(
                        maximumLines: maximumLines
                    )
                ]
            )
        )
        manager.ensureLayout(for: container)
        return ceil(manager.usedRect(for: container).height)
    }

    func height(
        _ attributedText: NSAttributedString,
        width: CGFloat
    ) -> CGFloat {
        guard attributedText.length > 0 else { return 0 }
        container.containerSize = NSSize(
            width: max(1, width),
            height: .greatestFiniteMagnitude
        )
        container.maximumNumberOfLines = 0
        container.lineBreakMode = .byCharWrapping
        storage.setAttributedString(attributedText)
        manager.ensureLayout(for: container)
        return ceil(manager.usedRect(for: container).height)
    }
}
