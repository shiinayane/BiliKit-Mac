import AppKit
import BiliApplication
import BiliModels

/// 一次正文渲染的作用域：正文属于谁（一串评论，或一条动态）与这份内容的 revision。
///
/// 附件加载失败按作用域记录，内容一变即是新作用域。评论按评论对象与根评论区分；动态卡片（BiliLibraryFeature）按动态
/// ID 与它是否是被转发的原动态区分，与评论共用同一个渲染器的失败记录与高度缓存，作用域不会相撞。
package struct NativePlaybackCommentTextScope: Hashable {
    private enum Owner: Hashable {
        case comments(subject: CommentSubjectIdentity, rootID: CommentID)
        case dynamic(id: String, isForwardedOriginal: Bool)
        case article(id: String, paragraph: Int)
    }

    private let owner: Owner
    let revision: Int

    init(subject: CommentSubjectIdentity, rootID: CommentID, revision: Int) {
        owner = .comments(subject: subject, rootID: rootID)
        self.revision = revision
    }

    /// 一条动态的正文（`isForwardedOriginal` 为 true 时是它转发的原动态的正文）；`dynamicID` 是动态的 `id_str`。
    package static func dynamic(
        id dynamicID: String,
        isForwardedOriginal: Bool,
        revision: Int
    ) -> Self {
        Self(
            owner: .dynamic(id: dynamicID, isForwardedOriginal: isForwardedOriginal),
            revision: revision
        )
    }

    /// 专栏阅读栏里的一段（`paragraph` 是它在正文里的序号）；`articleID` 是这篇专栏的动态 `id_str`。
    package static func article(id articleID: String, paragraph: Int) -> Self {
        Self(owner: .article(id: articleID, paragraph: paragraph), revision: 0)
    }

    private init(owner: Owner, revision: Int) {
        self.owner = owner
        self.revision = revision
    }

    /// 站内链接前是否加系统符号：动态与专栏正文的链接接口不给图标；评论的链接由接口给图标，不加。
    var marksInAppLinks: Bool {
        switch owner {
        case .comments: false
        case .dynamic, .article: true
        }
    }
}

/// 一段正文在某个宽度与行数上限下的排版结果：高度，以及是否因行数上限被截断。
package struct NativePlaybackCommentTextMeasurement: Equatable {
    package let height: CGFloat
    package let isTruncated: Bool
}

/// 评论正文的渲染器：把文字、接口链接、识别出的链接、时间戳与表情排成富文本，测量与显示共用同一结果。
///
/// 侧栏控制器持有一个，所有评论行共用；拥有“哪些表情或图标在哪个作用域里加载失败”的有界记录（最多 512 条，
/// 按先进先出淘汰；控制器每次更新只保留仍在呈现列表里的作用域，拆除时清空）。失败的附件在该作用域内改回原文，
/// 不再请求。图片加载经取图 port，不缓存图片。
///
/// 播放侧栏在主线程登记表情预取任务，按 URL 合并。换评论区、刷新、拆除时取消，析构时兜底。
/// 预取只填充窗口缓存，不写附件或失败记录，正文仍按自己的作用域取图。
///
/// 还拥有正文高度的有界缓存：行高测量与评论行的 `layout()` 都经 `height(_:commentID:width:scope:)` 取正文高度，
/// 同一宽度下只渲染、排版一次。失败记录一变（记下新的失败、丢掉不再呈现的作用域的记录、清空）缓存键里的
/// `failureRevision` 就递增，改回原文或重新加载后的高度不会沿用旧值。
@MainActor
package final class NativePlaybackCommentTextRenderer {
    /// 一个需要加载的附件：资源引用与解析出的地址；同一引用在一次渲染里只加载一次。
    package struct PendingAsset: Hashable {
        package let reference: CommentAssetReference
        let url: URL
    }

    /// 一次渲染的结果：富文本、按引用分组的附件（加载后统一换图）、待加载的附件、链接目标与读屏文本。
    package struct RenderedText {
        package let attributedString: NSAttributedString
        package let attachments: [CommentAssetReference: [NSTextAttachment]]
        package let pendingAssets: [PendingAsset]
        package let linkTargets: [CommentLinkTarget]
        /// 读屏文本：带标题的链接读标题，表情保留原文写法，图标不读。
        let accessibilityText: String
    }

    /// 限制每个侧栏并行预取的地址数，给可见行和头像留出请求空间。
    private static let maximumPrefetches = 9
    private var prefetches: [URL: Task<Void, Never>] = [:]

    private let imagePipeline: any VideoDetailImageLoading
    private let resolveURL: CommentAssetURLResolver
    /// 正文时间戳能跳到哪里；目标分 P 跳不到或为 nil 时时间戳按普通文字显示。
    ///
    /// 链接只改颜色、不改行高，所以测量不依赖它。
    package var timestampLimits: TimestampSeekLimits?
    private struct UnavailableAssetKey: Hashable {
        let scope: NativePlaybackCommentTextScope
        let reference: CommentAssetReference
    }

    /// 失败记录的上限：足够覆盖一屏评论里的表情与图标，又不让长时间浏览后的记录无界增长。
    private static let maximumUnavailableAssetCount = 512
    private var activeScopes: Set<NativePlaybackCommentTextScope> = []
    private var unavailableAssets: Set<UnavailableAssetKey> = []
    private var unavailableAssetOrder: [UnavailableAssetKey] = []
    private var unavailableAssetOrderHead = 0
    private static let standardPlaceholder = placeholderImage(side: 18)
    /// 链接前置小图标的边长，与正文字号相近。
    private static let linkIconSide: CGFloat = 16
    private static let largePlaceholder = placeholderImage(side: 36)

    /// 正文高度缓存的键。
    ///
    /// 宽度按原值比较：测量与布局给同一条评论的宽度来自同一套几何计算，相等即可命中；
    /// 不按宽度桶取整，避免把相差不到半点、换行却不同的宽度当成一样。评论不限行数（`maximumLines` 为 nil），
    /// 动态卡片的正文按 ID 区分作用域、不带评论 ID。
    private struct BodyHeightKey: Hashable {
        let scope: NativePlaybackCommentTextScope
        let commentID: CommentID?
        let width: CGFloat
        let maximumLines: Int?
        let failureRevision: Int
    }

    private let bodyHeights = CostBoundedLRUCache<
        BodyHeightKey, NativePlaybackCommentTextMeasurement
    >(
        limits: .commentBodyHeights
    )
    /// 失败记录的版本：`markUnavailable` 记下新失败、`retainFailureScopes` 丢掉失败记录与 `removeAllFailures`
    /// 时递增；正文高度缓存只认当前版本的条目。
    private var failureRevision = 0

    package init(
        imagePipeline: any VideoDetailImageLoading,
        resolveURL: @escaping CommentAssetURLResolver
    ) {
        self.imagePipeline = imagePipeline
        self.resolveURL = resolveURL
    }

    /// 由播放侧栏在快照排版前或邻近行出现时调用，复用正文的资源解析和图片管线。
    package func prefetchEmotes(_ row: NativePlaybackCommentThreadPresentation) {
        guard prefetches.count < Self.maximumPrefetches else { return }
        let replies = row.thread.panelReplies(row.replyState)
        for comment in [row.thread.root] + replies {
            guard case .available(let details) = comment.payload else { continue }
            for emote in details.content.emotes where emote.size != .unknown {
                guard prefetches.count < Self.maximumPrefetches else { return }
                guard let url = assetURL(emote.asset, scope: row.textScope),
                    prefetches[url] == nil,
                    imagePipeline.cachedImage(for: url, purpose: .commentEmote) == nil
                else { continue }
                // 在主线程排版期间就能开始请求。取消检查与删除在同一主线程回合，旧任务不会移除新任务。
                prefetches[url] = Task.detached(priority: .userInitiated) {
                    [weak self, imagePipeline] in
                    guard !Task.isCancelled else { return }
                    _ = await imagePipeline.image(for: url, purpose: .commentEmote)
                    await self?.finishPrefetch(url)
                }
            }
        }
    }

    private func finishPrefetch(_ url: URL) {
        guard !Task.isCancelled else { return }
        prefetches[url] = nil
    }

    /// 侧栏换评论区、刷新或拆除时只撤回预取等待者，已显示的行仍可继续取图。
    package func cancelEmotePrefetches() {
        for task in prefetches.values { task.cancel() }
        prefetches.removeAll()
    }

    isolated deinit { cancelEmotePrefetches() }

    func render(
        _ content: CommentContent,
        scope: NativePlaybackCommentTextScope
    ) -> RenderedText {
        render(
            content,
            scope: scope,
            baseAttributes: NativePlaybackCommentRowGeometry.bodyAttributes
        )
    }

    /// 按 `baseAttributes`（字体与段落样式）渲染：评论与动态卡片用评论正文的样式，专栏阅读栏用自己的字号与段落样式。
    ///
    /// `styling` 在链接着色之后、表情与带标题的链接替换原文之前调用，按 `content.message` 里的位置给文字加样式：替换会
    /// 改变后面文字的位置，样式先加上就随文字一起移动。附件的基线按 `baseAttributes` 的字体对齐。不缓存渲染结果
    /// （只缓存评论与卡片的正文高度，见 `BodyHeightKey`），不同样式的调用方互不影响。
    package func render(
        _ content: CommentContent,
        scope: NativePlaybackCommentTextScope,
        baseAttributes: [NSAttributedString.Key: Any],
        styling: (NSMutableAttributedString) -> Void = { _ in }
    ) -> RenderedText {
        let font = baseAttributes[.font] as? NSFont ?? NativePlaybackCommentRowGeometry.bodyFont
        let attributed = NSMutableAttributedString(
            string: content.message,
            attributes: baseAttributes
        )
        let (linkTargets, appliedLinks) = NativePlaybackTextLinks.apply(
            content.links,
            to: attributed,
            timestampLimits: timestampLimits
        )
        styling(attributed)

        // 表情、带标题或图标的链接与搜索词都要替换原文；从后往前替换，前面的位置不受影响，重叠的跳过。
        // 表情优先：与表情重叠的链接不替换，避免表情被拆开。
        var attachments: [CommentAssetReference: [NSTextAttachment]] = [:]
        var pendingByReference: [CommentAssetReference: PendingAsset] = [:]
        let spoken = NSMutableString(string: content.message)
        let decoratedLinks = appliedLinks.filter { link in
            (link.title != nil || link.icon != nil || link.target.isSearch)
                && !content.emotes.contains { Self.overlaps($0.range, link.range) }
        }
        let replacements =
            content.emotes.map(Replacement.emote) + decoratedLinks.map(Replacement.link)
        var replacedFrom = attributed.length
        for replacement in replacements.sorted(by: Replacement.reverseRangeOrder) {
            let range = NSRange(
                location: replacement.range.location,
                length: replacement.range.length
            )
            guard range.location >= 0, range.length > 0,
                NSMaxRange(range) <= replacedFrom
            else { continue }
            let replaced: NSAttributedString?
            switch replacement {
            case .emote(let emote):
                replaced = emoteText(
                    emote,
                    scope: scope,
                    font: font,
                    attachments: &attachments,
                    pending: &pendingByReference
                )
            case .link(let link):
                if let title = link.title {
                    spoken.replaceCharacters(in: range, with: title)
                }
                replaced = linkText(
                    link,
                    original: attributed.attributedSubstring(from: range),
                    scope: scope,
                    font: font,
                    attachments: &attachments,
                    pending: &pendingByReference
                )
            }
            guard let replaced else { continue }
            attributed.replaceCharacters(in: range, with: replaced)
            replacedFrom = range.location
        }
        // TextKit 取段首字符的段落样式；替换进来的表情附件不带属性，段首是表情时这一段会丢掉最小行高与换行方式。
        if let paragraphStyle = baseAttributes[.paragraphStyle] {
            attributed.addAttribute(
                .paragraphStyle,
                value: paragraphStyle,
                range: NSRange(location: 0, length: attributed.length)
            )
        }
        if scope.marksInAppLinks {
            Self.insertInAppSymbols(into: attributed, linkTargets: linkTargets, font: font)
        }
        NativePlaybackSidebarTextLayout.keepOpeningBracketsWhole(in: attributed)

        return RenderedText(
            attributedString: attributed,
            attachments: attachments,
            pendingAssets: pendingByReference.values.sorted {
                $0.url.absoluteString < $1.url.absoluteString
            },
            linkTargets: linkTargets,
            accessibilityText: spoken as String
        )
    }

    package func load(_ pending: PendingAsset) async -> VideoDetailImage? {
        await imagePipeline.image(for: pending.url, purpose: .commentEmote)
    }

    func markUnavailable(
        _ reference: CommentAssetReference,
        in scope: NativePlaybackCommentTextScope
    ) -> Bool {
        guard activeScopes.contains(scope) else { return false }
        let key = UnavailableAssetKey(scope: scope, reference: reference)
        if unavailableAssets.insert(key).inserted {
            unavailableAssetOrder.append(key)
            trimUnavailableAssetsIfNeeded()
            failureRevision &+= 1
        }
        return true
    }

    package func retainFailureScopes(_ scopes: Set<NativePlaybackCommentTextScope>) {
        activeScopes = scopes
        let retained = unavailableAssets.filter { scopes.contains($0.scope) }
        // 每次侧栏更新都会调到这里；只有真的丢掉了失败记录才作废正文高度，否则同一宽度下的缓存照常命中。
        if retained.count != unavailableAssets.count { failureRevision &+= 1 }
        unavailableAssets = retained
        unavailableAssetOrder = unavailableAssetOrder[
            unavailableAssetOrderHead...
        ].filter { unavailableAssets.contains($0) }
        unavailableAssetOrderHead = 0
    }

    /// 拆除时清空失败记录与正文高度缓存。
    package func removeAllFailures() {
        activeScopes.removeAll(keepingCapacity: false)
        unavailableAssets.removeAll(keepingCapacity: false)
        unavailableAssetOrder.removeAll(keepingCapacity: false)
        unavailableAssetOrderHead = 0
        failureRevision &+= 1
        bodyHeights.removeAll()
    }

    /// 首次绘制前只检查内存缓存，未完成的附件交给原有异步任务。
    func applyCached(_ asset: PendingAsset, to attachments: [NSTextAttachment]) -> Bool {
        guard let image = imagePipeline.cachedImage(for: asset.url, purpose: .commentEmote)
        else { return false }
        apply(image, to: attachments)
        return true
    }

    package func apply(
        _ result: VideoDetailImage,
        to attachments: [NSTextAttachment]
    ) {
        apply(result.image, to: attachments)
    }

    private func apply(_ image: CGImage, to attachments: [NSTextAttachment]) {
        for attachment in attachments {
            attachment.image = Self.fittedImage(image, side: attachment.bounds.width)
        }
    }

    /// 正文在 `width` 下的高度；同一作用域、同一条评论、同一宽度且失败记录未变时取缓存，否则渲染并排版一次。
    func height(
        _ content: CommentContent,
        commentID: CommentID,
        width: CGFloat,
        scope: NativePlaybackCommentTextScope
    ) -> CGFloat {
        measurement(
            content,
            commentID: commentID,
            width: width,
            maximumLines: nil,
            scope: scope
        ).height
    }

    /// 正文在 `width` 下、至多 `maximumLines` 行（nil 为不限）的高度与是否被截断，缓存规则同 `height`。
    ///
    /// 动态卡片（BiliLibraryFeature）的测高与卡片排版都经这里；显示时文本视图按同一行数上限截断
    /// （`NativePlaybackCommentTextView.maximumLines`），排版与这里用同一套 TextKit 设置
    /// （`NativePlaybackSidebarTextLayout.measure`）。
    package func measurement(
        _ content: CommentContent,
        width: CGFloat,
        maximumLines: Int?,
        scope: NativePlaybackCommentTextScope
    ) -> NativePlaybackCommentTextMeasurement {
        measurement(
            content,
            commentID: nil,
            width: width,
            maximumLines: maximumLines,
            scope: scope
        )
    }

    private func measurement(
        _ content: CommentContent,
        commentID: CommentID?,
        width: CGFloat,
        maximumLines: Int?,
        scope: NativePlaybackCommentTextScope
    ) -> NativePlaybackCommentTextMeasurement {
        let key = BodyHeightKey(
            scope: scope,
            commentID: commentID,
            width: width,
            maximumLines: maximumLines,
            failureRevision: failureRevision
        )
        if let measurement = bodyHeights.value(for: key) { return measurement }
        let measurement = NativePlaybackSidebarTextLayout.measure(
            render(content, scope: scope).attributedString,
            width: width,
            maximumLines: maximumLines
        )
        bodyHeights.insert(measurement, for: key)
        return measurement
    }

    private func trimUnavailableAssetsIfNeeded() {
        while unavailableAssets.count > Self.maximumUnavailableAssetCount,
            unavailableAssetOrderHead < unavailableAssetOrder.count
        {
            unavailableAssets.remove(unavailableAssetOrder[unavailableAssetOrderHead])
            unavailableAssetOrderHead += 1
        }
        if unavailableAssetOrderHead >= Self.maximumUnavailableAssetCount,
            unavailableAssetOrderHead * 2 >= unavailableAssetOrder.count
        {
            unavailableAssetOrder.removeFirst(unavailableAssetOrderHead)
            unavailableAssetOrderHead = 0
        }
    }

    private enum Replacement {
        case emote(CommentEmote)
        case link(CommentLink)

        var range: CommentTextRange {
            switch self {
            case .emote(let emote): emote.range
            case .link(let link): link.range
            }
        }

        static func reverseRangeOrder(_ lhs: Self, _ rhs: Self) -> Bool {
            if lhs.range.location != rhs.range.location {
                return lhs.range.location > rhs.range.location
            }
            return lhs.range.length < rhs.range.length
        }
    }

    /// 表情原文换成图片附件；资源不可用、尺寸未知或地址不合规时保留原文。
    private func emoteText(
        _ emote: CommentEmote,
        scope: NativePlaybackCommentTextScope,
        font: NSFont,
        attachments: inout [CommentAssetReference: [NSTextAttachment]],
        pending: inout [CommentAssetReference: PendingAsset]
    ) -> NSAttributedString? {
        guard emote.size != .unknown,
            let attachment = assetAttachment(
                emote.asset,
                side: Self.sideLength(for: emote.size),
                placeholder: Self.placeholder(for: emote.size),
                scope: scope,
                font: font,
                attachments: &attachments,
                pending: &pending
            )
        else { return nil }
        return NSAttributedString(attachment: attachment)
    }

    /// 接口给了标题或图标的链接：原文（多为网址）换成「图标 + 标题」；搜索词保留原文，后面跟一个放大镜，与官方一致。
    ///
    /// 沿用原文的链接与字体属性，点图标也能打开链接；图标不可用时只显示标题。放大镜是系统符号，不朗读（读屏读到的
    /// 仍是关键词本身，是不是链接由系统说明）。
    private func linkText(
        _ link: CommentLink,
        original: NSAttributedString,
        scope: NativePlaybackCommentTextScope,
        font: NSFont,
        attachments: inout [CommentAssetReference: [NSTextAttachment]],
        pending: inout [CommentAssetReference: PendingAsset]
    ) -> NSAttributedString {
        let attributes = original.attributes(at: 0, effectiveRange: nil)
        let text = NSMutableAttributedString()
        if let icon = link.icon,
            let attachment = assetAttachment(
                icon,
                side: Self.linkIconSide,
                placeholder: Self.standardPlaceholder,
                scope: scope,
                font: font,
                attachments: &attachments,
                pending: &pending
            )
        {
            text.append(NSAttributedString(attachment: attachment))
        }
        text.append(NSAttributedString(string: link.title ?? original.string))
        if link.target.isSearch,
            let symbol = Self.symbolAttachment(named: "magnifyingglass", font: font)
        {
            text.append(NSAttributedString(string: Self.symbolSpacing))
            text.append(NSAttributedString(attachment: symbol))
        }
        text.addAttributes(attributes, range: NSRange(location: 0, length: text.length))
        return text
    }

    /// 动态与专栏正文里的站内链接前插入系统符号（`inAppSymbol`）。
    ///
    /// 插在链接文字前、不替换文字，作者给链接文字加的样式（专栏的粗体、颜色）保留；符号沿用链接首字的属性，点符号
    /// 也打开链接，不朗读（读屏读到的仍是链接文字）。链接以附件开头（表情、接口图标）时不加。
    private static func insertInAppSymbols(
        into attributed: NSMutableAttributedString,
        linkTargets: [CommentLinkTarget],
        font: NSFont
    ) {
        var insertions:
            [(location: Int, symbol: String, attributes: [NSAttributedString.Key: Any])] =
                []
        attributed.enumerateAttribute(
            .link,
            in: NSRange(location: 0, length: attributed.length)
        ) { value, range, _ in
            guard let value,
                let target = NativePlaybackTextLinks.target(for: value, in: linkTargets),
                let symbol = inAppSymbol(for: target),
                attributed.attribute(.attachment, at: range.location, effectiveRange: nil) == nil
            else { return }
            let attributes = attributed.attributes(at: range.location, effectiveRange: nil)
            insertions.append((range.location, symbol, attributes))
        }
        // 从后往前插，前面的位置不受影响。
        for insertion in insertions.reversed() {
            guard let attachment = symbolAttachment(named: insertion.symbol, font: font) else {
                continue
            }
            let symbol = NSMutableAttributedString(attachment: attachment)
            symbol.append(NSAttributedString(string: symbolSpacing))
            symbol.addAttributes(
                insertion.attributes,
                range: NSRange(location: 0, length: symbol.length)
            )
            attributed.insert(symbol, at: insertion.location)
        }
    }

    /// 站内链接前的系统符号：视频是播放符号，空间、动态、专栏与短链是链接符号；@、时间戳、搜索词与站外链接不加（站外链接悬停时
    /// 显示地址，与站内的区分开）。
    private static func inAppSymbol(for target: CommentLinkTarget) -> String? {
        switch target {
        case .video: return "play.rectangle"
        case .space, .dynamic, .article, .shortLink: return "link"
        case .timestamp, .member, .external, .search: return nil
        }
    }

    /// 链接旁的系统符号（搜索词后的放大镜、站内链接前的符号）：按正文字号缩小一档、链接色，与文字之间隔一个细空格
    /// （`symbolSpacing`）。
    private static func symbolAttachment(named name: String, font: NSFont) -> NSTextAttachment? {
        let configuration = NSImage.SymbolConfiguration(
            pointSize: font.pointSize * symbolScale,
            weight: .regular
        )
        .applying(NSImage.SymbolConfiguration(paletteColors: [.linkColor]))
        guard
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
        else { return nil }
        let attachment = NSTextAttachment()
        attachment.image = image
        let size = image.size
        // 与正文的小写字母等高居中：附件基线在文字基线上，下移到 x 高度的中线。
        attachment.bounds = CGRect(
            x: 0,
            y: (font.xHeight - size.height) / 2,
            width: size.width,
            height: size.height
        )
        return attachment
    }

    /// 链接符号相对正文字号的比例；大了会比汉字还显眼，小了在高分屏上看不出是什么符号。
    private static let symbolScale: CGFloat = 0.85
    /// 符号与文字之间的细空格（U+2009）：普通空格在中文里太宽，不留又贴在字上。
    private static let symbolSpacing = "\u{2009}"

    private func assetURL(
        _ reference: CommentAssetReference,
        scope: NativePlaybackCommentTextScope
    ) -> URL? {
        guard !unavailableAssets.contains(UnavailableAssetKey(scope: scope, reference: reference))
        else { return nil }
        return resolveURL(reference, nil)
    }

    /// 小图片附件：已缓存时直接显示，否则先放占位并登记待加载；本作用域内已标记不可用时为 nil。
    private func assetAttachment(
        _ reference: CommentAssetReference,
        side: CGFloat,
        placeholder: NSImage,
        scope: NativePlaybackCommentTextScope,
        font: NSFont,
        attachments: inout [CommentAssetReference: [NSTextAttachment]],
        pending: inout [CommentAssetReference: PendingAsset]
    ) -> NSTextAttachment? {
        guard let url = assetURL(reference, scope: scope) else { return nil }
        let image = imagePipeline.cachedImage(for: url, purpose: .commentEmote)
        let attachment = makeAttachment(
            image: image,
            side: side,
            placeholder: placeholder,
            font: font
        )
        attachments[reference, default: []].append(attachment)
        if image == nil {
            pending[reference] = PendingAsset(reference: reference, url: url)
        }
        return attachment
    }

    private func makeAttachment(
        image: CGImage?,
        side: CGFloat,
        placeholder: NSImage,
        font: NSFont
    ) -> NSTextAttachment {
        let attachment = NSTextAttachment()
        attachment.allowsTextAttachmentView = false
        attachment.bounds = NSRect(
            x: 0,
            y: font.descender,
            width: side,
            height: side
        )
        attachment.image = image.map { Self.fittedImage($0, side: side) } ?? placeholder
        return attachment
    }

    /// 在边长为 `side` 的正方形里按原比例居中绘制：附件占位尺寸固定（测量不依赖图片），非方图不变形。
    private static func fittedImage(_ image: CGImage, side: CGFloat) -> NSImage {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        guard width > 0, height > 0, width != height else {
            return NSImage(cgImage: image, size: NSSize(width: side, height: side))
        }
        let scale = side / max(width, height)
        let drawn = NSRect(
            x: (side - width * scale) / 2,
            y: (side - height * scale) / 2,
            width: width * scale,
            height: height * scale
        )
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.draw(image, in: drawn)
            return true
        }
    }

    private static func overlaps(_ lhs: CommentTextRange, _ rhs: CommentTextRange) -> Bool {
        lhs.location < rhs.location + rhs.length && rhs.location < lhs.location + lhs.length
    }

    private static func sideLength(for size: CommentEmoteSize) -> CGFloat {
        switch size {
        case .standard: 18
        case .large: 36
        case .unknown: 18
        }
    }

    private static func placeholder(for size: CommentEmoteSize) -> NSImage {
        size == .large ? largePlaceholder : standardPlaceholder
    }

    private static func placeholderImage(side: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.quaternaryLabelColor.withAlphaComponent(0.18).setFill()
            NSBezierPath(
                roundedRect: rect.insetBy(dx: 1, dy: 1),
                xRadius: side / 4,
                yRadius: side / 4
            ).fill()
            return true
        }
    }
}

extension CostBoundedLRUCacheLimits {
    /// 评论与动态正文高度缓存：每项成本记 1，总上限即条目上限 4096（作用域 × 评论 × 宽度 × 行数上限）。
    ///
    /// 拖动改宽度时每个宽度、每条可见评论（含楼中楼回复）或动态正文各占一项，最久未用的先淘汰；调小则同一宽度下的
    /// 几轮布局更可能重新排版，调大只多占少量内存（每项一个 key 与一个排版结果）。
    static let commentBodyHeights = CostBoundedLRUCacheLimits(
        maximumItemCost: 1,
        maximumTotalCost: 4_096
    )
}
