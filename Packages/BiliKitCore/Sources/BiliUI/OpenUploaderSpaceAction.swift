import SwiftUI

/// 从视频卡片打开某位 UP 主的整页空间页：卡片的头像、名字与菜单里的「查看空间」都经它。
///
/// 实现是 App 的导航协调者（与动态卡片点头像同一个入口），由 `AppShellView` 经 SwiftUI 环境 `openUploaderSpace` 注入；
/// 各来源的网格只读取它交给卡片菜单。没有注入（预览、测试）时为 nil，卡片菜单没有这一项，头像与名字照常算卡片的一部分。
public struct OpenUploaderSpaceAction: Sendable {
    private let handler: @MainActor @Sendable (_ mid: Int64, _ name: String) -> Void

    public init(_ handler: @escaping @MainActor @Sendable (_ mid: Int64, _ name: String) -> Void) {
        self.handler = handler
    }

    @MainActor
    public func callAsFunction(mid: Int64, name: String) {
        handler(mid, name)
    }
}

extension EnvironmentValues {
    /// 视频卡片的 UP 主入口；App 在窗口外壳上注入一次，见 `OpenUploaderSpaceAction`。
    @Entry public var openUploaderSpace: OpenUploaderSpaceAction? = nil
}
