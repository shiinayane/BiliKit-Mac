import AppKit
import BiliApplication
import BiliModels

/// 评论条目的尺寸常量与高度测量，是评论行布局的唯一几何来源：条目的 `layout()` 与控制器的行高测量都经它计算。
@MainActor
package enum NativePlaybackCommentsItemMeasurement {
    package static let headerHeight: CGFloat = 42
    static let rootAvatarSize: CGFloat = 32
    static let replyAvatarSize: CGFloat = 22
    static let contentGap: CGFloat = 10
    static let rootVerticalInset: CGFloat = 12
    static let replyPanelLeading: CGFloat = 42
    static let replyPanelPadding: CGFloat = 9
    /// 根评论行与楼中楼面板之间的间距。
    static let rootPanelGap: CGFloat = 10
    /// 展开后底部页码条的行高，容得下 `NativePlaybackCommentReplyPager.itemSize` 的按钮。
    static let replyPagerHeight: CGFloat = 26
    /// 展开后顶部一行（“共 N 条回复”与收起）连同它下面的间距。
    static let replyHeaderRowHeight: CGFloat = 30
    /// 楼中楼里相邻两条回复之间的间距。
    static let replyRowSpacing: CGFloat = 8
    /// 最后一条回复与底部页码条之间的间距。
    static let replyFooterGap: CGFloat = 10
    /// 看对话时底部「加载更多」按钮的行高。
    static let dialogLoadMoreHeight: CGFloat = 24
    /// 加载中或失败说明一行的高度。
    static let replyStatusHeight: CGFloat = 32
    /// 状态行放标题与两行说明（暂无评论、已关闭、缺少评论标识）的高度。
    ///
    /// 加载中的转圈居中在同样高的行里，加载结束切到这些说明时行高不变、内容不位移。
    static let stateMessageHeight: CGFloat = 112
    /// 页脚“加载更多”按钮行的高度。
    ///
    /// 追加加载中的转圈居中在同样高的行里：点按钮到下一页到达之间文档高度不变，阅读位置不跳。
    static let footerLoadMoreHeight: CGFloat = 40

    package static func state(
        _ kind: NativePlaybackCommentsStateKind,
        width _: CGFloat
    ) -> CGFloat {
        switch kind {
        case .loading, .idle, .empty, .closed: stateMessageHeight
        case .failed: 48
        }
    }

    package static func footer(_ footer: NativePlaybackCommentsFooter) -> CGFloat {
        switch footer {
        case .loading, .loadMore: footerLoadMoreHeight
        case .failed, .stopped: 48
        case .end: 32
        }
    }

    package static func thread(
        _ presentation: NativePlaybackCommentThreadPresentation,
        width: CGFloat,
        textRenderer: NativePlaybackCommentTextRenderer? = nil
    ) -> CGFloat {
        let panelHeight = repliesPanel(
            thread: presentation.thread,
            replyState: presentation.replyState,
            width: repliesPanelWidth(threadWidth: width),
            textRenderer: textRenderer,
            textScope: presentation.textScope
        )
        let rootBottom = rootRowBottom(presentation, width: width, textRenderer: textRenderer)
        return ceil(
            rootBottom + (panelHeight > 0 ? rootPanelGap + panelHeight : 0) + rootVerticalInset
        )
    }

    /// 根评论行底边在条目里的纵坐标。
    static func rootRowBottom(
        _ presentation: NativePlaybackCommentThreadPresentation,
        width: CGFloat,
        textRenderer: NativePlaybackCommentTextRenderer? = nil
    ) -> CGFloat {
        rootVerticalInset
            + comment(
                presentation.thread.root,
                width: width,
                isReply: false,
                textRenderer: textRenderer,
                textScope: presentation.textScope
            )
    }

    /// 楼中楼面板顶边在条目里的纵坐标；条目布局与侧栏翻页后的定位共用。
    package static func repliesPanelTop(
        _ presentation: NativePlaybackCommentThreadPresentation,
        width: CGFloat,
        textRenderer: NativePlaybackCommentTextRenderer? = nil
    ) -> CGFloat {
        rootRowBottom(presentation, width: width, textRenderer: textRenderer) + rootPanelGap
    }

    static func repliesPanelWidth(threadWidth: CGFloat) -> CGFloat {
        max(80, threadWidth - replyPanelLeading)
    }

    static func comment(
        _ comment: BiliModels.Comment,
        width: CGFloat,
        isReply: Bool,
        textRenderer: NativePlaybackCommentTextRenderer? = nil,
        textScope: NativePlaybackCommentTextScope? = nil
    ) -> CGFloat {
        switch comment.payload {
        case .unavailable:
            return isReply ? 22 : 30
        case .available(let details):
            return NativePlaybackCommentRowGeometry(
                commentID: comment.id,
                details: details,
                width: width,
                isReply: isReply,
                textRenderer: textRenderer,
                textScope: textScope
            ).height
        }
    }

    static func repliesPanel(
        thread: CommentThread,
        replyState: PlaybackCommentReplyState?,
        width: CGFloat,
        textRenderer: NativePlaybackCommentTextRenderer? = nil,
        textScope: NativePlaybackCommentTextScope? = nil
    ) -> CGFloat {
        guard case .available(let details) = thread.root.payload,
            details.replyCount > 0
        else { return 0 }
        let innerWidth = max(60, width - replyPanelPadding * 2)
        var height = replyPanelPadding
        if let replyState, replyState.isExpanded {
            height += replyHeaderRowHeight
            let replies = replyState.shownReplies
            for (index, reply) in replies.enumerated() {
                height += comment(
                    reply,
                    width: innerWidth,
                    isReply: true,
                    textRenderer: textRenderer,
                    textScope: textScope
                )
                if index < replies.count - 1 { height += replyRowSpacing }
            }
            switch NativePlaybackCommentRepliesFooter(replyState) {
            case .loading, .failed, .emptyDialog:
                height += replyStatusHeight
            case .pager:
                if !replies.isEmpty { height += replyFooterGap }
                height += replyPagerHeight
            case .loadMoreDialog:
                if !replies.isEmpty { height += replyFooterGap }
                height += dialogLoadMoreHeight
            case .none:
                break
            }
        } else {
            let replies = Array(thread.replyPreview.prefix(2))
            for (index, reply) in replies.enumerated() {
                height += comment(
                    reply,
                    width: innerWidth,
                    isReply: true,
                    textRenderer: textRenderer,
                    textScope: textScope
                )
                if index < replies.count - 1 { height += replyRowSpacing }
            }
            if !replies.isEmpty { height += 9 }
            height += 24
        }
        return ceil(height + replyPanelPadding)
    }

    static func hasVisibleProvenance(_ values: [CommentProvenance]) -> Bool {
        values.contains(.adminPinned)
            || values.contains(.uploaderPinned)
            || values.contains(.uploaderLiked)
            || values.contains(.postedByViewer)
    }

    static let authorBadgeSpacing: CGFloat = 4

    /// 作者名字体：比正文小一号、中等字重，配合次要色，让每条评论的视觉起点落在正文上；行视图与宽度测量共用。
    ///
    /// 进程内只取一次：行视图在创建时设好字体后不再更新，测量必须用同一个字号；每次现取 `preferredFont` 要重新解析
    /// 字体描述，改宽度时每条可见评论每帧都会取。
    static let authorFont = NSFont.systemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .body).pointSize,
        weight: .medium
    )

    /// 作者名单行文字宽度，不超过 `maximumWidth`。
    ///
    /// 与行宽无关，按名字与字号缓存；拖动改宽度时每条可见评论每帧都要量，不缓存就每次都排一遍字形。
    static func authorNameTextWidth(
        _ author: CommentAuthor,
        maximumWidth: CGFloat
    ) -> CGFloat {
        let font = authorFont
        let key = AuthorNameWidthKey(name: author.name, pointSize: font.pointSize)
        if let width = authorNameWidths.value(for: key) {
            return min(maximumWidth, width)
        }
        let width = ceil((author.name as NSString).size(withAttributes: [.font: font]).width)
        authorNameWidths.insert(width, for: key)
        return min(maximumWidth, width)
    }

    /// 作者名标签的宽度：文字宽度加点按区域的余量，不超过 `maximumWidth`。
    static func authorNameWidth(textWidth: CGFloat, maximumWidth: CGFloat) -> CGFloat {
        min(maximumWidth, textWidth + 12)
    }

    private struct AuthorNameWidthKey: Hashable {
        let name: String
        let pointSize: CGFloat
    }

    /// 进程内共用的作者名宽度缓存，只是“名字与字号 → 宽度”的映射，不随侧栏拆除清空。
    private static let authorNameWidths = CostBoundedLRUCache<AuthorNameWidthKey, CGFloat>(
        limits: .commentAuthorWidths
    )
}

/// 可用评论行的唯一几何来源；`NativePlaybackCommentsItemMeasurement.comment` 的高度与
/// 行视图 `layout()` 共用，缓存高度不会与实际布局漂移。
@MainActor
struct NativePlaybackCommentRowGeometry {
    static let lineHeight: CGFloat = 18
    /// 元信息一行的行框高度：比名字行高 2pt，给图标与文字上下留出余量，也是操作点击区的高度。
    static let footerHeight: CGFloat = 20
    /// 元信息一行的节奏（见 `NativePlaybackCommentRowView.layoutFooter`）：组内间距小于组间距，层次靠留白分出。
    ///
    /// 时间与属地之间。
    static let footerInfoSpacing: CGFloat = 6
    /// 信息组与操作组之间；行窄时先缩到 `minimumFooterGroupSpacing`，再截断时间。
    static let footerGroupSpacing: CGFloat = 16
    static let minimumFooterGroupSpacing: CGFloat = 10
    /// 操作与操作之间，也决定点击区外延（各一半）；行窄时先缩到 `minimumFooterActionSpacing`。
    static let footerActionSpacing: CGFloat = 14
    static let minimumFooterActionSpacing: CGFloat = 10
    /// 截断后的时间至少要有这么宽才显示（约「11月…」）；更窄只剩省略号，不如让给属地。
    static let minimumFooterTimeWidth: CGFloat = 36
    static let wrappedBadgesY: CGFloat = 20
    /// 正文字号：比系统 body（13pt）大一号，侧栏评论以阅读为主；作者名与元信息仍用系统文字样式，靠颜色与字号低于正文。
    static let bodyFontSize: CGFloat = 14
    /// 正文每行的最小行高：14pt 时约 1.57 倍，中文段落不再密排。
    ///
    /// 同时高过小表情（18pt）撑出的行高，纯文字行与带小表情的行等高；大表情（36pt）的行仍按附件自然撑高，
    /// 不设最大行高以免大表情压到相邻行。TextKit 把多出的行高放在文字上方，所以正文首行文字比正文框顶低约 5pt。
    static let bodyLineHeight: CGFloat = 22
    /// 作者行与正文框之间的间距；正文首行上方已有最小行高多出的空白，这里只补足其余部分。
    static let authorToBodySpacing: CGFloat = 4
    static let bodyToPicturesSpacing: CGFloat = 8
    static let contentToFooterSpacing: CGFloat = 10
    static let footerToProvenanceSpacing: CGFloat = 6
    static let provenanceHeight: CGFloat = 20

    static var bodyFont: NSFont { .systemFont(ofSize: bodyFontSize) }

    /// 评论正文的基础文字属性：正文渲染器与没有渲染器时的回退测量共用，测出的高度与显示一致。
    static var bodyAttributes: [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.setParagraphStyle(NativePlaybackSidebarTextLayout.paragraphStyle)
        style.minimumLineHeight = bodyLineHeight
        return [
            .font: bodyFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style
        ]
    }

    let avatarFrame: NSRect
    let contentX: CGFloat
    let contentWidth: CGFloat
    let authorFrame: NSRect
    let badgesFrame: NSRect
    let bodyFrame: NSRect
    /// 没有图片时为 `.zero`。
    let picturesFrame: NSRect
    /// 元数据与点赞行的顶部位置。
    let footerY: CGFloat
    /// 没有可见来源标记时为 `.zero`。
    let provenanceFrame: NSRect
    let height: CGFloat

    init(
        commentID: CommentID,
        details: CommentDetails,
        width: CGFloat,
        isReply: Bool,
        textRenderer: NativePlaybackCommentTextRenderer?,
        textScope: NativePlaybackCommentTextScope?
    ) {
        /// 只为缩短本初始化里的常量引用。
        typealias Measurement = NativePlaybackCommentsItemMeasurement
        let avatarSize = isReply ? Measurement.replyAvatarSize : Measurement.rootAvatarSize
        avatarFrame = NSRect(x: 0, y: 0, width: avatarSize, height: avatarSize)
        let contentX = avatarSize + Measurement.contentGap
        let contentWidth = max(60, width - contentX)
        self.contentX = contentX
        self.contentWidth = contentWidth

        let badgesWidth = min(
            NativePlaybackCommentAuthorBadgesView.preferredWidth(
                for: details.author,
                isReply: isReply
            ),
            contentWidth
        )
        let authorTextWidth = Measurement.authorNameTextWidth(
            details.author,
            maximumWidth: contentWidth
        )
        let wrapsBadges =
            badgesWidth > 0
            && authorTextWidth + Measurement.authorBadgeSpacing + badgesWidth > contentWidth
        authorFrame = NSRect(
            x: contentX,
            y: 0,
            width: Measurement.authorNameWidth(
                textWidth: authorTextWidth,
                maximumWidth: contentWidth
            ),
            height: Self.lineHeight
        )
        badgesFrame = NSRect(
            x: wrapsBadges
                ? contentX
                : contentX + authorTextWidth
                    + (badgesWidth > 0 ? Measurement.authorBadgeSpacing : 0),
            y: wrapsBadges ? Self.wrappedBadgesY : 0,
            width: badgesWidth,
            height: Self.lineHeight
        )

        var y = (wrapsBadges ? badgesFrame.maxY : Self.lineHeight) + Self.authorToBodySpacing
        let bodyHeight = max(
            Self.bodyLineHeight,
            textRenderer.flatMap { renderer in
                textScope.map {
                    renderer.height(
                        details.content,
                        commentID: commentID,
                        width: contentWidth,
                        scope: $0
                    )
                }
            }
                ?? NativePlaybackSidebarTextLayout.height(
                    NSAttributedString(
                        string: details.content.message,
                        attributes: Self.bodyAttributes
                    ),
                    width: contentWidth
                )
        )
        bodyFrame = NSRect(x: contentX, y: y, width: contentWidth, height: bodyHeight)
        y += bodyHeight
        if details.content.pictureCount > 0 {
            y += Self.bodyToPicturesSpacing
            let pictureSize = NativePlaybackCommentPictureLayout.make(
                images: details.content.pictures,
                count: details.content.pictureCount,
                availableWidth: contentWidth
            ).size
            picturesFrame = NSRect(
                x: contentX,
                y: y,
                width: pictureSize.width,
                height: pictureSize.height
            )
            y += pictureSize.height
        } else {
            picturesFrame = .zero
        }
        y += Self.contentToFooterSpacing
        footerY = y
        y += Self.footerHeight
        if Measurement.hasVisibleProvenance(details.provenance) {
            y += Self.footerToProvenanceSpacing
            provenanceFrame = NSRect(
                x: contentX,
                y: y,
                width: contentWidth,
                height: Self.provenanceHeight
            )
            y += Self.provenanceHeight
        } else {
            provenanceFrame = .zero
        }
        height = ceil(max(avatarSize, y))
    }
}

/// 评论图片在列表格子与预览中的共同外观。
enum NativePlaybackCommentImageStyle {
    static let cornerRadius: CGFloat = 6
    /// 动图角标：距格子右上角的边距、左右内边距、字号与圆角。
    static let animationBadgeInset: CGFloat = 4
    static let animationBadgePadding: CGFloat = 4
    static let animationBadgeFontSize: CGFloat = 9
    static let animationBadgeCornerRadius: CGFloat = 3
}

/// 楼中楼面板展开后底部一行显示什么；面板配置、布局与行高测量共用这一份判断。
enum NativePlaybackCommentRepliesFooter: Equatable {
    /// 这一页或对话的这一页正在加载，且提示已经露出（见 `PlaybackCommentReplyState.isLoadingStatusVisible`）；
    /// 露出之前保留原来的页码条或「加载更多」。
    case loading
    /// 加载失败；可重试时带「重试」。
    case failed(CommentReadError)
    /// 楼中楼页码条。
    case pager
    /// 正在看的对话还有下一页。
    case loadMoreDialog
    /// 对话已到底却没有一条可显示的回复：给一句说明，面板不留空白。
    case emptyDialog
    /// 对话已到底，底部不留行。
    case none

    init(_ state: PlaybackCommentReplyState) {
        if let dialog = state.dialog {
            if dialog.isLoading, state.isLoadingStatusVisible {
                self = .loading
            } else if dialog.isLoading {
                self = .loadMoreDialog
            } else if let error = dialog.error {
                self = .failed(error)
            } else if dialog.isEnd {
                self = dialog.replies.isEmpty ? .emptyDialog : .none
            } else {
                self = .loadMoreDialog
            }
        } else if state.isLoading, state.isLoadingStatusVisible {
            self = .loading
        } else if let error = state.error {
            self = .failed(error)
        } else {
            self = .pager
        }
    }
}

extension CostBoundedLRUCacheLimits {
    /// 评论作者名宽度与作者标记宽度的缓存：每项成本记 1，各最多 1024 项。
    ///
    /// 一屏评论的作者通常远少于这个数；调小则滚过较多评论后回到前面时重新量字，调大只多占少量内存。
    static let commentAuthorWidths = CostBoundedLRUCacheLimits(
        maximumItemCost: 1,
        maximumTotalCost: 1_024
    )
}
