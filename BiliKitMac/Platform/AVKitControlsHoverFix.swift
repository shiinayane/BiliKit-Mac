import AppKit
import ObjectiveC

/// 修正 AVKit 错留的控制栏悬停标记，跟随弹幕层进入和离开窗口，不持有播放器。
///
/// macOS 27.3 上指针离开控制栏后，原生计时器照常到期，但 AVKit 仍把鼠标当作停在控件上。
/// 公开的 controlsStyle 不能重置这个状态。换片重建宿主也无法恢复当前视频，还会打断焦点与弹幕绑定。
/// 仅纠正确认残留的悬停与指针退出状态，显隐时机和动画仍由 AVKit 控制。
///
/// 弹幕层持有本对象，离开窗口时释放。菜单、窗口通知和本应用的鼠标松开监听在主线程登记，析构时注销；
/// 监听和延迟复查均弱引用本对象。系统修复后连同弹幕层接线、全屏完成回调和白名单移除，见 ARCHITECTURE「播放页布局」。
@MainActor
final class AVKitControlsHoverFix: NSObject {
    private weak var overlay: NSView?
    private var mouseUpMonitor: Any?
    private let contentClass: NSView.Type
    private let controlsController: Ivar
    private let hoverOffset: Int
    private let hidePointerOffset: Int
    private let interactionOffset: Int

    /// 仅由弹幕层进入窗口时创建，独立全屏也以弹幕层所在窗口为准。
    init?(overlay: NSView) {
        guard let window = overlay.window else { return nil }
        // 直接写私有字段有内存破坏风险。只匹配实测的完整系统构建号，不把相邻补丁版视作相同布局。
        let verifiedBuild = "26C62"
        var length = verifiedBuild.utf8.count + 1
        var build = [CChar](repeating: 0, count: length)
        guard sysctlbyname("kern.osversion", &build, &length, nil, 0) == 0,
            build.elementsEqual(verifiedBuild.utf8CString),
            let contentClass = NSClassFromString("AVDesktopPlayerViewContentView") as? NSView.Type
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
        self.overlay = overlay
        super.init()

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
                    self?.recheckAfterInteraction(mouseReleased: true)
                }
            }
            return event
        }
    }

    isolated deinit {
        if let mouseUpMonitor { NSEvent.removeMonitor(mouseUpMonitor) }
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func interactionEnded(_ notification: Notification) {
        recheckAfterInteraction(regainedKey: notification.name == NSWindow.didBecomeKeyNotification)
    }

    /// 菜单关闭、切回窗口、拖动松手或宿主完成全屏切换时，指针静止可能没有后续移动事件。
    ///
    /// 等 AVKit 处理完当前交互后复查。弹幕层换窗时释放本对象，旧窗口排队的回调随之失效。
    func recheckAfterInteraction(mouseReleased: Bool = false, regainedKey: Bool = false) {
        DispatchQueue.main.async { [weak self] in
            self?.clearStaleHover(
                event: nil,
                mouseReleased: mouseReleased,
                regainedKey: regainedKey
            )
        }
    }

    /// 弹幕层转交跟踪区的移动与离开事件，交互结束后的复查用当前指针位置。
    func clearStaleHover(event: NSEvent?, mouseReleased: Bool = false, regainedKey: Bool = false) {
        guard let overlay, let window = overlay.window, window.isKeyWindow,
            event == nil || event?.window === window,
            NSEvent.pressedMouseButtons == 0, window.attachedSheet == nil
        else { return }
        var ancestor = overlay.superview
        while let view = ancestor, !view.isKind(of: contentClass) { ancestor = view.superview }
        guard let content = ancestor, content.window === window else { return }

        // 原始地址仅在主线程同步使用，保持内容视图存活到最后一次访问。拖动、菜单等交互仍归 AVKit。
        let base = Unmanaged.passUnretained(content).toOpaque()
        let hovered = base.load(fromByteOffset: hoverOffset, as: UInt8.self) == 1
        let wantsHiddenPointer =
            event?.type != .mouseMoved
            && base.load(fromByteOffset: hidePointerOffset, as: UInt8.self) == 1
        guard hovered || wantsHiddenPointer || regainedKey,
            base.load(fromByteOffset: interactionOffset, as: Int64.self) == 0,
            let controller = object_getIvar(content, controlsController) as? NSViewController,
            controller.isViewLoaded
        else { return }
        let controls = controller.view
        let point = event?.locationInWindow ?? window.mouseLocationOutsideOfEventStream
        let frame = controls.convert(controls.bounds, to: nil)
        guard controls.window === window, controls.isDescendant(of: content),
            !frame.isEmpty, !frame.contains(point)
        else { return }

        // 菜单可能向画面内或画面外展开。和直接从进度条划出视频一样，画面外不会命中内容视图。
        let outsideVideo =
            !content.bounds.contains(content.convert(point, from: nil))
            && !overlay.bounds.contains(overlay.convert(point, from: nil))
        if !outsideVideo {
            guard hovered, event?.type != .mouseExited, let container = content.superview,
                let hit = content.hitTest(container.convert(point, from: nil)),
                !hit.isDescendant(of: controls)
            else { return }
        }
        withExtendedLifetime(content) {
            // 切走时 AVKit 可能留下随控制栏隐藏指针的请求，切回时指针却已在侧栏等视频外的位置。
            // 只取消这个视图的待处理请求，不操作应用共享的 NSCursor，也不干预画面内的正常隐藏。
            if outsideVideo && wantsHiddenPointer {
                base.storeBytes(of: UInt8(0), toByteOffset: hidePointerOffset, as: UInt8.self)
            }
            if hovered {
                base.storeBytes(of: UInt8(0), toByteOffset: hoverOffset, as: UInt8.self)
            }
        }

        // 切走期间移出视频会漏掉 AVKit 的退出事件。只清请求仍会被旧计时器到期时重新置位。
        // 仅在切回且指针确实在画面外时补上原生退出处理，避免提前结束画面内的隐藏计时。
        if regainedKey && outsideVideo {
            finishPointerExit(in: content)
        }

        // 拖动时原生隐藏计时可能已经到期。此时只清标记会让控制栏在滑块收起前消失。
        // 仅在松手且确实清除了残留悬停时，请 AVKit 重新短暂显示；签名不符就保留原有计时。
        guard hovered, mouseReleased else { return }
        let showTemporarily = NSSelectorFromString("showControlsTemporarily")
        guard let method = class_getInstanceMethod(contentClass, showTemporarily),
            let encoding = method_getTypeEncoding(method), String(cString: encoding) == "v16@0:8",
            content.responds(to: showTemporarily)
        else { return }
        content.perform(showTemporarily)
    }

    private func finishPointerExit(in content: NSView) {
        // 此构建的 mouseExited: 以触发值 2 结束移动计时，交给 AVKit 判断暂停等状态下是否保留控件。
        let mouseExited: UInt = 2
        let selector = NSSelectorFromString("_hideControlsWithTrigger:")
        guard let method = class_getInstanceMethod(contentClass, selector),
            let encoding = method_getTypeEncoding(method),
            String(cString: encoding) == "v24@0:8Q16",
            content.responds(to: selector)
        else { return }
        typealias Hide = @convention(c) (AnyObject, Selector, UInt) -> Void
        let hide = unsafeBitCast(method_getImplementation(method), to: Hide.self)
        hide(content, selector, mouseExited)
    }
}
