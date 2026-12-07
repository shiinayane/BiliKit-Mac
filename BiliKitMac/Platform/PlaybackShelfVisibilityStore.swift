import Foundation
import Observation

/// 保存播放横排的开合偏好，由 `ProcessComposition` 持有并在所有窗口共享。
///
/// 只持有本机开合值（见 SECURITY-MODEL §6），每个窗口的横排动画与分页由播放页管理。
@MainActor
@Observable
final class PlaybackShelfVisibilityStore {
    private static let key = "playbackShelf.visibility"

    private enum Visibility: String {
        case expanded
        case collapsed
    }

    @ObservationIgnored private let defaults: UserDefaults

    var isExpanded: Bool {
        didSet {
            let visibility: Visibility = isExpanded ? .expanded : .collapsed
            defaults.set(visibility.rawValue, forKey: Self.key)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.object(forKey: Self.key) as? String
        isExpanded = stored.flatMap(Visibility.init(rawValue:)) != .collapsed
    }
}
