import AppKit
import BiliUI
import SwiftUI
import Testing

@testable import BiliVideoCollectionUI

/// 视频卡片的 UP 主入口：MID 有效、名字是页脚开头时，菜单里有「查看空间」，点头像或页脚名字执行它、不选中也不播放卡片；
/// 菜单没有这一项时头像与名字照常算卡片的一部分。
struct NativeVideoCardOwnerSpaceTests {
    /// 「查看空间」排在菜单最前、单独一组，打开时交出 MID 与名字；MID 无效、名字不是页脚开头或没有注入打开动作时没有这一项。
    @Test @MainActor
    func viewSpaceLeadsTheMenuOnlyForAValidOwner() throws {
        var opened: [OpenedSpace] = []
        let open = OpenUploaderSpaceAction { opened.append(OpenedSpace(mid: $0, name: $1)) }
        let card = Self.card(owner: NativeVideoCardOwner(memberID: 42, name: "UP主甲"))
        let menu = try #require(Self.menu(for: card, open: open))

        #expect(menu.sections.first?.map(\.title) == [VideoCardMenuText.viewSpace])
        menu.items[0].action()
        #expect(opened == [OpenedSpace(mid: 42, name: "UP主甲")])

        let invalidOwners = [
            NativeVideoCardOwner(memberID: 0, name: "UP主甲"),
            NativeVideoCardOwner(memberID: 42, name: "别人")
        ]
        for owner in invalidOwners {
            let menu = try #require(Self.menu(for: Self.card(owner: owner), open: open))
            #expect(!menu.items.map(\.title).contains(VideoCardMenuText.viewSpace))
        }
        let withoutAction = try #require(Self.menu(for: card, open: nil))
        #expect(!withoutAction.items.map(\.title).contains(VideoCardMenuText.viewSpace))
    }

    /// 卡片上被点的位置。
    enum Area: String, CaseIterable {
        case avatar
        case name
    }

    /// 网格里点头像或页脚名字执行菜单里的「查看空间」，不选中卡片、不回调播放；菜单没有这一项时这两处不接管点按。
    @Test(.timeLimit(.minutes(1)), arguments: Area.allCases, [true, false]) @MainActor
    func ownerAreasOpenTheSpaceThroughTheCardMenu(area: Area, menuOffersSpace: Bool) async throws {
        var opened: [OpenedSpace] = []
        var selections: [String] = []
        let open = OpenUploaderSpaceAction { opened.append(OpenedSpace(mid: $0, name: $1)) }
        let grid = try await GridHarness(
            cards: [Self.card(owner: NativeVideoCardOwner(memberID: 42, name: "UP主甲"))],
            scrollerStyle: .overlay,
            onSelect: { selections.append($0) },
            cardMenu: { Self.menu(for: $0, open: menuOffersSpace ? open : nil) }
        )
        let card = try grid.cardView("BV1Owner")
        let point = Self.point(of: area, in: card)
        let hit = try #require(card.hitTest(card.convert(point, to: card.superview)))
        let pressable = try #require(
            (hit as? NativeCardPressableView) ?? (hit.superview as? NativeCardPressableView)
        )

        guard menuOffersSpace else {
            // 不接管时按下沿响应链落到集合视图，按卡片本身处理（选中并打开播放）。
            #expect(!pressable.isPressEnabled)
            return
        }
        hit.mouseDown(with: try Self.event(.leftMouseDown, at: point, in: card))
        hit.mouseUp(with: try Self.event(.leftMouseUp, at: point, in: card))

        #expect(opened == [OpenedSpace(mid: 42, name: "UP主甲")])
        #expect(selections.isEmpty)
        #expect(grid.collectionView.selectionIndexPaths.isEmpty)
    }

    /// 名字区域只盖住名字：标题与页脚里名字之后的日期仍落在卡片本身（选中并打开播放），不被 UP 主入口接管。
    @Test(.timeLimit(.minutes(1))) @MainActor
    func titleAndTheRestOfTheFooterStayWithTheCard() async throws {
        let open = OpenUploaderSpaceAction { _, _ in }
        let grid = try await GridHarness(
            cards: [Self.card(owner: NativeVideoCardOwner(memberID: 42, name: "UP主甲"))],
            scrollerStyle: .overlay,
            cardMenu: { Self.menu(for: $0, open: open) }
        )
        let card = try grid.cardView("BV1Owner")
        let coverHeight = VideoCardGeometry.coverHeight(forWidth: card.bounds.width)
        let textX = VideoCardGeometry.textLeadingInset(showsAvatar: true)
        let nameAndSeparator = NativeVideoCardTextLayout.singleLineWidth(
            "UP主甲 · ",
            font: NSFont.preferredFont(forTextStyle: .body)
        )
        let points = [
            NSPoint(
                x: textX + 4,
                y: coverHeight + VideoCardGeometry.textTopSpacing + VideoCardGeometry.titleHeight
                    / 2
            ),
            NSPoint(
                x: textX + nameAndSeparator + 4,
                y: coverHeight + VideoCardGeometry.footerTopOffset
                    + VideoCardGeometry.footerHeight / 2
            )
        ]

        for point in points {
            let hit = try #require(card.hitTest(card.convert(point, to: card.superview)))
            #expect(hit === card)
        }
    }

    struct OpenedSpace: Equatable {
        let mid: Int64
        let name: String
    }

    private static func card(owner: NativeVideoCardOwner) -> NativeVideoCardPresentation {
        NativeVideoCardPresentation(
            id: "BV1Owner",
            title: "有 UP 主的卡片",
            coverURL: nil,
            avatarURL: nil,
            showsAvatar: true,
            footerLeadingText: "UP主甲 · 3天前",
            accessibilityLabel: "有 UP 主的卡片",
            owner: owner
        )
    }

    @MainActor
    private static func menu(
        for card: NativeVideoCardPresentation,
        open: OpenUploaderSpaceAction?
    ) -> NativeVideoCardMenu? {
        NativeVideoCardMenu.video(
            videoID: card.id,
            isActivatable: card.isActivatable,
            webPageURL: URL(string: "https://www.bilibili.com/video/\(card.id)"),
            openURL: OpenURLAction { _ in .handled },
            writing: nil,
            watchLater: .add,
            ownerSpace: NativeVideoCardMenu.Item.ownerSpace(for: card, open: open)
        )
    }

    /// 卡片坐标（翻转）里头像中心，或页脚首段开头第一个字上。
    @MainActor
    private static func point(of area: Area, in card: NSView) -> NSPoint {
        let coverHeight = VideoCardGeometry.coverHeight(forWidth: card.bounds.width)
        switch area {
        case .avatar:
            let size = VideoCardGeometry.avatarSize
            return NSPoint(
                x: size / 2,
                y: coverHeight + VideoCardGeometry.textTopSpacing + size / 2
            )
        case .name:
            return NSPoint(
                x: VideoCardGeometry.textLeadingInset(showsAvatar: true) + 4,
                y: coverHeight + VideoCardGeometry.footerTopOffset
                    + VideoCardGeometry.footerHeight / 2
            )
        }
    }

    @MainActor
    private static func event(
        _ type: NSEvent.EventType,
        at point: NSPoint,
        in view: NSView
    ) throws -> NSEvent {
        let location = view.convert(point, to: nil)
        let windowNumber = try #require(view.window).windowNumber
        return try #require(
            NSEvent.mouseEvent(
                with: type,
                location: location,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
    }
}
