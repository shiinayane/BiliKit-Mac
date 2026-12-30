import SwiftUI

/// 每个窗口独立记录专注前的侧栏状态，横排偏好仍由进程保存。
struct PlaybackWindowLayout {
    private var originalColumns: NavigationSplitViewVisibility?

    /// 系统分栏完成开合才回写列状态，中途再次调用系统动作会让画面跳到终点。
    private enum SidebarTransition {
        case idle
        case moving
        case reverseAfterMove
        case restoreAfterMove(NavigationSplitViewVisibility)
    }

    private var transition = SidebarTransition.idle

    var isFocused: Bool { originalColumns != nil }

    var isSwitchingSidebar: Bool {
        if case .idle = transition { return false }
        return true
    }

    func showsShelf(preferred: Bool) -> Bool {
        !isFocused && preferred
    }

    /// 专注按钮调用，返回是否需要窗口执行系统侧栏动作，原本就收起的侧栏保持不动。
    mutating func toggleFocus(columns: NavigationSplitViewVisibility) -> Bool {
        switch transition {
        case .moving:
            transition = .reverseAfterMove
            return false
        case .reverseAfterMove:
            transition = .moving
            return false
        case .restoreAfterMove:
            return false
        case .idle:
            let original = originalColumns ?? columns
            originalColumns = isFocused ? nil : original
            guard original != .detailOnly else { return false }
            transition = .moving
            return true
        }
    }

    /// 系统分栏回写后由窗口调用，返回是否需要执行期间积累的专注切换。
    mutating func sidebarDidChange(_ columns: inout NavigationSplitViewVisibility) -> Bool {
        let completed = transition
        transition = .idle
        // 手动展开的结果已经满足退出专注的意图，重放排队的反向操作会把侧栏再次收起。
        if isFocused && columns != .detailOnly {
            originalColumns = nil
            return false
        }
        switch completed {
        case .restoreAfterMove(let original):
            columns = original
        case .reverseAfterMove:
            return true
        case .moving, .idle:
            break
        }
        return false
    }

    /// 离开播放页或用户主动展开横排时，还原专注前的布局。
    mutating func exitFocus(restoring columns: inout NavigationSplitViewVisibility) {
        if case .reverseAfterMove = transition { transition = .moving }
        guard let originalColumns else { return }
        self.originalColumns = nil
        if isSwitchingSidebar {
            // 侧栏还在收起时立即写回原值会被系统随后送达的收起结果覆盖。
            transition = .restoreAfterMove(originalColumns)
        } else {
            columns = originalColumns
        }
    }
}
