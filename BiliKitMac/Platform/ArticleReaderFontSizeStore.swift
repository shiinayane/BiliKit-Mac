import BiliLibraryFeature
import Foundation
import Observation

/// 专栏阅读栏的正文字号偏好：「显示」菜单的放大、缩小与实际大小改它，所有窗口的阅读栏按它排版。
///
/// 进程内唯一、所有窗口共享；`UserDefaults` 里只存一个数（持久化范围见 SECURITY-MODEL §6）。范围与默认值只取
/// `DynamicArticleGeometry`：缺失、非数字或越界时按默认值，写入前夹在范围里。只在主线程使用。
@MainActor
@Observable
final class ArticleReaderFontSizeStore {
    private static let key = "articleReader.bodyFontSize"
    /// 每按一次放大或缩小改变的点数。
    private static let step: CGFloat = 1

    private(set) var bodyFontSize: CGFloat
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.object(forKey: Self.key) as? Double
        bodyFontSize =
            stored.map { CGFloat($0) }.flatMap {
                DynamicArticleGeometry.bodyFontSizes.contains($0) ? $0 : nil
            } ?? DynamicArticleGeometry.defaultBodyFontSize
    }

    var canIncrease: Bool { bodyFontSize < DynamicArticleGeometry.bodyFontSizes.upperBound }
    var canDecrease: Bool { bodyFontSize > DynamicArticleGeometry.bodyFontSizes.lowerBound }
    var isDefault: Bool { bodyFontSize == DynamicArticleGeometry.defaultBodyFontSize }

    func increase() { set(bodyFontSize + Self.step) }
    func decrease() { set(bodyFontSize - Self.step) }

    /// 实际大小：回到默认字号并移除存下的值，不在本机留下与默认相同的记录。
    func reset() {
        bodyFontSize = DynamicArticleGeometry.defaultBodyFontSize
        defaults.removeObject(forKey: Self.key)
    }

    private func set(_ size: CGFloat) {
        let range = DynamicArticleGeometry.bodyFontSizes
        let clamped = min(max(size, range.lowerBound), range.upperBound)
        guard clamped != bodyFontSize else { return }
        bodyFontSize = clamped
        defaults.set(Double(clamped), forKey: Self.key)
    }
}
