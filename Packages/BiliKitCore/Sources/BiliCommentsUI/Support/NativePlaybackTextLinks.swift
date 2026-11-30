import AppKit
import BiliApplication
import BiliModels

/// 评论正文与简介共用的链接属性：链接值按序号编码，点击时解码回目标；目标分 P 跳不到的时间戳不加链接。
///
/// 链接值只是内部序号，不能交给系统当地址显示：文本视图经 `configure` 关掉系统链接提示，需要提示的链接由
/// `apply` 另加 `.toolTip`。
@MainActor
package enum NativePlaybackTextLinks {
    private static let valuePrefix = "bilikit-comment-link-"

    /// 评论正文与简介文本视图的链接配置，两者在初始化时各调用一次。
    ///
    /// 替换系统默认链接样式时要带上手形指针，否则链接（含 @）悬停时仍是文本光标；手形只用在这里：
    /// HIG 只给链接用手形，卡片、列表行与作者入口等应用内点击区保持箭头。系统链接提示会把序号原样弹出，
    /// 必须关掉。
    package static func configure(_ textView: NSTextView) {
        textView.linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .cursor: NSCursor.pointingHand
        ]
        textView.displaysLinkToolTips = false
    }

    /// 给链接原文加链接属性与悬停提示；返回点击时按序号查找的目标，以及实际加上的链接。
    ///
    /// 时间戳按 `timestampLimits` 判断目标分 P（`N#` 前缀，没有时为正在播的分 P）能否跳到该秒数：
    /// 分 P 不存在、秒数超出上限或 `timestampLimits` 为 nil 时按普通文字显示。
    static func apply(
        _ links: [CommentLink],
        to attributed: NSMutableAttributedString,
        timestampLimits: TimestampSeekLimits?
    ) -> (targets: [CommentLinkTarget], applied: [CommentLink]) {
        var targets: [CommentLinkTarget] = []
        var applied: [CommentLink] = []
        for link in links {
            let range = NSRange(location: link.range.location, length: link.range.length)
            guard range.location >= 0, range.length > 0,
                NSMaxRange(range) <= attributed.length
            else { continue }
            if case .timestamp(let seconds, let page) = link.target,
                timestampLimits?.accepts(seconds: seconds, page: page) != true
            {
                continue
            }
            attributed.addAttribute(.link, value: "\(valuePrefix)\(targets.count)", range: range)
            if let toolTip = toolTip(for: link.target) {
                attributed.addAttribute(.toolTip, value: toolTip, range: range)
            }
            targets.append(link.target)
            applied.append(link)
        }
        return (targets, applied)
    }

    /// 站外链接与 b23.tv 短链提示真实地址，应用内目标不提示。
    ///
    /// 点开前能看到要去的域名；短链的文字常被换成视频标题，只有提示能看出它是短链。视频、@、空间、动态、专栏、时间戳与搜索词
    /// 都在应用内打开（动态读不到时才回到浏览器），文字已说明去处，提示网页地址反而像要打开浏览器。
    private static func toolTip(for target: CommentLinkTarget) -> String? {
        switch target {
        case .external(let reference), .shortLink(let reference):
            reference.remoteURL.absoluteString
        case .video, .timestamp, .member, .space, .dynamic, .article, .search:
            nil
        }
    }

    /// 点击时系统交回的链接值对应的目标；不是本类型编码的值时为 nil。
    package static func target(
        for value: Any,
        in targets: [CommentLinkTarget]
    ) -> CommentLinkTarget? {
        guard let value = value as? String,
            value.hasPrefix(valuePrefix),
            let index = Int(value.dropFirst(valuePrefix.count)),
            targets.indices.contains(index)
        else { return nil }
        return targets[index]
    }

    /// 把分段渲染的富文本拼成一份时，后面各段的链接序号顺延 `offset`，与拼起来的目标数组对上（专栏阅读栏）。
    package static func shiftIndexes(in attributed: NSMutableAttributedString, by offset: Int) {
        guard offset != 0 else { return }
        attributed.enumerateAttribute(
            .link,
            in: NSRange(location: 0, length: attributed.length)
        ) { value, range, _ in
            guard let value = value as? String, value.hasPrefix(valuePrefix),
                let index = Int(value.dropFirst(valuePrefix.count))
            else { return }
            attributed.addAttribute(.link, value: "\(valuePrefix)\(index + offset)", range: range)
        }
    }

    /// 有没有时间戳链接；只有这些文字随正在播的分 P 与其时长变化需要重新配置。
    package nonisolated static func containsTimestamp(_ links: [CommentLink]) -> Bool {
        links.contains { link in
            if case .timestamp = link.target { return true }
            return false
        }
    }

    /// 已经显示的同一段文字只因时间戳上限变化而重新渲染：时间戳在普通文字与链接之间切换时用
    /// `NativePlaybackSidebarFade.crossfade` 过渡，与 UP 主名片到达时的变色一致。
    ///
    /// `previous` 为 nil（首次配置、复用后）或文字本身变了（`content` 不同）时不过渡。评论正文与简介都按这条规则判断；
    /// 链接只改颜色、不改行高，文字视图尺寸不变，满足交叉淡化的前提。
    package nonisolated static func fadesTimestampChange<Content: Equatable>(
        from previous: (content: Content, limits: TimestampSeekLimits?)?,
        to next: (content: Content, limits: TimestampSeekLimits?)
    ) -> Bool {
        guard let previous else { return false }
        return previous.content == next.content && previous.limits != next.limits
    }
}
