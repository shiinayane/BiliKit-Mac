import AppKit

/// 视频卡片上 UP 主入口的一块可点区域：头像（图片是它的子视图），或页脚名字上方的透明区域。
///
/// 用 AppKit 的理由见 ARCHITECTURE「原生 AppKit 集合视图」。
/// 只有卡片菜单此刻有「查看空间」时才接管点按（`isOwnerSpaceAvailable`，按下时求值一次），否则点按照常落到集合视图、
/// 打开播放。不是读屏元素、不接受键盘焦点：读屏与键盘经卡片菜单里同一项进入，网格里每张卡片不多出一个元素。回调由集合项在
/// 配置时换上，`reset()` 清空。
@MainActor
final class NativeVideoCardOwnerHitArea: NativeCardPressableView {
    /// 此刻卡片菜单里有没有「查看空间」。
    var isOwnerSpaceAvailable: (() -> Bool)?
    /// 按下状态变化；名字区域自身透明，靠它让页脚文字变淡。
    var pressedDidChange: ((Bool) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    override var isPressEnabled: Bool {
        onPress != nil && isOwnerSpaceAvailable?() == true
    }

    override var acceptsFirstResponder: Bool { false }

    override func pressedStateDidChange() {
        super.pressedStateDidChange()
        pressedDidChange?(isPressed)
    }

    func reset() {
        onPress = nil
        isOwnerSpaceAvailable = nil
    }
}
