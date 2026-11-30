import AppKit
import BiliCommentsUI

/// 卡片里自己接收点按的区域（头像、内嵌视频、图片格子）；卡片的点击判定（`DynamicCardView.hitTest`）把落在它们上面的
/// 点按交给它们，其余交给卡片本身（打开这条动态）。
///
/// 可选择的文本视图（正文在列表里只在链接上接收点按）与底栏操作（`NativePlaybackCommentFooterAction`）不是本类型，由卡片
/// 另行认出。
@MainActor
class DynamicCardPressableView: NSView {
    nonisolated override var isFlipped: Bool { true }

    var onPress: (() -> Void)?
    /// 按住且指针仍在区域内；松开或拖出区域时复位，子类据此画按下的样子。
    private(set) var isPressed = false {
        didSet { if isPressed != oldValue { pressedStateDidChange() } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// 子类按 `isPressed` 改外观；默认按下时变淡，与系统按钮的按住反馈一致。
    func pressedStateDidChange() {
        alphaValue = isPressed ? Self.pressedAlpha : 1
    }

    /// 按下时的不透明度。
    private static let pressedAlpha: CGFloat = 0.7

    /// 与系统按钮一样只在全键盘控制开着时接受焦点：否则点按会把焦点从网格抢走，方向键不再移动卡片选择。
    override var acceptsFirstResponder: Bool { onPress != nil && NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { acceptsFirstResponder }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func keyDown(with event: NSEvent) {
        guard onPress != nil,
            event.charactersIgnoringModifiers == " " || event.specialKey == .carriageReturn
                || event.specialKey == .enter
        else { return super.keyDown(with: event) }
        onPress?()
    }

    // 自己处理按下，免得事件落到集合视图开始选择；动作在松开时、指针仍在区域内才执行，与系统按钮一致。
    override func mouseDown(with event: NSEvent) {
        guard onPress != nil else { return super.mouseDown(with: event) }
        isPressed = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard onPress != nil else { return super.mouseDragged(with: event) }
        isPressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        let shouldPress = isPressed
        isPressed = false
        guard onPress != nil else { return super.mouseUp(with: event) }
        guard shouldPress, bounds.contains(convert(event.locationInWindow, from: nil)) else {
            return
        }
        onPress?()
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        onPress()
        return true
    }

    override func isAccessibilityEnabled() -> Bool { onPress != nil }
}

extension DynamicCardPressableView {
    /// 卡片的点击判定是否应把 `view` 交出：有动作的可点区域、可选择的文本视图（列表里正文自己只在链接上接收点按，标题
    /// 不可选择；详情页里两者都可拖选）与底栏操作（含禁用的转发与赞：点它们不应打开动态）。
    static func ownsClicks(_ view: NSView) -> Bool {
        if let pressable = view as? DynamicCardPressableView { return pressable.onPress != nil }
        if let text = view as? NSTextView { return text.isSelectable }
        return view is NativePlaybackCommentFooterAction
    }
}
