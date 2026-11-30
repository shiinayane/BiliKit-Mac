import AppKit
import BiliCommentsUI
import BiliModels

/// 一张动态卡片在某个宽度下的全部帧，是卡片测高与卡片排版共用的唯一计算（`DynamicCardRendering.layout` 缓存它）。
///
/// 帧都在卡片视图自己的坐标里（左上为原点）；内容区内部的帧相对内容区（`DynamicContentLayout`）。正文高度经评论的正文
/// 渲染器按同一行数上限测量，标题与失效说明按侧栏文字的同一套 TextKit 设置测量，所以与卡片里的文本视图排出的一致。
struct DynamicCardLayout: Equatable {
    let avatar: CGRect
    let name: CGRect
    let subtitle: CGRect
    let content: DynamicContentLayout
    /// 底栏三列合起来的一行。
    let footer: CGRect
    let height: CGFloat

    @MainActor
    static func make(
        id: String,
        input: DynamicCardLayoutInput,
        width: CGFloat,
        renderer: NativePlaybackCommentTextRenderer
    ) -> Self {
        typealias Geometry = DynamicCardGeometry
        let padding = Geometry.cardPadding
        let innerWidth = max(1, width - padding * 2)
        let textX = padding + Geometry.avatarSide + Geometry.avatarTextSpacing
        let textWidth = max(0, width - textX - padding)
        var y = padding
        let avatar = CGRect(
            x: padding,
            y: y,
            width: Geometry.avatarSide,
            height: Geometry.avatarSide
        )
        let name = CGRect(
            x: textX,
            y: y + Geometry.nameTop,
            width: textWidth,
            height: Geometry.nameHeight
        )
        let subtitle = CGRect(
            x: textX,
            y: y + Geometry.subtitleTop,
            width: textWidth,
            height: Geometry.subtitleHeight
        )
        y += Geometry.avatarSide + Geometry.sectionSpacing
        let content = DynamicContentLayout.make(
            id: id,
            content: input.content,
            forward: input.forward,
            isForwardedOriginal: false,
            maximumTextLines: input.maximumTextLines,
            origin: CGPoint(x: padding, y: y),
            width: innerWidth,
            renderer: renderer
        )
        if content.frame.height > 0 { y = content.frame.maxY + Geometry.sectionSpacing }
        let footer = CGRect(x: padding, y: y, width: innerWidth, height: Geometry.footerHeight)
        y = footer.maxY + padding
        return Self(
            avatar: avatar,
            name: name,
            subtitle: subtitle,
            content: content,
            footer: footer,
            height: ceil(y)
        )
    }

    /// 底栏第 `index` 项（转发、评论、赞）的帧：三列等宽，内容在列里居中，左右各留 `footerHitPadding` 的点击区。
    func footerActionFrame(at index: Int, contentWidth: CGFloat) -> CGRect {
        typealias Geometry = DynamicCardGeometry
        let column = floor(footer.width / CGFloat(Geometry.footerColumnCount))
        let x = footer.minX + CGFloat(index) * column + floor((column - contentWidth) / 2)
        return CGRect(
            x: x - Geometry.footerHitPadding,
            y: footer.minY,
            width: contentWidth + Geometry.footerHitPadding * 2,
            height: footer.height
        )
    }
}

/// 内容区（动态本身，或转发框里的原动态）的帧：标题、正文、「全文」、主体、转发框与附加卡片自上而下排列。
///
/// `frame` 在父视图坐标里，其余帧相对内容区；没有任何内容时高度为 0。
struct DynamicContentLayout: Equatable {
    let frame: CGRect
    let title: CGRect?
    let text: CGRect?
    /// 正文超过行数上限被截断时「全文」的位置。
    let more: CGRect?
    let body: DynamicEmbedLayout?
    let forward: DynamicForwardLayout?
    let attachment: DynamicEmbedLayout?

    /// 正文渲染的作用域：同一个渲染器的失败记录与高度缓存按它区分动态本身与它转发的原动态。
    ///
    /// revision 取正文（原文、表情与链接）的哈希：动态被编辑过、ID 不变时，高度缓存不再命中旧正文排出的高度。缓存只在
    /// 内存里，进程内的哈希就够。
    static func textScope(
        id: String,
        isForwardedOriginal: Bool,
        text: CommentContent
    ) -> NativePlaybackCommentTextScope {
        var hasher = Hasher()
        hasher.combine(text.message)
        hasher.combine(text.emotes)
        hasher.combine(text.links)
        return .dynamic(
            id: id,
            isForwardedOriginal: isForwardedOriginal,
            revision: hasher.finalize()
        )
    }

    @MainActor
    static func make(
        id: String,
        content: DynamicCardContent,
        forward: DynamicCardForward?,
        isForwardedOriginal: Bool,
        maximumTextLines: Int?,
        origin: CGPoint,
        width: CGFloat,
        renderer: NativePlaybackCommentTextRenderer
    ) -> Self {
        typealias Geometry = DynamicCardGeometry
        var y: CGFloat = 0
        func beginSection() {
            if y > 0 { y += Geometry.sectionSpacing }
        }
        var title: CGRect?
        if let text = content.title {
            let height = NativePlaybackSidebarTextLayout.height(
                text,
                width: width,
                font: Geometry.titleFont
            )
            title = CGRect(x: 0, y: y, width: width, height: height)
            y += height
        }
        var textFrame: CGRect?
        var more: CGRect?
        if let text = content.text {
            beginSection()
            let measured = renderer.measurement(
                text,
                width: width,
                maximumLines: maximumTextLines,
                scope: textScope(id: id, isForwardedOriginal: isForwardedOriginal, text: text)
            )
            textFrame = CGRect(x: 0, y: y, width: width, height: measured.height)
            y += measured.height
            if measured.isTruncated {
                y += Geometry.moreSpacing
                more = CGRect(x: 0, y: y, width: width, height: Geometry.moreHeight)
                y += Geometry.moreHeight
            }
        }
        var body: DynamicEmbedLayout?
        if let embed = content.body {
            beginSection()
            let layout = DynamicEmbedLayout.make(embed, y: y, width: width)
            body = layout
            y = layout.frame.maxY
        }
        var forwardLayout: DynamicForwardLayout?
        if let forward {
            beginSection()
            let layout = DynamicForwardLayout.make(
                id: id,
                forward: forward,
                maximumTextLines: maximumTextLines,
                y: y,
                width: width,
                renderer: renderer
            )
            forwardLayout = layout
            y = layout.frame.maxY
        }
        var attachment: DynamicEmbedLayout?
        if let embed = content.attachment {
            beginSection()
            let layout = DynamicEmbedLayout.make(embed, y: y, width: width)
            attachment = layout
            y = layout.frame.maxY
        }
        return Self(
            frame: CGRect(x: origin.x, y: origin.y, width: width, height: ceil(y)),
            title: title,
            text: textFrame,
            more: more,
            body: body,
            forward: forwardLayout,
            attachment: attachment
        )
    }
}

/// 一块内嵌内容的帧（相对内容区）；图片另带格子排版。
enum DynamicEmbedLayout: Equatable {
    case pictures(frame: CGRect, layout: DynamicPictureLayout)
    case video(frame: CGRect)
    case browserOnly(frame: CGRect)

    var frame: CGRect {
        switch self {
        case .pictures(let frame, _), .video(let frame), .browserOnly(let frame): frame
        }
    }

    static func make(_ embed: DynamicCardEmbed, y: CGFloat, width: CGFloat) -> Self {
        typealias Geometry = DynamicCardGeometry
        switch embed {
        case .pictures(let pictures):
            let layout = DynamicPictureLayout.make(pictures: pictures, availableWidth: width)
            return .pictures(
                frame: CGRect(origin: CGPoint(x: 0, y: y), size: layout.size),
                layout: layout
            )
        case .video:
            return .video(frame: CGRect(x: 0, y: y, width: width, height: Geometry.videoHeight))
        case .browserOnly:
            return .browserOnly(
                frame: CGRect(x: 0, y: y, width: width, height: Geometry.browserOnlyHeight)
            )
        }
    }
}

/// 转发框的帧（相对内容区）：灰底圆角框里是原动态作者一行与原动态的内容区，或失效说明；框内的帧相对框。
indirect enum DynamicForwardLayout: Equatable {
    case available(frame: CGRect, header: CGRect, content: DynamicContentLayout)
    case unavailable(frame: CGRect, message: CGRect)

    var frame: CGRect {
        switch self {
        case .available(let frame, _, _), .unavailable(let frame, _): frame
        }
    }

    @MainActor
    static func make(
        id: String,
        forward: DynamicCardForward,
        maximumTextLines: Int?,
        y: CGFloat,
        width: CGFloat,
        renderer: NativePlaybackCommentTextRenderer
    ) -> Self {
        typealias Geometry = DynamicCardGeometry
        let padding = Geometry.forwardPadding
        let innerWidth = max(1, width - padding * 2)
        switch forward {
        case .available(_, _, _, let content):
            let header = CGRect(
                x: padding,
                y: padding,
                width: innerWidth,
                height: Geometry.forwardHeaderHeight
            )
            let nested = DynamicContentLayout.make(
                id: id,
                content: content,
                forward: nil,
                isForwardedOriginal: true,
                maximumTextLines: maximumTextLines,
                origin: CGPoint(x: padding, y: header.maxY + Geometry.forwardHeaderSpacing),
                width: innerWidth,
                renderer: renderer
            )
            let bottom = nested.frame.height > 0 ? nested.frame.maxY : header.maxY
            return .available(
                frame: CGRect(x: 0, y: y, width: width, height: ceil(bottom + padding)),
                header: header,
                content: nested
            )
        case .unavailable(let message):
            let height = NativePlaybackSidebarTextLayout.height(
                message,
                width: innerWidth,
                font: Geometry.forwardMessageFont
            )
            let messageFrame = CGRect(x: padding, y: padding, width: innerWidth, height: height)
            return .unavailable(
                frame: CGRect(x: 0, y: y, width: width, height: ceil(messageFrame.maxY + padding)),
                message: messageFrame
            )
        }
    }
}
