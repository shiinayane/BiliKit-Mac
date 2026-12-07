import BiliUI
import SwiftUI

/// 播放页主区：视频取剩余空间里最大的 16:9，下方是固定高度的横排（`PlaybackShelf`）；主区不滚动。
///
/// 标题与数据在工具栏，弹幕设置在工具栏弹出面板，简介、选集与评论在侧栏。真实页面与加载骨架
/// 共用这一份布局，加载完成时视频与推荐位置不跳动。
struct PlaybackDetailLayout<Player: View, Related: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    private let isShelfExpanded: Bool
    private let player: Player
    private let related: Related

    init(
        isShelfExpanded: Bool,
        @ViewBuilder player: () -> Player,
        @ViewBuilder related: () -> Related
    ) {
        self.isShelfExpanded = isShelfExpanded
        self.player = player()
        self.related = related()
    }

    var body: some View {
        VStack(spacing: 0) {
            player
                .aspectRatio(PlaybackPageLayout.playerAspectRatio, contentMode: .fit)
                // 投影画在播放器下方的同尺寸形状上：播放器是经 NSViewRepresentable 宿主的
                // AVPlayerView，直接对它用 `.shadow` 不可靠。画面没有圆角裁切，形状因此也是直角。
                .background {
                    Rectangle()
                        .fill(.black)
                        .shadow(
                            color: .black.opacity(
                                PlaybackPageLayout.playerShadowOpacity(colorScheme)
                            ),
                            radius: PlaybackPageLayout.playerShadowRadius,
                            y: PlaybackPageLayout.playerShadowOffsetY
                        )
                }
                .padding(.horizontal, PlaybackPageLayout.horizontalContentPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            PlaybackShelfRevealLayout(progress: isShelfExpanded ? 1 : 0) {
                related
            }
        }
        .padding(.top, PlaybackPageLayout.verticalContentPadding)
        .padding(.bottom, PlaybackPageLayout.relatedBottomPadding)
        // 只有手动开关才动画。骨架切换时新建的 AppKit 视图会从初始 frame 飞入，由外层交叉淡化即可。
        .transaction {
            if !$0[PlaybackShelfToggleTransaction.self] { $0.animation = nil }
        }
    }
}

/// 标记播放页开关发起的动画事务，供 `PlaybackDetailLayout` 保留横排动画。
enum PlaybackShelfToggleTransaction: TransactionKey {
    static let defaultValue = false
}

/// 按展开进度分配垂直空间，横排本身始终使用完整尺寸，以维持原生滚动视图的安全区和卡片布局。
///
/// 横排随底部空间一起进出窗口，由窗口边缘裁切；给 AppKit 横排套 SwiftUI 裁切或过渡会丢失水平安全区。
private struct PlaybackShelfRevealLayout: Layout {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    // 补回随横排一起移走的底边留白。把这段空间放在横排前面，横排收起时才能继续退到窗口外。
    private var bottomPaddingCompensation: CGFloat {
        (PlaybackPageLayout.verticalContentPadding - PlaybackPageLayout.relatedBottomPadding)
            * (1 - progress)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let shelf = subviews.first else {
            return CGSize(width: 0, height: bottomPaddingCompensation)
        }
        let size = shelf.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(
            width: size.width,
            height: bottomPaddingCompensation
                + (PlaybackPageLayout.sectionSpacing + size.height) * progress
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        subviews.first?.place(
            at: CGPoint(
                x: bounds.minX,
                y: bounds.minY + bottomPaddingCompensation + PlaybackPageLayout.sectionSpacing
            ),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: nil)
        )
    }
}

/// 播放页主区的几何常量，真实页面与骨架共用。
enum PlaybackPageLayout {
    /// 给播放器和横排留出同一次进出窗口的时间，又不打断连续的布局操作。
    static let shelfToggleDuration = 0.28
    static let horizontalContentPadding: CGFloat = 40
    /// 工具栏到视频、推荐卡片到窗口底边的距离。
    static let verticalContentPadding: CGFloat = 24
    static let sectionSpacing: CGFloat = 18
    static let playerAspectRatio: CGFloat = 16.0 / 9.0
    /// 横排卡片下方已有可视区留白，页面只补足剩余部分。
    static let relatedBottomPadding = max(
        0,
        verticalContentPadding - VideoCardShelfGeometry.bottomInset
    )
    /// 视频投影的模糊半径。
    ///
    /// 加上下移量约 16pt，留在 `sectionSpacing` 之内，不压到下方推荐横排；调大前先确认间距。
    static let playerShadowRadius: CGFloat = 12
    /// 投影下移量：光源略偏上，画面像浮在背景之上；顶部只剩约 8pt 阴影，远小于顶部留白。
    static let playerShadowOffsetY: CGFloat = 4

    /// 浅色外观的投影不透明度：保持轻，只把画面边缘与背景分开。
    static let playerShadowLightOpacity: Double = 0.22
    /// 深色外观的投影不透明度。
    ///
    /// 深色背景本身接近黑色，投影要比浅色深得多才分辨得出边缘。
    static let playerShadowDarkOpacity: Double = 0.8

    static func playerShadowOpacity(_ colorScheme: ColorScheme) -> Double {
        colorScheme == .dark ? playerShadowDarkOpacity : playerShadowLightOpacity
    }
}
