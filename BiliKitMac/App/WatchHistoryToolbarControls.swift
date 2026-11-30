import BiliLibraryFeature
import BiliModels
import Foundation
import SwiftUI

/// 观看历史工具栏的「全部／视频／专栏」分段控件：选中即经 `selectFilter` 换分类（会话从空列表重新加载）。
///
/// 由观看历史页面放进自己 `.toolbar` 的 primaryAction 组、排在刷新之前，只在已登录时出现（`LibrarySourceShell`）。
struct WatchHistoryToolbarControls: View {
    @Environment(\.locale) private var locale
    let session: WatchHistorySession

    var body: some View {
        Picker(
            AppStrings.localized("观看历史分类", locale: locale),
            selection: Binding(get: { session.filter }, set: session.selectFilter)
        ) {
            ForEach(WatchHistoryFilter.allCases, id: \.self) { filter in
                Text(Self.title(filter, locale: locale)).tag(filter)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .help(AppStrings.localized("观看历史分类", locale: locale))
    }

    private static func title(_ filter: WatchHistoryFilter, locale: Locale) -> String {
        switch filter {
        case .all: AppStrings.localized("全部", locale: locale)
        case .video: AppStrings.localized("视频", locale: locale)
        case .article: AppStrings.localized("专栏", locale: locale)
        }
    }
}
