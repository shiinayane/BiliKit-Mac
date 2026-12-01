import BiliApplication
import BiliBrowseFeature
import Foundation
import SwiftUI

extension SearchFilterSelection {
    /// 工具栏筛选按钮的说明：启用中的筛选按本地化标题列出。
    func summary(locale: Locale) -> String {
        ListFormatter.localizedString(
            byJoining: [
                publication == .all ? nil : publication.localizedTitle(locale: locale),
                duration == .all ? nil : duration.localizedTitle(locale: locale)
            ].compactMap { $0 }
        )
    }
}

/// 搜索页工具栏的排序菜单与筛选按钮（弹窗）：只编辑 `VideoSearchSession` 的筛选选择，并在排序变化或弹窗“应用”时
/// 通知会话；弹窗里的草稿在“应用”前不影响选择。
///
/// 菜单、按钮与弹窗外壳与稍后再看共用（`ToolbarFilterControls`）。
struct SearchToolbarControls: View {
    @Environment(\.locale) private var locale
    @Binding var selection: SearchFilterSelection

    let onSelectOrder: (VideoSearchOrder) -> Void
    let onApplyFilters: (SearchFilterSelection) -> Void

    var body: some View {
        Group {
            ToolbarSortMenu(
                options: VideoSearchOrder.allCases,
                selection: $selection.order,
                title: { $0.localizedTitle(locale: locale) },
                help: AppStrings.localized(
                    "搜索结果排序：\(selection.order.localizedTitle(locale: locale))",
                    locale: locale
                ),
                onSelect: onSelectOrder
            )

            ToolbarFilterButton(
                selection: $selection,
                activeFilterCount: \.activeFilterCount,
                help: filterButtonHelp,
                onApply: onApplyFilters,
                popover: { draft, cancel, apply in
                    SearchFilterPopover(draft: draft, onCancel: cancel, onApply: apply)
                }
            )
        }
    }

    private var filterButtonHelp: String {
        let summary = selection.summary(locale: locale)
        return summary.isEmpty
            ? AppStrings.localized("筛选搜索结果", locale: locale)
            : AppStrings.localized("筛选搜索结果：\(summary)", locale: locale)
    }
}

/// 筛选弹窗：只编辑父视图交来的草稿，“取消”与“应用”交回 `ToolbarFilterButton` 处理。
///
/// 自定义日期范围不合法（`SearchFilterSelection.resolvedFilters()` 抛错）时显示原因并禁用“应用”。
private struct SearchFilterPopover: View {
    @Environment(\.locale) private var locale
    @Binding var draft: SearchFilterSelection
    let onCancel: () -> Void
    let onApply: () -> Void

    var body: some View {
        FilterPopoverChrome(
            title: AppStrings.localized("筛选搜索结果", locale: locale),
            canReset: draft.activeFilterCount > 0,
            canApply: validationMessage == nil,
            onReset: resetDraft,
            onCancel: onCancel,
            onApply: onApply
        ) {
            FilterPickerRow(
                title: AppStrings.localized("发布日期", locale: locale),
                options: VideoPublicationFilter.allCases,
                selection: $draft.publication,
                optionTitle: { $0.localizedTitle(locale: locale) }
            )

            if draft.publication == .custom {
                CustomDateRangeFields(
                    start: $draft.customStart,
                    end: $draft.customEnd,
                    validationMessage: validationMessage
                )
            }

            FilterPickerRow(
                title: AppStrings.localized("视频时长", locale: locale),
                options: VideoDurationFilter.allCases,
                selection: $draft.duration,
                optionTitle: { $0.localizedTitle(locale: locale) }
            )
        }
    }

    private func resetDraft() {
        draft.resetFilters()
    }

    private var validationMessage: String? {
        do {
            _ = try draft.resolvedFilters()
            return nil
        } catch {
            return DateRangeFilterError.localizedMessage(for: error, locale: locale)
        }
    }
}

extension DateRangeFilterError {
    /// 日期筛选无法应用的原因；搜索与稍后再看的筛选弹窗共用这一份文案。
    static func localizedMessage(for error: any Error, locale: Locale = .current) -> String {
        switch error as? DateRangeFilterError {
        case .startAfterEnd:
            AppStrings.localized("开始日期不能晚于结束日期", locale: locale)
        case .futureDate:
            AppStrings.localized("结束日期不能超过今天", locale: locale)
        case .beforeEpoch:
            AppStrings.localized("日期不能早于 1970 年", locale: locale)
        case .emptyRange, .invalidCalendarRange, nil:
            AppStrings.localized("无法使用这个日期范围", locale: locale)
        }
    }
}

extension VideoSearchOrder {
    func localizedTitle(locale: Locale = .current) -> String {
        switch self {
        case .relevance: AppStrings.localized("综合排序", locale: locale)
        case .mostPlayed: AppStrings.localized("最多播放", locale: locale)
        case .newest: AppStrings.localized("最新发布", locale: locale)
        case .mostDanmaku: AppStrings.localized("最多弹幕", locale: locale)
        case .mostFavorited: AppStrings.localized("最多收藏", locale: locale)
        }
    }
}

extension VideoPublicationFilter {
    func localizedTitle(locale: Locale = .current) -> String {
        switch self {
        case .all: AppStrings.localized("全部日期", locale: locale)
        case .today: AppStrings.localized("今天", locale: locale)
        case .lastSevenDays: AppStrings.localized("最近一周", locale: locale)
        case .last180Days: AppStrings.localized("最近半年", locale: locale)
        case .custom: AppStrings.localized("自定义日期", locale: locale)
        }
    }
}

extension VideoDurationFilter {
    /// 时长四档的标题；搜索与稍后再看的筛选弹窗都在 App，这里是这组文案的唯一位置。
    func localizedTitle(locale: Locale = .current) -> String {
        switch self {
        case .all: AppStrings.localized("全部时长", locale: locale)
        case .underTenMinutes: AppStrings.localized("10 分钟以下", locale: locale)
        case .tenToThirtyMinutes: AppStrings.localized("10–30 分钟", locale: locale)
        case .thirtyToSixtyMinutes: AppStrings.localized("30–60 分钟", locale: locale)
        case .overSixtyMinutes: AppStrings.localized("60 分钟以上", locale: locale)
        }
    }
}

/// 搜索页工具栏的「综合／视频／专栏／用户」分段：选中即经 `selectCategory` 换分类（已提交的搜索以同一查询词重新加载）。
///
/// 起始页也显示，先选分类再搜。与观看历史的分段同一形态，排在当前分类的排序与筛选之前。
struct SearchCategoryPicker: View {
    @Environment(\.locale) private var locale
    let session: VideoSearchSession

    var body: some View {
        Picker(
            AppStrings.localized("搜索分类", locale: locale),
            selection: Binding(get: { session.category }, set: session.selectCategory)
        ) {
            ForEach(SearchCategory.allCases) { category in
                Text(category.localizedTitle(locale: locale)).tag(category)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .help(AppStrings.localized("搜索分类", locale: locale))
    }
}

/// 专栏与用户分类的排序（没有筛选）；菜单外壳与视频的排序共用 `ToolbarSortMenu`，选中即经会话生效。
struct SearchCategorySortMenu<Option: SearchSortOption>: View {
    @Environment(\.locale) private var locale
    let options: [Option]
    let selection: Option
    let onSelect: (Option) -> Void

    var body: some View {
        ToolbarSortMenu(
            options: options,
            // 选择只由会话持有：菜单经 `onSelect` 通知会话，不另写一份。
            selection: Binding(get: { selection }, set: { _ in }),
            title: { $0.localizedTitle(locale: locale) },
            help: Option.sortHelp(selection, locale: locale),
            onSelect: onSelect
        )
    }
}

/// 专栏与用户排序菜单的选项：标题与菜单的说明文字。
protocol SearchSortOption: Hashable, Identifiable {
    func localizedTitle(locale: Locale) -> String
    static func sortHelp(_ selection: Self, locale: Locale) -> String
}

extension SearchCategory {
    func localizedTitle(locale: Locale = .current) -> String {
        switch self {
        case .all: AppStrings.localized("综合", locale: locale)
        case .video: AppStrings.localized("视频", locale: locale)
        case .article: AppStrings.localized("专栏", locale: locale)
        case .user: AppStrings.localized("用户", locale: locale)
        }
    }
}

extension ArticleSearchOrder: SearchSortOption {
    func localizedTitle(locale: Locale = .current) -> String {
        switch self {
        case .relevance: AppStrings.localized("综合排序", locale: locale)
        case .newest: AppStrings.localized("最新发布", locale: locale)
        case .mostRead: AppStrings.localized("最多阅读", locale: locale)
        case .mostLiked: AppStrings.localized("最多喜欢", locale: locale)
        case .mostCommented: AppStrings.localized("最多评论", locale: locale)
        }
    }

    static func sortHelp(_ selection: Self, locale: Locale) -> String {
        AppStrings.localized("专栏排序：\(selection.localizedTitle(locale: locale))", locale: locale)
    }
}

extension UserSearchOrder: SearchSortOption {
    func localizedTitle(locale: Locale = .current) -> String {
        switch self {
        case .relevance: AppStrings.localized("默认排序", locale: locale)
        case .mostFans: AppStrings.localized("粉丝最多", locale: locale)
        case .highestLevel: AppStrings.localized("等级最高", locale: locale)
        }
    }

    static func sortHelp(_ selection: Self, locale: Locale) -> String {
        AppStrings.localized("用户排序：\(selection.localizedTitle(locale: locale))", locale: locale)
    }
}
