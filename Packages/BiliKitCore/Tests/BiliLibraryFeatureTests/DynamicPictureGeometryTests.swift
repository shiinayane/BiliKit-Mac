import BiliModels
import CoreGraphics
import Testing

@testable import BiliLibraryFeature

/// 动态图片的排版规则：单张按原比例放进 280×280 的框、不放大，太长的图按 1:2.6 截高并标「长图」、显示顶部；多张时 2 张与
/// 4 张两列、其余三列，格子见方、不超过 200；向图床请求的缩小图在最大格子尺寸下仍铺满格子。
@Suite
struct DynamicPictureGeometryTests {
    @Test(arguments: [
        (CGSize(width: 1_200, height: 800), CGSize(width: 280, height: 186), false),
        (CGSize(width: 800, height: 1_200), CGSize(width: 186, height: 280), false),
        (CGSize(width: 100, height: 100), CGSize(width: 280, height: 280), false),
        (CGSize(width: 600, height: 6_000), CGSize(width: 107, height: 280), true)
    ])
    func singlePictureFitsTheBoxKeepingItsAspect(
        pixelSize: CGSize,
        expected: CGSize,
        isLong: Bool
    ) {
        let layout = DynamicPictureLayout.make(pixelSizes: [pixelSize], availableWidth: 608)

        #expect(layout.tiles.map(\.frame.size) == [expected])
        #expect(layout.tiles.map(\.isLongPicture) == [isLong])
        #expect(layout.size == expected)
    }

    @Test
    func singlePictureShrinksWithANarrowCard() {
        let layout = DynamicPictureLayout.make(
            pixelSizes: [CGSize(width: 1_000, height: 500)],
            availableWidth: 200
        )

        #expect(layout.tiles.first?.frame.size == CGSize(width: 200, height: 100))
    }

    @Test(arguments: [(2, 2), (3, 3), (4, 2), (5, 3), (6, 3), (9, 3)])
    func gridUsesTwoColumnsForTwoOrFourPicturesAndThreeOtherwise(count: Int, columns: Int) {
        let layout = DynamicPictureLayout.make(
            pixelSizes: Array(repeating: CGSize(width: 800, height: 600), count: count),
            availableWidth: 608
        )
        let distinctX = Set(layout.tiles.map(\.frame.minX))

        #expect(DynamicPictureLayout.columnCount(forPictureCount: count) == columns)
        #expect(distinctX.count == columns)
        #expect(layout.tiles.allSatisfy { $0.frame.width == 200 && $0.frame.height == 200 })
    }

    @Test
    func gridTilesShrinkToFitANarrowCardAndMarkLongPictures() {
        let layout = DynamicPictureLayout.make(
            pixelSizes: [CGSize(width: 500, height: 500), CGSize(width: 300, height: 3_000), nil],
            availableWidth: 300
        )

        #expect(layout.tiles.allSatisfy { $0.frame.width == $0.frame.height })
        #expect(layout.tiles.allSatisfy { $0.frame.width <= (300 - 8) / 3 })
        #expect(layout.tiles.map(\.isLongPicture) == [false, true, false])
        #expect(layout.size.width <= 300)
    }

    @Test
    func longPicturesShowTheirTopAndOthersTheirCenter() {
        let tile = CGSize(width: 100, height: 100)
        let long = DynamicPictureCrop.visibleRect(
            imagePixelSize: CGSize(width: 200, height: 2_000),
            tileSize: tile,
            isLongPicture: true
        )
        let wide = DynamicPictureCrop.visibleRect(
            imagePixelSize: CGSize(width: 400, height: 200),
            tileSize: tile,
            isLongPicture: false
        )

        #expect(long == CGRect(x: 0, y: 0, width: 200, height: 200))
        #expect(wide == CGRect(x: 100, y: 0, width: 200, height: 200))
    }

    @Test
    func requestedThumbnailCoversTheLargestTile() {
        let portrait = DynamicPictureCrop.requestBox(
            pixelSize: CGSize(width: 1_000, height: 2_000),
            pictureCount: 3
        )

        // 多张时格子最大 200pt，两倍像素铺满 400px 的短边。
        #expect(portrait.width == 400)
        #expect(portrait.height == 800)
    }
}
