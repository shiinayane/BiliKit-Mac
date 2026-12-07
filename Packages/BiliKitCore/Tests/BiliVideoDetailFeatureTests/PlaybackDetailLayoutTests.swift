import AppKit
import SwiftUI
import Testing

@testable import BiliVideoDetailFeature

/// 宽而矮的播放窗口收起横排后，播放器上下仍有相同的留白。
@MainActor
struct PlaybackDetailLayoutTests {
    @Test
    func collapsedShelfKeepsPlayerCenteredVertically() throws {
        let player = NSView()
        let content = PlaybackDetailLayout(isShelfExpanded: false) {
            LayoutTestPlayer(view: player)
        } related: {
            EmptyView()
        }
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(x: 0, y: 0, width: 1_000, height: 300)
        host.layoutSubtreeIfNeeded()

        try #require(player.isDescendant(of: host))
        let frame = player.convert(player.bounds, to: host)
        #expect(frame.height > 0)
        #expect(abs(frame.midY - host.bounds.midY) <= 1)
    }
}

/// 把测试持有的原生画面交给布局，让测试读取画面的实际位置。
private struct LayoutTestPlayer: NSViewRepresentable {
    let view: NSView

    func makeNSView(context: Context) -> NSView { view }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
