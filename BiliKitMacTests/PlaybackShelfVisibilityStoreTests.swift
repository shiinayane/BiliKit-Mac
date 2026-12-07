import Foundation
import Testing

@testable import BiliKit

/// 重启后恢复上一次的开合选择，缺失或无法识别的偏好默认展开。
@MainActor
struct PlaybackShelfVisibilityStoreTests {
    @Test(arguments: [nil, "future-value"] as [String?])
    func missingOrUnknownPreferenceFallsBackToExpanded(_ value: String?) {
        withIsolatedDefaults { defaults in
            defaults.set(value, forKey: "playbackShelf.visibility")
            #expect(PlaybackShelfVisibilityStore(defaults: defaults).isExpanded)
        }
    }

    @Test
    func restoresBothChoicesFromExistingPreferenceKey() {
        withIsolatedDefaults { defaults in
            defaults.set("collapsed", forKey: "playbackShelf.visibility")
            let store = PlaybackShelfVisibilityStore(defaults: defaults)
            #expect(!store.isExpanded)

            store.isExpanded = true
            #expect(PlaybackShelfVisibilityStore(defaults: defaults).isExpanded)

            store.isExpanded = false
            #expect(!PlaybackShelfVisibilityStore(defaults: defaults).isExpanded)
        }
    }
}
