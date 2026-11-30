import AppKit
import BiliVideoCollectionUI

/// 卡片取图时集合项交下来的身份与 port：卡片 ID 加配置代次（晚到的图按它丢弃）、网格包过的取图 port（封面与头像经它取，
/// 保活摘下时能替视野内卡片留图）与渲染资源（图片格子的地址与取图）。
@MainActor
struct DynamicCardImageContext {
    let identity: NativeVideoReuseIdentity
    let currentIdentity: @MainActor () -> NativeVideoReuseIdentity?
    let pipeline: any NativeVideoImageLoading
    let rendering: DynamicCardRendering
}

/// 内嵌视频卡：左边 16:9 封面（右下角时长），右边两行标题与播放、弹幕数；整块可点，在应用内播放。
///
/// 拥有封面的图片位（`NativeCardImageSlot`），取消与清空由集合项经 `cancelImageRequest`、`releaseImage` 驱动；
/// 晚到的封面按集合项的复用身份丢弃。
@MainActor
final class DynamicCardVideoView: DynamicCardPressableView {
    private let cover = NativeVideoLayerImageView(
        placeholderSystemSymbolName: "play.rectangle",
        placeholderTintColor: .quaternaryLabelColor
    )
    private let coverSlot = NativeCardImageSlot(kind: .cover)
    private let durationLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let statsLabel = NSTextField(labelWithString: "")
    private var video: DynamicCardVideo?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = DynamicCardGeometry.embedCornerRadius
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        titleLabel.font = DynamicCardGeometry.videoTitleFont
        titleLabel.maximumNumberOfLines = DynamicCardGeometry.videoTitleLines
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.cell?.truncatesLastVisibleLine = true
        statsLabel.font = DynamicCardGeometry.secondaryFont
        statsLabel.textColor = .secondaryLabelColor
        statsLabel.lineBreakMode = .byTruncatingTail
        durationLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        durationLabel.textColor = .white
        durationLabel.drawsBackground = true
        durationLabel.backgroundColor = NSColor.black.withAlphaComponent(0.55)
        for view in [cover, titleLabel, statsLabel] {
            view.setAccessibilityElement(false)
            addSubview(view)
        }
        durationLabel.setAccessibilityElement(false)
        cover.addSubview(durationLabel)
    }

    override func updateLayer() {
        super.updateLayer()
        layer?.borderColor = NSColor.separatorColor.cgColor(for: effectiveAppearance)
    }

    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func configure(_ video: DynamicCardVideo, onPress: @escaping () -> Void) {
        if self.video?.coverURL != video.coverURL {
            coverSlot.cancel()
            coverSlot.clear()
            cover.setImage(nil, animated: false)
        }
        self.video = video
        self.onPress = onPress
        titleLabel.stringValue = video.title
        durationLabel.stringValue = video.durationText.map { " \($0) " } ?? ""
        durationLabel.isHidden = video.durationText == nil
        statsLabel.attributedStringValue = Self.stats(video)
        setAccessibilityLabel(video.accessibilityLabel)
        needsLayout = true
    }

    /// 只在空闲时发起；缓存命中当帧上图。
    func requestImage(_ context: DynamicCardImageContext) {
        coverSlot.requestIfIdle(
            video?.coverURL,
            identity: context.identity,
            currentIdentity: context.currentIdentity,
            pipeline: context.pipeline
        ) { [weak self] image, fadesIn in
            self?.cover.setImage(image, animated: fadesIn)
        }
    }

    var displayedImage: (url: URL, image: CGImage)? { coverSlot.displayedImage }

    func cancelImageRequest() {
        coverSlot.cancel()
    }

    func releaseImage() {
        coverSlot.cancel()
        coverSlot.clear()
        cover.setImage(nil, animated: false)
    }

    func reset() {
        releaseImage()
        video = nil
        onPress = nil
        setAccessibilityLabel(nil)
    }

    override func layout() {
        super.layout()
        typealias Geometry = DynamicCardGeometry
        cover.frame = NSRect(x: 0, y: 0, width: Geometry.videoCoverWidth, height: bounds.height)
        let badge = durationLabel.fittingSize
        durationLabel.frame = NSRect(
            x: Geometry.videoCoverWidth - badge.width - Geometry.videoBadgeInset,
            y: bounds.height - badge.height - Geometry.videoBadgeInset,
            width: badge.width,
            height: badge.height
        )
        let x = Geometry.videoCoverWidth + Geometry.videoTextInset
        let width = max(0, bounds.width - x - Geometry.videoTextInset)
        let titleHeight = ceil(
            Geometry.videoTitleFont.boundingRectForFont.height
                * CGFloat(Geometry.videoTitleLines)
        )
        titleLabel.preferredMaxLayoutWidth = width
        titleLabel.frame = NSRect(
            x: x,
            y: Geometry.videoTextInset,
            width: width,
            height: titleHeight
        )
        statsLabel.frame = NSRect(
            x: x,
            y: bounds.height - Geometry.videoTextInset - Geometry.videoStatsHeight,
            width: width,
            height: Geometry.videoStatsHeight
        )
    }

    /// 播放与弹幕数，各带一个 SF Symbol；认不出的计数省略。
    private static func stats(_ video: DynamicCardVideo) -> NSAttributedString {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: DynamicCardGeometry.secondaryFont,
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let output = NSMutableAttributedString()
        for (symbol, value) in [
            ("play.rectangle", video.viewCountText), ("text.bubble", video.danmakuCountText)
        ] {
            guard let value else { continue }
            if output.length > 0 {
                output.append(NSAttributedString(string: statsSeparator, attributes: attributes))
            }
            if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(
                    NSImage.SymbolConfiguration(
                        pointSize: DynamicCardGeometry.secondaryFont.pointSize,
                        weight: .regular
                    )
                    .applying(NSImage.SymbolConfiguration(paletteColors: [.secondaryLabelColor]))
                )
            {
                let attachment = NSTextAttachment()
                attachment.image = image
                output.append(NSAttributedString(attachment: attachment))
            }
            output.append(NSAttributedString(string: " \(value)", attributes: attributes))
        }
        return output
    }

    /// 播放数与弹幕数之间的留白。
    private static let statsSeparator = "\u{2003}\u{2003}"
}

/// 「在浏览器中打开」卡片：直播、剧集、商品、投票等应用里不展示的内容统一成一行说明，点它与点卡片一样在浏览器里打开
/// 这条动态，所以自己不接收点按。
@MainActor
final class DynamicCardBrowserOnlyView: NSView {
    nonisolated override var isFlipped: Bool { true }
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = DynamicCardGeometry.embedCornerRadius
        icon.image = NSImage(systemSymbolName: "safari", accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(
            pointSize: DynamicCardGeometry.secondaryFont.pointSize,
            weight: .regular
        )
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        label.font = DynamicCardGeometry.secondaryFont
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        addSubview(icon)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor(for: effectiveAppearance)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func configure(text: String) {
        label.stringValue = text
        needsLayout = true
    }

    override func layout() {
        super.layout()
        typealias Geometry = DynamicCardGeometry
        let iconSize = icon.intrinsicContentSize
        icon.frame = NSRect(
            x: Geometry.browserOnlyInset,
            y: floor((bounds.height - iconSize.height) / 2),
            width: iconSize.width,
            height: iconSize.height
        )
        let x = icon.frame.maxX + Geometry.browserOnlyInset / 2
        let height = label.fittingSize.height
        label.frame = NSRect(
            x: x,
            y: floor((bounds.height - height) / 2),
            width: max(0, bounds.width - x - Geometry.browserOnlyInset),
            height: height
        )
    }
}
