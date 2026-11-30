import BiliModels
import BiliUI
import BiliVideoCollectionUI
import SwiftUI

/// 综合第一页置顶的用户：视频网格顶部附加视图里每人一块带边框的区域，上面一行是这个人（点开压一层空间页），下面是接口随带的
/// 几个投稿（点开播放）。
///
/// 投稿按下面视频网格的列数排（`CardGridGeometry.video`），接口给的不够时右边留空，不另外请求。区域高度随宽度变：网格顶部
/// 附加视图的高度要预先给出，所以排法与高度都由 `SearchTopUsersLayout` 按同一宽度算出，`body` 只照它排。宽度取搜索结果区的
/// SwiftUI 宽度，系统设置为始终显示滚动条时比集合视图宽一条滚动条，列数在临界宽度附近可能与网格差一列，区域内部仍一致。
struct SearchTopUsersAccessory: View {
    @Environment(\.locale) private var locale
    let users: [SearchUser]
    let layout: SearchTopUsersLayout
    let imageLoader: any NativeVideoImageLoading
    let onOpenUser: (VideoOwner) -> Void
    let onSelectVideo: (String) -> Void

    var body: some View {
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
        .frame(height: layout.height, alignment: .top)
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
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.55), in: Capsule())
                            .padding(6)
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
