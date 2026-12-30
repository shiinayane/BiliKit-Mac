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
                Text(playbackShelf: command)
            }
            .keyboardShortcut("y", modifiers: [.command, .shift])
            .disabled(command == nil)
        }
    }
}

extension Text {
    /// 工具栏和「显示」菜单共用的横排标题，命令不可用时显示功能名。
    init(playbackShelf command: PlaybackShelfCommand?) {
        if let command {
            self.init(verbatim: command.title)
        } else {
            self.init("播放横排")
        }
    }
}
