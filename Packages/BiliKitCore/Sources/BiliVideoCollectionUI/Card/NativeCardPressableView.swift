import AppKit

/// 卡片里自己接收点按的区域（动态卡片的头像、内嵌视频、图片格子，视频卡片的 UP 主头像与名字）：按下由它自己处理，不落到
/// 集合视图去选中卡片；动作在松开时、指针仍在区域内才执行，与系统按钮一致。
///
/// 只拥有 `onPress` 与按下状态，不判断点按该不该交给它：卡片的点击判定（动态卡片的 `hitTest`，视频卡片靠子视图层级）
/// 决定。用 AppKit 的理由见 ARCHITECTURE「原生 AppKit 集合视图」：卡片是集合视图里的原生视图，按下要在事件到达集合视图
/// 之前截住。`open` 只为让 Feature 里的动态卡片继承这一份按下逻辑：跨模块继承只能用 `open`。
@MainActor
open class NativeCardPressableView: NSView {
    nonisolated open override var isFlipped: Bool { true }

    public var onPress: (() -> Void)?
    /// 这次按下由本区域接管：在 `mouseDown` 按 `isPressEnabled` 决定一次，拖动与松开只看它，不再逐个事件求值。
    private var isTrackingPress = false
    /// 按住且指针仍在区域内；松开或拖出区域时复位，子类据此画按下的样子。
    public private(set) var isPressed = false {
        didSet { if isPressed != oldValue { pressedStateDidChange() } }
    }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { nil }

    /// 此刻能否按下，默认只看有没有 `onPress`。
    ///
    /// 不能时按下、拖动与松开都交回响应链（落到卡片上，按卡片本身处理）。
    open var isPressEnabled: Bool { onPress != nil }

    /// 子类按 `isPressed` 改外观；默认按下时变淡，与系统按钮的按住反馈一致。
    open func pressedStateDidChange() {
        alphaValue = isPressed ? Self.pressedAlpha : 1
    }

    /// 按下时的不透明度；不改自身透明度的子类（视频卡片名字上方的透明区域）让被按的文字取同一个值。
    package static let pressedAlpha: CGFloat = 0.7

    /// 与系统按钮一样只在全键盘控制开着时接受焦点：否则点按会把焦点从网格抢走，方向键不再移动卡片选择。
    open override var acceptsFirstResponder: Bool {
        isPressEnabled && NSApp.isFullKeyboardAccessEnabled
    }
    open override var canBecomeKeyView: Bool { acceptsFirstResponder }

    open override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
    }

    open override var focusRingMaskBounds: NSRect { bounds }

    open override func keyDown(with event: NSEvent) {
        guard isPressEnabled,
            event.charactersIgnoringModifiers == " " || event.specialKey == .carriageReturn
                || event.specialKey == .enter
        else { return super.keyDown(with: event) }
        onPress?()
    }

    // 自己处理按下，免得事件落到集合视图开始选择。Control-点按交回响应链：集合视图把它当右键弹出卡片菜单。
    open override func mouseDown(with event: NSEvent) {
        guard isPressEnabled, !event.modifierFlags.contains(.control) else {
            return super.mouseDown(with: event)
        }
        isTrackingPress = true
        isPressed = true
    }

    open override func mouseDragged(with event: NSEvent) {
        guard isTrackingPress else { return super.mouseDragged(with: event) }
        isPressed = bounds.contains(convert(event.locationInWindow, from: nil))
    }

    open override func mouseUp(with event: NSEvent) {
        guard isTrackingPress else { return super.mouseUp(with: event) }
        let shouldPress = isPressed
        isTrackingPress = false
        isPressed = false
        guard shouldPress, bounds.contains(convert(event.locationInWindow, from: nil)) else {
            return
        }
        onPress?()
    }

    open override func accessibilityPerformPress() -> Bool {
        guard isPressEnabled, let onPress else { return false }
        onPress()
        return true
    }

    open override func isAccessibilityEnabled() -> Bool { isPressEnabled }
}
