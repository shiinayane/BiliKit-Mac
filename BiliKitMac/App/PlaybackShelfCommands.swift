import BiliVideoDetailFeature
import SwiftUI

/// 「显示」菜单的播放横排开关；由前台窗口的播放详情提供文字与动作。
struct PlaybackShelfCommands: Commands {
    @FocusedValue(\.playbackShelfCommand) private var command

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button {
                command?.perform()
            } label: {
                if let command {
                    Text(verbatim: command.title)
                } else {
                    Text("播放横排")
                }
            }
            .keyboardShortcut("y", modifiers: [.command, .shift])
            .disabled(command == nil)
        }
    }
}
