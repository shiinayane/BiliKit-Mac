import BiliModels
import BiliUI
import CoreGraphics

/// 动态图片区的排版，是卡片测高与图片格子位置的唯一来源：一张图按小图规则，多张图排成九宫格。
///
/// 单张：按原比例放进 `singlePictureBox` 见方的框，不放大；高宽比超过 `longPictureRatio` 的长图按这个比例裁出顶部、
/// 标「长图」；比可用宽度还宽时随宽度缩小。多张：2 张与 4 张两列、其余三列，格子见方、边长不超过 `gridTileMaximum`，
/// 长图同样标角标。不知道像素尺寸的图按正方形。
struct DynamicPictureLayout: Equatable {
    struct Tile: Equatable {
        let frame: CGRect
        /// 长图：格子只显示顶部，带「长图」角标。
        let isLongPicture: Bool
    }

    let tiles: [Tile]
    let size: CGSize

    static func make(pictures: [CommentImage], availableWidth: CGFloat) -> Self {
        make(pixelSizes: pictures.map(\.pixelSize), availableWidth: availableWidth)
    }

    static func make(pixelSizes: [CGSize?], availableWidth: CGFloat) -> Self {
        let width = floor(max(0, availableWidth))
        guard !pixelSizes.isEmpty, width >= 1 else { return Self(tiles: [], size: .zero) }
        if pixelSizes.count == 1 {
            let tile = singleTile(pixelSize: pixelSizes[0], availableWidth: width)
            return Self(tiles: [tile], size: tile.frame.size)
        }
        typealias Geometry = DynamicCardGeometry
        let columns = columnCount(forPictureCount: pixelSizes.count)
        let gaps = Geometry.pictureGap * CGFloat(columns - 1)
        let side = max(1, min(Geometry.gridTileMaximum, floor((width - gaps) / CGFloat(columns))))
        let tiles = pixelSizes.enumerated().map { index, pixelSize in
            Tile(
                frame: CGRect(
                    x: CGFloat(index % columns) * (side + Geometry.pictureGap),
                    y: CGFloat(index / columns) * (side + Geometry.pictureGap),
                    width: side,
                    height: side
                ),
                isLongPicture: isLong(pixelSize)
            )
        }
        let rows = (pixelSizes.count + columns - 1) / columns
        let usedColumns = min(columns, pixelSizes.count)
        return Self(
            tiles: tiles,
            size: CGSize(
                width: CGFloat(usedColumns) * side + Geometry.pictureGap * CGFloat(usedColumns - 1),
                height: CGFloat(rows) * side + Geometry.pictureGap * CGFloat(rows - 1)
            )
        )
    }

    /// 九宫格的列数：2 张与 4 张排成两列（成正方形的块），其余三列。
    static func columnCount(forPictureCount count: Int) -> Int {
        count == 2 || count == 4 ? 2 : 3
    }

    /// 单张图在 `availableWidth` 下的格子：放进 `singlePictureBox` 见方的框，长图按 `longPictureRatio` 截高。
    private static func singleTile(pixelSize: CGSize?, availableWidth: CGFloat) -> Tile {
        typealias Geometry = DynamicCardGeometry
        let ratio = pixelSize.map { $0.height / $0.width } ?? 1
        let clamped = min(ratio, Geometry.longPictureRatio)
        var size =
            clamped >= 1
            ? CGSize(width: Geometry.singlePictureBox / clamped, height: Geometry.singlePictureBox)
            : CGSize(width: Geometry.singlePictureBox, height: Geometry.singlePictureBox * clamped)
        if size.width > availableWidth {
            size = CGSize(width: availableWidth, height: availableWidth * clamped)
        }
        return Tile(
            frame: CGRect(
                x: 0,
                y: 0,
                width: max(1, floor(size.width)),
                height: max(1, floor(size.height))
            ),
            isLongPicture: isLong(pixelSize)
        )
    }

    private static func isLong(_ pixelSize: CGSize?) -> Bool {
        guard let pixelSize else { return false }
        return pixelSize.height / pixelSize.width > DynamicCardGeometry.longPictureRatio
    }
}

/// 格子里显示原图的哪一块，以及向图床请求多大的缩小图；与 `DynamicPictureLayout` 同一套比例规则。
enum DynamicPictureCrop {
    /// 在原图像素坐标（左上为原点）里，铺满 `tileSize` 格子要显示的区域：比例与格子相同，长图取顶部，其余居中。
    static func visibleRect(imagePixelSize: CGSize, tileSize: CGSize, isLongPicture: Bool) -> CGRect
    {
        guard imagePixelSize.width > 0, imagePixelSize.height > 0,
            tileSize.width > 0, tileSize.height > 0
        else { return CGRect(origin: .zero, size: imagePixelSize) }
        let tileRatio = tileSize.height / tileSize.width
        let imageRatio = imagePixelSize.height / imagePixelSize.width
        if imageRatio > tileRatio {
            let height = (imagePixelSize.width * tileRatio).rounded(.down)
            let y = isLongPicture ? 0 : ((imagePixelSize.height - height) / 2).rounded(.down)
            return CGRect(x: 0, y: y, width: imagePixelSize.width, height: max(1, height))
        }
        let width = (imagePixelSize.height / tileRatio).rounded(.down)
        let x = ((imagePixelSize.width - width) / 2).rounded(.down)
        return CGRect(x: x, y: 0, width: max(1, width), height: imagePixelSize.height)
    }

    /// 向图床请求的缩小图框：让缩小后的图在最大格子尺寸下仍铺满格子的短边（图床按比例缩进框内、不放大）。
    ///
    /// 按格子能达到的最大尺寸算（单张是放进方框后的尺寸，多张是 `gridTileMaximum`），卡片变窄、格子变小时不重新请求；
    /// 再乘显示倍数（`BiliImageThumbnail.displayPixelScale`）。不知道像素尺寸时按正方形。图片管线另有解码上限，极长的长图
    /// 缩到上限后格子宽度可能不足，会略微放大。
    static func requestBox(pixelSize: CGSize?, pictureCount: Int) -> CommentAssetPixelBox {
        let maximumTile =
            DynamicPictureLayout.make(
                pixelSizes: Array(repeating: pixelSize, count: max(1, pictureCount)),
                availableWidth: .greatestFiniteMagnitude
            ).tiles.first?.frame.size ?? .zero
        let scale = BiliImageThumbnail.displayPixelScale
        guard let pixelSize, pixelSize.width > 0, pixelSize.height > 0 else {
            let side = Int(ceil(max(maximumTile.width, maximumTile.height) * scale))
            return CommentAssetPixelBox(width: side, height: side)
        }
        let cover = min(
            1,
            max(
                maximumTile.width * scale / pixelSize.width,
                maximumTile.height * scale / pixelSize.height
            )
        )
        return CommentAssetPixelBox(
            width: max(1, Int(ceil(pixelSize.width * cover))),
            height: max(1, Int(ceil(pixelSize.height * cover)))
        )
    }
}

extension CommentImage {
    /// 接口给的像素尺寸；宽或高缺失时为 nil。
    var pixelSize: CGSize? {
        guard let pixelWidth, let pixelHeight else { return nil }
        return CGSize(width: pixelWidth, height: pixelHeight)
    }
}
