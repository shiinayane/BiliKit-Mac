import BiliApplication
import BiliModels
import BiliVideoCollectionUI
import Foundation
import Testing

@testable import BiliLibraryFeature
@testable import BiliUI

/// 观看历史卡片的进度、观看时间与观看设备的写法。
///
/// 进度写成“已看/总时长”或“已看完”；观看时间按今天、昨天、同年、跨年分写，年界与日界按日历时区；设备在日期前显示
/// 图标并在读屏末尾读出。列表的已加载与加载更多状态投影到同一份已加载界面。
struct WatchHistoryCardFormattingTests {
    /// 固定的观看时刻 2023-11-14 22:13:20 UTC，与执行日期相隔多年。
    ///
    /// 比较两份展示的读屏文字时，两份各自按构造时的 now 格式化时间；这个时刻在任何 now 下都落在「更早、跨年」
    /// 分支，两份相同。用 `.now` 时两次构造若跨过本地午夜，「今天」与「昨天」不同，比较就会失败。
    private static let fixedViewedAt = Date(timeIntervalSince1970: 1_700_000_000)

    /// 日期前按观看设备显示图标，读屏在最后读出设备；设备未知时都不显示。
    @Test(arguments: [
        (WatchHistoryDevice?.some(.phone), "smartphone" as String?),
        (.pad, "ipad"),
        (.web, "desktopcomputer"),
        (.tv, "tv"),
        (nil, nil)
    ])
    func deviceShowsAnIconBeforeTheDateAndInTheAccessibilityLabel(
        device: WatchHistoryDevice?,
        symbolName: String?
    ) {
        let locale = Locale(identifier: "zh-Hans")
        let item = Self.video("BV1HistoryDevice", viewedAt: Self.fixedViewedAt, device: device)
        let presentation = WatchHistoryCardPresentation(item: item, locale: locale)
        let withoutDevice = WatchHistoryCardPresentation(
            item: Self.video("BV1HistoryDevice", viewedAt: Self.fixedViewedAt, device: nil),
            locale: locale
        )

        #expect(presentation.footerTrailingSymbolName == symbolName)
        if let device {
            let spoken = WatchHistoryCardFormatting.deviceLabel(device, locale: locale)
            #expect(presentation.accessibilityLabel.hasSuffix(spoken))
        } else {
            #expect(presentation.accessibilityLabel == withoutDevice.accessibilityLabel)
        }
    }

    /// 专栏卡片封面角标是「专栏」、可以点开；番剧等是不可用卡片，角标写出原因；读屏都读出类别。
    @Test
    func articlesAndUnavailableEntriesShowTheirKind() {
        let locale = Locale(identifier: "zh-Hans")
        let article = WatchHistoryCardPresentation(
            item: Self.entry(id: "cv54000001", content: .article(cv: 54_000_001)),
            locale: locale
        )
        let bangumi = WatchHistoryCardPresentation(
            item: Self.entry(id: "pgc:1", content: .unavailable(.pgc(label: "番剧"))),
            locale: locale
        )

        let articleBadge = localized("专栏", locale: locale)
        #expect(article.coverTrailingText == articleBadge)
        #expect(article.unavailableReason == nil)
        #expect(article.nativeCard.isActivatable)
        #expect(article.accessibilityLabel.contains(articleBadge))
        // 番剧的角标用接口给的分类原文。
        #expect(bangumi.unavailableReason == "番剧")
        #expect(!bangumi.nativeCard.isActivatable)
        #expect(bangumi.accessibilityLabel.contains("番剧"))
    }

    @Test
    func loadedAndLoadingMoreProjectToTheSameStableSurface() {
        let item = Self.video("BV1HistorySurface", viewedAt: .now, device: nil)
        let continuation = WatchHistoryRequest(
            continuation: WatchHistoryContinuation(rawValue: "opaque")
        )
        let loaded = LibraryVideoListLoadedSurface<WatchHistoryItem, WatchHistoryRequest>(
            state: .loaded(
                items: [item],
                continuation: continuation,
                loadMoreError: nil
            ),
            requiresManualLoadMore: false
        )
        let loadingMore = LibraryVideoListLoadedSurface<WatchHistoryItem, WatchHistoryRequest>(
            state: .loadingMore(items: [item], continuation: continuation),
            requiresManualLoadMore: false
        )
        let retry = LibraryVideoListLoadedSurface<WatchHistoryItem, WatchHistoryRequest>(
            state: .loaded(
                items: [item],
                continuation: continuation,
                loadMoreError: .transportFailure
            ),
            requiresManualLoadMore: false
        )

        #expect(loaded?.items == loadingMore?.items)
        #expect(loaded?.canLoadMore == true)
        #expect(loadingMore?.canLoadMore == true)
        #expect(loaded?.isLoadingMore == false)
        #expect(loadingMore?.isLoadingMore == true)
        #expect(retry?.loadMoreError == .transportFailure)
    }

    @Test(arguments: [
        (progress: 65, duration: 600, expected: "1:05/10:00"),
        (progress: 3_661, duration: 7_322, expected: "1:01:01/2:02:02"),
        (progress: 0, duration: 0, expected: "0:00/0:00"),
        (progress: 600, duration: 600, expected: completedText)
    ])
    func progressShowsElapsedDurationOrCompletedState(
        progress: Int,
        duration: Int,
        expected: String
    ) {
        #expect(
            LibraryCardFormatting.progress(
                progressSeconds: progress,
                durationSeconds: duration
            ) == expected
        )
    }

    /// 今天、昨天的写法来自 `DateFormatter` 的相对日期，它只认设备当前的日期，所以这里以真实的今天为基准、时刻固定；
    /// 时区固定为东京，东京 8:00 在 UTC 仍是前一天，必须按日历时区归入今天。
    @Test(arguments: [
        (dayOffset: 0, hour: 9, minute: 5, expected: "今天 09:05"),
        (dayOffset: 0, hour: 8, minute: 0, expected: "今天 08:00"),
        (dayOffset: -1, hour: 23, minute: 59, expected: "昨天 23:59"),
        (dayOffset: -1, hour: 22, minute: 7, expected: "昨天 22:07")
    ])
    func todayAndYesterdayUseSystemRelativeDays(
        dayOffset: Int,
        hour: Int,
        minute: Int,
        expected: String
    ) throws {
        let today = tokyoCalendar.startOfDay(for: .now)
        let now = try #require(tokyoCalendar.date(byAdding: .hour, value: 23, to: today))
        let viewedAt = try #require(
            tokyoCalendar.date(
                byAdding: DateComponents(day: dayOffset, hour: hour, minute: minute),
                to: today
            )
        )

        #expect(timestamp(viewedAt, now: now) == expected)
    }

    /// 更早的日期带时刻：同年只有月日，跨年带年份；年界按日历时区判定。
    @Test(arguments: [
        (date: (2026, 7, 20, 8, 3), now: (2026, 7, 24, 13), expected: "7月20日 08:03"),
        (date: (2025, 12, 30, 8, 0), now: (2026, 1, 1, 10), expected: "2025年12月30日 08:00"),
        (date: (2026, 1, 1, 9, 0), now: (2026, 12, 31, 20), expected: "1月1日 09:00")
    ])
    func earlierDatesShowMonthDayAndYearAcrossYears(
        date: (Int, Int, Int, Int, Int),
        now: (Int, Int, Int, Int),
        expected: String
    ) throws {
        let viewedAt = try #require(
            tokyoCalendar.date(
                from: DateComponents(
                    year: date.0,
                    month: date.1,
                    day: date.2,
                    hour: date.3,
                    minute: date.4
                )
            )
        )
        let now = try #require(
            tokyoCalendar.date(
                from: DateComponents(year: now.0, month: now.1, day: now.2, hour: now.3)
            )
        )

        #expect(timestamp(viewedAt, now: now) == expected)
    }

    private static func video(
        _ bvid: String,
        viewedAt: Date,
        device: WatchHistoryDevice?
    ) -> WatchHistoryItem {
        WatchHistoryItem(
            id: bvid,
            title: "历史卡片",
            coverURL: nil,
            owner: VideoOwner(id: 7, name: "历史作者"),
            viewedAt: viewedAt,
            device: device,
            content: .video(
                bvid: bvid,
                progressSeconds: 65,
                durationSeconds: 600,
                firstPageCID: nil
            )
        )
    }

    private static func entry(id: String, content: WatchHistoryContent) -> WatchHistoryItem {
        WatchHistoryItem(
            id: id,
            title: "历史条目",
            coverURL: nil,
            owner: VideoOwner(id: 7, name: "作者"),
            viewedAt: fixedViewedAt,
            content: content
        )
    }

    private func timestamp(_ date: Date, now: Date) -> String {
        LibraryCardFormatting.timestamp(
            date,
            now: now,
            calendar: tokyoCalendar,
            locale: Locale(identifier: "zh-Hans")
        )
    }
}

private let tokyoCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .gmt
    return calendar
}()

/// `LibraryCardFormatting.progress` 在这里不传 locale，按当前语言给出“已看完”。
private let completedText = localized("已看完", locale: .current)
