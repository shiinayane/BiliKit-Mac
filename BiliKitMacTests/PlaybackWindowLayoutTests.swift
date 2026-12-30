import SwiftUI
import Testing

@testable import BiliKit

/// 专注只临时覆盖本窗口的布局，连续操作要等系统侧栏完成当前开合后再反向。
@MainActor
struct PlaybackWindowLayoutTests {
    @Test(arguments: [true, false], [true, false])
    func restoresOriginalLayout(sidebar: Bool, shelf: Bool) {
        var layout = PlaybackWindowLayout()
        var columns: NavigationSplitViewVisibility = sidebar ? .all : .detailOnly
        let changesSidebar = layout.toggleFocus(columns: columns)
        #expect(changesSidebar == sidebar)
        #expect(!layout.showsShelf(preferred: shelf))
        columns = .detailOnly
        let repeatAfterHide = layout.sidebarDidChange(&columns)
        #expect(!repeatAfterHide)
        layout.exitFocus(restoring: &columns)
        #expect(columns == (sidebar ? .all : .detailOnly))
        #expect(layout.showsShelf(preferred: shelf) == shelf)
    }

    @Test
    func reversingFocusWaitsForSidebarAndCoalescesRepeatedRequests() {
        var layout = PlaybackWindowLayout()
        var columns = NavigationSplitViewVisibility.all
        let enter = layout.toggleFocus(columns: columns)
        #expect(enter)
        let reverse = layout.toggleFocus(columns: columns)
        #expect(!reverse)
        #expect(layout.isFocused)
        columns = .detailOnly
        let replay = layout.sidebarDidChange(&columns)
        #expect(replay)
        let leave = layout.toggleFocus(columns: columns)
        #expect(leave)
        #expect(!layout.isFocused)
        let third = layout.toggleFocus(columns: columns)
        #expect(!third)
        let fourth = layout.toggleFocus(columns: columns)
        #expect(!fourth)
        columns = .all
        let repeatAfterShow = layout.sidebarDidChange(&columns)
        #expect(!repeatAfterShow)
        #expect(!layout.isFocused)
    }

    @Test
    func leavingPlaybackDuringCollapseRestoresNavigationSidebar() {
        var layout = PlaybackWindowLayout()
        var columns = NavigationSplitViewVisibility.all
        _ = layout.toggleFocus(columns: columns)
        layout.exitFocus(restoring: &columns)
        columns = .detailOnly
        let replay = layout.sidebarDidChange(&columns)
        #expect(!replay)
        #expect(columns == .all)
        #expect(!layout.isFocused)
    }

    @Test
    func explicitSidebarExpansionCancelsPendingFocusReversal() {
        var layout = PlaybackWindowLayout()
        var columns = NavigationSplitViewVisibility.automatic
        _ = layout.toggleFocus(columns: columns)
        _ = layout.toggleFocus(columns: columns)
        columns = .all
        let replay = layout.sidebarDidChange(&columns)
        #expect(!replay)
        #expect(!layout.isFocused)
        #expect(layout.showsShelf(preferred: true))
    }
}
