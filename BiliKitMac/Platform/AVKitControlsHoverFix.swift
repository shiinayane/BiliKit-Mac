import AppKit
import ObjectiveC

/// 修正 AVKit 错留的控制栏悬停标记，跟随弹幕层进入和离开窗口，不持有播放器。
///
/// 从 macOS 27.3 起，指针离开控制栏后，原生计时器照常到期，但 AVKit 仍可能把鼠标当作停在控件上。
/// 公开的 controlsStyle 不能重置这个状态。换片重建宿主也无法恢复当前视频，还会打断焦点与弹幕绑定。
/// 仅纠正确认残留的悬停与指针退出状态，显隐时机和动画仍由 AVKit 控制。
///
/// 弹幕层持有本对象，离开窗口时释放。主线程上观察当前内容视图的控件显隐，换视图时先注销旧观察。
/// 析构时注销显隐观察、本应用的鼠标松开监听和菜单、窗口通知。延迟复查弱引用本对象。
/// 系统修复后连同弹幕层接线、全屏完成回调和 ObjectiveC 导入例外移除，见 ARCHITECTURE「播放页布局」。
@MainActor
final class AVKitControlsHoverFix: NSObject {
    private let runtime: AVKitRuntime
    private weak var observedContent: NSView?
    private weak var overlay: NSView?
    private var mouseUpMonitor: Any?

    private enum Trigger {
        case tracking(NSEvent)
        case mouseReleased
        case interactionEnded

        var event: NSEvent? {
            if case .tracking(let event) = self { return event }
            return nil
        }
    }

    /// 仅由弹幕层进入窗口时创建，独立全屏也以弹幕层所在窗口为准。
    init?(overlay: NSView) {
        guard let window = overlay.window, let runtime = AVKitRuntime.current else { return nil }
        self.runtime = runtime
        self.overlay = overlay
        super.init()

        observeVisibility(of: runtime.contentView(for: overlay))
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(interactionEnded(_:)),
            name: NSMenu.didEndTrackingNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(interactionEnded(_:)),
            name: NSWindow.didBecomeKeyNotification,
            object: window
        )
        // 控件接管拖动，弹幕层收不到松手。只旁观本窗口的事件，原样交还给 AVKit 完成操作。
        mouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) {
            [weak self, weak window] event in
            MainActor.assumeIsolated {
                if let window, event.window === window {
                    self?.scheduleRecheck(.mouseReleased)
                }
            }
            return event
        }
    }

    isolated deinit {
        observedContent?.removeObserver(self, forKeyPath: AVKitRuntime.visibilityKey)
        if let mouseUpMonitor { NSEvent.removeMonitor(mouseUpMonitor) }
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func interactionEnded(_ notification: Notification) {
        recheckAfterInteraction()
    }

    /// 弹幕层在全屏转场结束时调用，和菜单关闭、切回窗口一样，指针静止可能没有后续移动事件。
    func recheckAfterInteraction() {
        scheduleRecheck(.interactionEnded)
    }

    // 等 AVKit 处理完当前交互后复查。弹幕层换窗时释放本对象，旧窗口排队的回调随之失效。
    private func scheduleRecheck(_ trigger: Trigger) {
        DispatchQueue.main.async { [weak self] in
            self?.clearStaleHover(trigger)
        }
    }

    /// 弹幕层同步转交跟踪区的移动与离开事件，保留事件发生时的指针位置。
    func clearStaleHover(event: NSEvent) {
        clearStaleHover(.tracking(event))
    }

    private func clearStaleHover(_ trigger: Trigger) {
        guard let pointer = pointerContext(event: trigger.event),
            pointer.window.isKeyWindow, NSEvent.pressedMouseButtons == 0,
            pointer.window.attachedSheet == nil
        else { return }
        let content = pointer.content
        observeVisibility(of: content)
        guard let controls = runtime.idleHoveredControls(in: content),
            controls.window === pointer.window, controls.isDescendant(of: content)
        else { return }
        let frame = controls.convert(controls.bounds, to: nil)
        guard !frame.isEmpty, !frame.contains(pointer.point) else { return }

        // 菜单可能向画面内或画面外展开。和直接从进度条划出视频一样，画面外不会命中内容视图。
        if !pointer.isOutsideVideo {
            guard trigger.event?.type != .mouseExited, let container = content.superview,
                let hit = content.hitTest(container.convert(pointer.point, from: nil)),
                !hit.isDescendant(of: controls)
            else { return }
        }
        runtime.clearHover(in: content)

        // 拖动时原生隐藏计时可能已经到期。仅在松手且确实清除悬停时重新计时，避免滑块晚于控制栏消失。
        if case .mouseReleased = trigger { runtime.showTemporarily(in: content) }
    }

    // 只在一次同步检查内使用。跟踪事件用事件坐标，交互结束和淡出时读取窗口实时位置。
    private func pointerContext(event: NSEvent? = nil) -> PointerContext? {
        guard let overlay, let window = overlay.window,
            event == nil || event?.window === window,
            let content = runtime.contentView(for: overlay)
        else { return nil }
        return PointerContext(
            window: window,
            content: content,
            overlay: overlay,
            point: event?.locationInWindow ?? window.mouseLocationOutsideOfEventStream
        )
    }

    @MainActor
    private struct PointerContext {
        let window: NSWindow
        let content: NSView
        let overlay: NSView
        let point: NSPoint

        var isOutsideVideo: Bool {
            !content.bounds.contains(content.convert(point, from: nil))
                && !overlay.bounds.contains(overlay.convert(point, from: nil))
        }
    }

    private func observeVisibility(of content: NSView?) {
        guard observedContent !== content else { return }
        observedContent?.removeObserver(self, forKeyPath: AVKitRuntime.visibilityKey)
        observedContent = nil
        guard let content, content.responds(to: NSSelectorFromString(AVKitRuntime.visibilityKey))
        else {
            return
        }
        observedContent = content
        content.addObserver(
            self,
            forKeyPath: AVKitRuntime.visibilityKey,
            options: .new,
            context: nil
        )
    }

    // 受影响的 AVKit 在计时到期时重新置位隐藏指针请求，随后同步通知控件显隐，最后才隐藏指针。
    // 移出画面时提前清标记会被覆盖，提前走原生退出路径又会让控制栏立即消失。
    override nonisolated func observeValue(
        forKeyPath keyPath: String?,
        of object: Any?,
        change: [NSKeyValueChangeKey: Any]?,
        context: UnsafeMutableRawPointer?
    ) {
        guard Thread.isMainThread, let content = object as? NSView,
            (change?[.newKey] as? NSNumber)?.boolValue == false
        else { return }
        MainActor.assumeIsolated {
            guard keyPath == AVKitRuntime.visibilityKey, content === observedContent,
                let pointer = pointerContext(), pointer.content === content, pointer.isOutsideVideo
            else { return }
            runtime.cancelPointerHide(in: content)
        }
    }
}

/// 封装当前系统的 AVKit 私有布局与方法签名，进程内只解析一次，不持有播放器或窗口。
///
/// 调用方只传入本次由 contentView(for:) 确认的内容视图。原始地址仅在主线程同步访问期间有效。
@MainActor
private struct AVKitRuntime {
    static let current = AVKitRuntime()
    static let visibilityKey = "showingPlaybackControls"
    private let contentClass: NSView.Type
    private let controlsController: Ivar
    private let hoverOffset: Int
    private let hidePointerOffset: Int
    private let interactionOffset: Int
    private let showSelector: Selector?

    private init?() {
        // 同一故障跨系统补丁版本存在。版本只限定起点，写入前须核对当前 AVKit 的布局和显隐接口。
        guard #available(macOS 27.3, *),
            let contentClass = NSClassFromString("AVDesktopPlayerViewContentView") as? NSView.Type,
            let getter = class_getInstanceMethod(
                contentClass,
                NSSelectorFromString(Self.visibilityKey)
            ),
            let encoding = method_getTypeEncoding(getter), String(cString: encoding) == "B16@0:8"
        else { return nil }

        // 以运行时元数据取得偏移，字段缺失、类型或存储范围不符时整项停用。
        let size = class_getInstanceSize(contentClass)
        func field(_ name: String, encoding: String, bytes: Int) -> Ivar? {
            guard let ivar = class_getInstanceVariable(contentClass, name),
                let type = ivar_getTypeEncoding(ivar), String(cString: type) == encoding
            else { return nil }
            let offset = ivar_getOffset(ivar)
            guard offset > 0, offset <= size - bytes, offset.isMultiple(of: bytes) else {
                return nil
            }
            return ivar
        }
        guard
            let hover = field(
                "_mouseIsOverControlsView",
                encoding: "B",
                bytes: MemoryLayout<UInt8>.size
            ),
            let hidePointer = field(
                "_wantsMouseHiddenOnControlsHide",
                encoding: "B",
                bytes: MemoryLayout<UInt8>.size
            ),
            let interaction = field(
                "_userInteractionCount",
                encoding: "q",
                bytes: MemoryLayout<Int64>.size
            ),
            let controller = field(
                "_controlsViewController",
                encoding: "@\"AVPlayerControlsViewController\"",
                bytes: MemoryLayout<AnyObject>.size
            )
        else { return nil }
        self.contentClass = contentClass
        controlsController = controller
        hoverOffset = ivar_getOffset(hover)
        hidePointerOffset = ivar_getOffset(hidePointer)
        interactionOffset = ivar_getOffset(interaction)

        // 只有松手后的重新计时依赖此方法，签名不匹配时仍可纠正悬停和指针状态。
        let selector = NSSelectorFromString("showControlsTemporarily")
        if let method = class_getInstanceMethod(contentClass, selector),
            let encoding = method_getTypeEncoding(method), String(cString: encoding) == "v16@0:8"
        {
            showSelector = selector
        } else {
            showSelector = nil
        }
    }

    func contentView(for overlay: NSView) -> NSView? {
        guard let window = overlay.window else { return nil }
        var ancestor = overlay.superview
        while let view = ancestor, !view.isKind(of: contentClass) { ancestor = view.superview }
        guard let ancestor, ancestor.window === window else { return nil }
        return ancestor
    }

    func idleHoveredControls(in content: NSView) -> NSView? {
        let base = Unmanaged.passUnretained(content).toOpaque()
        guard base.load(fromByteOffset: hoverOffset, as: UInt8.self) == 1,
            base.load(fromByteOffset: interactionOffset, as: Int64.self) == 0,
            let controller = object_getIvar(content, controlsController) as? NSViewController,
            controller.isViewLoaded
        else { return nil }
        return controller.view
    }

    func clearHover(in content: NSView) {
        clearFlag(in: content, offset: hoverOffset)
    }

    // 仅取消当前播放器的请求，不操作应用共享的 NSCursor，也不改动原生计时和动画。
    func cancelPointerHide(in content: NSView) {
        clearFlag(in: content, offset: hidePointerOffset)
    }

    private func clearFlag(in content: NSView, offset: Int) {
        withExtendedLifetime(content) {
            let base = Unmanaged.passUnretained(content).toOpaque()
            if base.load(fromByteOffset: offset, as: UInt8.self) == 1 {
                base.storeBytes(of: UInt8(0), toByteOffset: offset, as: UInt8.self)
            }
        }
    }

    func showTemporarily(in content: NSView) {
        guard let showSelector, content.responds(to: showSelector) else { return }
        content.perform(showSelector)
    }
}
