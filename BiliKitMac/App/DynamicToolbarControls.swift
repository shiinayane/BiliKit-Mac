import BiliLibraryFeature
import BiliModels
import Foundation
import SwiftUI

/// 动态工具栏的「全部／视频／专栏」分段控件：选中即经 `selectFilter` 换列表种类（会话从空列表重新加载）。
///
/// 由动态页面放进自己 `.toolbar` 的 primaryAction 组、排在刷新之前，只在已登录时出现（`LibrarySourceShell`）。
struct DynamicToolbarControls: View {
    @Environment(\.locale) private var locale
    let session: DynamicFeedSession

    var body: some View {
        Picker(
            AppStrings.localized("动态范围", locale: locale),
            selection: Binding(get: { session.filter }, set: session.selectFilter)
        ) {
            ForEach(DynamicFeedFilter.allCases) { filter in
                Text(filter.localizedTitle(locale: locale)).tag(filter)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .help(AppStrings.localized("动态范围", locale: locale))
    }
}

extension DynamicFeedFilter {
    func localizedTitle(locale: Locale = .current) -> String {
        switch self {
        case .all: AppStrings.localized("全部", locale: locale)
        case .video: AppStrings.localized("视频", locale: locale)
        case .article: AppStrings.localized("专栏", locale: locale)
        }
    }
}
