import AppKit

/// 专栏阅读栏的唯一几何与字号来源：排版（`DynamicArticleDocument`）、阅读栏视图与 App 的字号偏好都只取这里的值。
public enum DynamicArticleGeometry {
    /// 正文默认字号，与网页端的 17px 等大。
    public static let defaultBodyFontSize: CGFloat = 17
    /// 用户可调的正文字号范围（⌘+／⌘− 每次 1pt）：13 以下中文笔画挤在一起，26 以上 608 宽一行只剩二十来字。
    public static let bodyFontSizes: ClosedRange<CGFloat> = 13...26

    /// 正文栏宽与动态卡片的阅读宽度相同（见 `DynamicCardGeometry.readingTextWidth`），两处读起来一样宽。
    static var columnWidth: CGFloat { DynamicCardGeometry.readingTextWidth }
    /// 窗口比栏宽窄时栏两侧至少留的距离。
    static let minimumSideInset: CGFloat = 24
    /// 正文首行之上与末行之下的留白（`textContainerInset` 上下相同）。
    static let topInset: CGFloat = 32

    /// 正文行高倍数：中文长文 1.6 倍左右读起来不挤，网页端也在这个范围。
    static let lineHeightMultiple: CGFloat = 1.6
    /// 段落之间的距离相对正文字号的倍数。
    static let paragraphSpacingRatio: CGFloat = 0.8
    /// 标题与正文字号的差：专栏标题、正文里的小标题档位（`large`／`extraLarge`）与小字（`small`）。
    static let titleSizeIncrease: CGFloat = 10
    static let largeSizeIncrease: CGFloat = 3
    static let extraLargeSizeIncrease: CGFloat = 6
    static let smallSizeDecrease: CGFloat = 2
    /// 标题下作者与时间一行的字号，以及它与正文之间的距离。
    static let bylineFontSize: CGFloat = 13
    static let bylineSpacing: CGFloat = 28
    /// 引用与列表每级的缩进。
    static let indentStep: CGFloat = 20
    /// 列表序号或圆点占的宽度。
    static let listMarkerWidth: CGFloat = 22
    /// 代码相对正文的字号比例。
    static let codeFontScale: CGFloat = 0.85

    /// 图片高宽比的上限。
    ///
    /// 像素尺寸来自接口、不可信，极端的比例会排出几百万点高的附件，换算请求像素时还会溢出。真实专栏里的长图远低于它；
    /// 超过时按这个比例占位，图片铺满后裁掉上下。
    static let maximumPictureAspectRatio: CGFloat = 20
    /// 图片开始加载的范围：视野上下各这么多屏。
    ///
    /// 一屏的余量让正常滚动时图在进入视野前就到了；调大会在打开长文时同时下载更多图，与首屏的图抢带宽。
    static let pictureLoadMargin: CGFloat = 1
    /// 图片保留的范围：视野上下各这么多屏，之外的撤下以释放解码后的图。
    ///
    /// 比加载范围宽，来回小幅滚动时不反复撤下重取；调小省内存，调大回滚时少等。
    static let pictureReleaseMargin: CGFloat = 3
    /// 列表最深缩进几级：层级来自接口，再深一行就挤得没有字。
    static let maximumListLevel = 4

    /// 图片显示宽度：按像素宽的一半（2 倍屏上与原图等大），不超过栏宽；不放大小图。
    ///
    /// 宽高至少 1 点，高宽比不超过 `maximumPictureAspectRatio`。
    static func pictureSize(pixelWidth: Int?, pixelHeight: Int?, column: CGFloat) -> CGSize {
        guard let pixelWidth, let pixelHeight, pixelWidth > 0, pixelHeight > 0 else {
            return CGSize(width: column, height: floor(column * 9 / 16))
        }
        let width = max(1, floor(min(CGFloat(pixelWidth) / 2, column)))
        let ratio = min(CGFloat(pixelHeight) / CGFloat(pixelWidth), maximumPictureAspectRatio)
        return CGSize(width: width, height: max(1, floor(width * ratio)))
    }
}
