import BiliModels
import BiliUI
import BiliVideoCollectionUI
import SwiftUI

/// 综合第一页置顶的用户：视频网格顶部附加视图里每人一块带边框的区域，上面一行是这个人（点开压一层空间页），下面是接口随带的
/// 几个投稿（点开播放）。
///
/// 投稿按下面视频网格的列数排（`CardGridGeometry.video`），接口给的不够时右边留空，不另外请求。区域高度随宽度变，排法与
/// 高度都由 `SearchTopUsersLayout` 算。网格顶部附加视图的高度要预先给出，调用方只拿得到搜索结果区的 SwiftUI 宽度，经典
/// 滚动条时它比集合视图（附加视图宿主的宽度）宽一条滚动条；所以 `height` 按外宽预留，`body` 按宿主实际给的宽度排：
/// 宽度越小卡片越矮，内容不会高过预留、也不会宽过宿主，最多下面多出几点空白。
struct SearchTopUsersAccessory: View {
    @Environment(\.locale) private var locale
    let users: [SearchUser]
    /// 按外宽预留的高度（`SearchTopUsersLayout.height`）。
    let height: CGFloat
    let imageLoader: any NativeVideoImageLoading
    let onOpenUser: (VideoOwner) -> Void
    let onSelectVideo: (String) -> Void

    var body: some View {
        GeometryReader { proxy in
            blocks(layout: SearchTopUsersLayout(width: proxy.size.width, users: users))
        }
        .frame(height: height)
    }

    private func blocks(layout: SearchTopUsersLayout) -> some View {
        VStack(alignment: .leading, spacing: SearchTopUsersLayout.blockSpacing) {
            ForEach(users) { user in
                VStack(alignment: .leading, spacing: SearchTopUsersLayout.sectionSpacing) {
                    userRow(user)
                    if !user.recentVideos.isEmpty {
                        HStack(alignment: .top, spacing: CardGridGeometry.video.horizontalSpacing) {
                            ForEach(user.recentVideos.prefix(layout.columns), id: \.bvid) { video in
                                SearchTopUserVideo(
                                    video: video,
                                    layout: layout,
                                    imageLoader: imageLoader,
                                    onSelect: onSelectVideo
                                )
                            }
                        }
                    }
                }
                .padding(SearchTopUsersLayout.innerPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    .quinary,
                    in: RoundedRectangle(cornerRadius: SearchTopUsersLayout.cornerRadius)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: SearchTopUsersLayout.cornerRadius)
                        .strokeBorder(.separator)
                }
            }
        }
        .padding(.horizontal, CardGridGeometry.video.contentPadding)
        .padding(.top, SearchTopUsersLayout.topPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func userRow(_ user: SearchUser) -> some View {
        let subtitle = SearchUserCard.subtitle(user, locale: locale)
        let videoCount = BrowseFeatureStrings.localized(
            "\(VideoMetadataFormatting.compactCount(user.videoCount, locale: locale))投稿",
            locale: locale
        )
        return Button {
            onOpenUser(user.owner)
        } label: {
            HStack(spacing: SearchTopUsersLayout.avatarTextSpacing) {
                NativeVideoImageView(
                    url: BiliImageThumbnail.url(user.owner.avatarURL, size: .avatar),
                    kind: .avatar,
                    imageLoader: imageLoader
                )
                .frame(
                    width: SearchTopUsersLayout.avatarSize,
                    height: SearchTopUsersLayout.avatarSize
                )
                .clipShape(Circle())
                VStack(alignment: .leading, spacing: SearchTopUsersLayout.nameSubtitleSpacing) {
                    Text(user.owner.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Text(videoCount)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(height: SearchTopUsersLayout.userRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            ListFormatter.localizedString(byJoining: [user.owner.name, subtitle, videoCount])
        )
        .accessibilityHint(BrowseFeatureStrings.localized("查看空间", locale: locale))
    }
}

/// 置顶用户下的一个投稿：封面（右下角时长）、两行标题、播放数与日期；各段高度固定，与 `SearchTopUsersLayout` 的计算一致。
private struct SearchTopUserVideo: View {
    @Environment(\.locale) private var locale
    let video: SearchVideo
    let layout: SearchTopUsersLayout
    let imageLoader: any NativeVideoImageLoading
    let onSelect: (String) -> Void

    var body: some View {
        let views = VideoMetadataFormatting.compactCount(video.statistics.viewCount, locale: locale)
        let date = VideoMetadataFormatting.publishedDate(video.publishedAt, locale: locale)
        let duration = video.durationSeconds.map { VideoDurationFormatting.string(seconds: $0) }
        Button {
            onSelect(video.bvid)
        } label: {
            VStack(alignment: .leading, spacing: SearchTopUsersLayout.textSpacing) {
                NativeVideoImageView(
                    url: BiliImageThumbnail.url(video.coverURL, size: .videoCover),
                    kind: .cover,
                    imageLoader: imageLoader
                )
                .frame(width: layout.cardWidth, height: layout.coverHeight)
                .clipShape(RoundedRectangle(cornerRadius: VideoCardGeometry.coverCornerRadius))
                .overlay(alignment: .bottomTrailing) {
                    if let duration {
                        Text(duration)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, SearchTopUsersLayout.durationHorizontalPadding)
                            .padding(.vertical, SearchTopUsersLayout.durationVerticalPadding)
                            .background(
                                .black.opacity(SearchTopUsersLayout.durationBackgroundOpacity),
                                in: Capsule()
                            )
                            .padding(SearchTopUsersLayout.durationInset)
                    }
                }
                Text(video.title)
                    .font(.callout)
                    .lineLimit(2)
                    .frame(height: SearchTopUsersLayout.titleHeight, alignment: .topLeading)
                Text(verbatim: "\(views) · \(date)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(height: SearchTopUsersLayout.metaHeight)
            }
            .frame(width: layout.cardWidth, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            ListFormatter.localizedString(
                byJoining: [
                    video.title,
                    BrowseFeatureStrings.localized("播放 \(views)", locale: locale),
                    duration,
                    date
                ].compactMap(\.self)
            )
        )
    }
}

/// 置顶用户区域的几何：每块的排法与整个附加视图的高度，`SearchTopUsersAccessory` 与网格顶部附加视图共用这一份计算。
struct SearchTopUsersLayout: Equatable {
    static let topPadding: CGFloat = 16
    /// 区域与第一行视频之间的距离，与视频网格的行距相同。
    static var bottomPadding: CGFloat { CardGridGeometry.video.verticalSpacing }
    static let innerPadding: CGFloat = 16
    static let cornerRadius: CGFloat = 12
    static let userRowHeight: CGFloat = 56
    static let avatarSize: CGFloat = 48
    static let avatarTextSpacing: CGFloat = 12
    static let nameSubtitleSpacing: CGFloat = 3
    static let sectionSpacing: CGFloat = 14
    static let blockSpacing: CGFloat = 12
    static let textSpacing: CGFloat = 6
    /// 两行 `.callout` 的高度；标题按两行留位，一行时下面空着，投稿之间的播放数对齐。
    static let titleHeight: CGFloat = 38
    static let metaHeight: CGFloat = 16
    static let durationHorizontalPadding: CGFloat = 5
    static let durationVerticalPadding: CGFloat = 2
    /// 封面上时长底的不透明度：浅色封面上也读得清白字，又不整块盖住封面。
    static let durationBackgroundOpacity: Double = 0.55
    /// 时长胶囊离封面右下角的距离。
    static let durationInset: CGFloat = 6

    /// 投稿的列数，与视频网格相同。
    let columns: Int
    let cardWidth: CGFloat
    let coverHeight: CGFloat
    /// 整个附加视图的高度（含上下边距）。
    let height: CGFloat

    init(width: CGFloat, users: [SearchUser]) {
        let geometry = CardGridGeometry.video
        columns = geometry.columnCount(for: width)
        let inner = max(1, width - geometry.contentPadding * 2 - Self.innerPadding * 2)
        let spacing = geometry.horizontalSpacing * CGFloat(columns - 1)
        cardWidth = max(1, floor((inner - spacing) / CGFloat(columns)))
        coverHeight = VideoCardGeometry.coverHeight(forWidth: cardWidth)
        let videoRow =
            Self.sectionSpacing + coverHeight + Self.textSpacing + Self.titleHeight
            + Self.textSpacing + Self.metaHeight
        let blocks = users.map { user in
            Self.innerPadding * 2 + Self.userRowHeight + (user.recentVideos.isEmpty ? 0 : videoRow)
        }
        height =
            Self.topPadding + blocks.reduce(0, +)
            + Self.blockSpacing * CGFloat(max(users.count - 1, 0)) + Self.bottomPadding
    }
}
