import SwiftUI

extension FocusedValues {
    /// 前面那个窗口此刻是否显示专栏阅读栏；由 `AppShellView` 经 `focusedSceneValue` 交出（理由同 `AppNavigationMenuTarget`）。
    @Entry var showsArticleReader: Bool?
}

/// 「显示」菜单里的放大（⌘+）、缩小（⌘−）与实际大小（⌘0）：改专栏阅读栏的正文字号，所有窗口的阅读栏一起变。
///
/// 只在前面那个窗口显示阅读栏时可用；字号到达范围两端时对应的项灰着。
struct ArticleReaderCommands: Commands {
    let fontSize: ArticleReaderFontSizeStore
    @FocusedValue(\.showsArticleReader) private var showsArticleReader

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Section {
                Button("放大") { fontSize.increase() }
                    .keyboardShortcut("+", modifiers: .command)
                    .disabled(!isAvailable || !fontSize.canIncrease)
                Button("缩小") { fontSize.decrease() }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(!isAvailable || !fontSize.canDecrease)
                Button("实际大小") { fontSize.reset() }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(!isAvailable || fontSize.isDefault)
            }
        }
    }

    private var isAvailable: Bool {
        showsArticleReader ?? false
    }
}
