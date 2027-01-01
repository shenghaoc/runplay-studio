import Foundation
import RunPlayCore

/// The sentences of ``PlainWordModelTests`` with their right answers. They
/// were written before the code that reads them. "Today" is 28 December 2026.
nonisolated enum PlainWordSentences {
    static let tags = [WorkoutTag(name: "Lap swim"), WorkoutTag(name: "Sunday"), WorkoutTag(name: "晨跑"), WorkoutTag(name: "最快路線")]

    static let english: [PlainWordSentence] = [
        english("12 km runs under 70 minutes in 2025", .init(date: days(2025, 1, 1, to: 2025, 12, 31), limits: .init(distanceMeters: about(12_000), elapsedSeconds: under(4_200)))),
        english("slowest half marathons", .init(limits: .init(distanceMeters: about(half))), .paceSlowest),
        english("favourite runs since March", .init(favorite: .favoritesOnly, date: since(2026, 3, 1))),
        english("runs without laps last month", .init(date: days(2026, 11, 1, to: 2026, 11, 30))),
        english("TCX files with heart rate from this week", .init(date: thisWeek, source: .tcx, data: heartRate)),
        english("runs longer than 2 hours and 15 minutes", .init(limits: .init(elapsedSeconds: over(8_100)))),
        english("runs over 8 miles in the last 45 days", .init(date: last(.day, 45), limits: .init(distanceMeters: over(12_874.752)))),
        english("newest runs near Fort Canning", .init(), .dateNewest, text: "Fort Canning"),
        english("runs tagged Lap swim under 30 minutes", .init(tags: tagged(0), limits: .init(elapsedSeconds: under(1_800)))),
        english("runs between 4:30 and 5:00 per km", .init(limits: .init(activePaceSecondsPerKilometer: .init(minimum: 270, maximum: 300)))),
        english("runs from 10 February to 20 April 2025", .init(date: days(2025, 2, 10, to: 2025, 4, 20))),
        english("marathons with laps and heart rate", .init(data: .init(requiresHeartRate: true, requiresRecordedLaps: true), limits: .init(distanceMeters: about(marathon)))),
        english("runs slower than 10 minutes per mile yesterday", .init(date: days(2026, 12, 27, to: 2026, 12, 27), limits: .init(activePaceSecondsPerKilometer: over(600 / 1.609344)))),
        english("shortest favourite runs this year", .init(favorite: .favoritesOnly, date: .currentCalendarYear), .distanceShortest),
        english("JSON runs before July 2024", .init(date: days(1970, 1, 1, to: 2024, 6, 30), source: .json)),
        english("Sunday runs over 18 km", .init(tags: tagged(1), limits: .init(distanceMeters: over(18_000)))),
        english("runs with Priya in August last year", .init(date: days(2025, 8, 1, to: 2025, 8, 31)), text: "Priya"),
        english("3 km runs faster than 4 minutes per km", .init(limits: .init(distanceMeters: about(3_000), activePaceSecondsPerKilometer: under(240)))),
        english("all my longest runs with heart rate since 2024", .init(date: since(2024, 1, 1), data: heartRate), .distanceLongest),
        english("runs in the past 6 months under 6 km", .init(date: last(.month, 6), limits: .init(distanceMeters: under(6_000)))),
    ]

    static let chinese: [PlainWordSentence] = [
        simplified("今年2月到8月的收藏", .init(favorite: .favoritesOnly, date: days(2026, 2, 1, to: 2026, 8, 31))),
        simplified("没有心率的跑步，超过12公里", .init(limits: .init(distanceMeters: over(12_000)))),
        simplified("２０２５年９月的跑步", .init(date: days(2025, 9, 1, to: 2025, 9, 30))),
        simplified("上个月最慢的5公里", .init(date: days(2026, 11, 1, to: 2026, 11, 30), limits: .init(distanceMeters: about(5_000))), .paceSlowest),
        simplified("配速在5分到5分30秒之间的跑步", .init(limits: .init(activePaceSecondsPerKilometer: .init(minimum: 300, maximum: 330)))),
        simplified("最近45天有心率的FIT跑步", .init(date: last(.day, 45), source: .fit, data: heartRate)),
        simplified("带晨跑标签的跑步，不到50分钟", .init(tags: tagged(2), limits: .init(elapsedSeconds: under(3_000)))),
        simplified("去年10月以来的半马", .init(date: since(2025, 10, 1), limits: .init(distanceMeters: about(half)))),
        simplified("奥林匹克公园附近超过一个半小时的跑步", .init(limits: .init(elapsedSeconds: over(5_400))), text: "奥林匹克公园"),
        simplified("本周的收藏，有分圈", .init(favorite: .favoritesOnly, date: thisWeek, data: laps)),
        traditional("去年2月到8月最遠的跑步", .init(date: days(2025, 2, 1, to: 2025, 8, 31)), .distanceLongest),
        traditional("標籤為最快路線的跑步", .init(tags: tagged(3))),
        traditional("昨天有圈數的TCX跑步", .init(date: days(2026, 12, 27, to: 2026, 12, 27), source: .tcx, data: laps)),
        traditional("沒有圈數的10公里以上跑步", .init(limits: .init(distanceMeters: over(10_000)))),
        traditional("收藏的全馬，用時不到四小時", .init(favorite: .favoritesOnly, limits: .init(distanceMeters: about(marathon), elapsedSeconds: under(14_400)))),
        traditional("今年8月的跑步", .init(date: days(2026, 8, 1, to: 2026, 8, 31))),
        traditional("上週在淡水河邊的跑步", .init(date: days(2026, 12, 21, to: 2026, 12, 27)), text: "淡水河邊"),
        traditional("配速慢於7分15秒的5到10公里跑步", .init(limits: .init(distanceMeters: .init(minimum: 5_000, maximum: 10_000), activePaceSecondsPerKilometer: over(435)))),
        traditional("2023年以來最快的半程馬拉松", .init(date: since(2023, 1, 1), limits: .init(distanceMeters: about(half))), .paceFastest),
        traditional("過去兩個月的GPX跑步，至少40分鐘", .init(date: last(.month, 2), source: .gpx, limits: .init(elapsedSeconds: over(2_400)))),
    ]

    static let shownExamples: [PlainWordSentence] = [
        english("10 km runs under 50 minutes this year", tenKilometres),
        english("runs over 15 km since March", sinceMarch),
        english("fastest 5 km runs near Marina Bay", fiveKilometres, .paceFastest, text: "Marina Bay"),
        simplified("今年10公里50分钟以内的跑步", tenKilometres),
        simplified("3月以来超过15公里的跑步", sinceMarch),
        simplified("滨海湾附近最快的5公里", fiveKilometres, .paceFastest, text: "滨海湾"),
        traditional("今年10公里50分鐘以內的跑步", tenKilometres),
        traditional("3月以來超過15公里的跑步", sinceMarch),
        traditional("淡水附近最快的5公里", fiveKilometres, .paceFastest, text: "淡水"),
    ]

    private static let tenKilometres = WorkoutLibraryFilter(
        date: .currentCalendarYear, limits: .init(distanceMeters: about(10_000), elapsedSeconds: under(3_000))
    )
    private static let sinceMarch = WorkoutLibraryFilter(date: since(2026, 3, 1), limits: .init(distanceMeters: over(15_000)))
    private static let fiveKilometres = WorkoutLibraryFilter(limits: .init(distanceMeters: about(5_000)))

    // MARK: - Short forms

    private static func english(
        _ input: String, _ filter: WorkoutLibraryFilter, _ sort: WorkoutLibrarySort? = nil, text: String = ""
    ) -> PlainWordSentence {
        PlainWordSentence(input: input, locale: "en_GB", expected: .init(text: text, filter: filter, sort: sort))
    }

    private static func simplified(
        _ input: String, _ filter: WorkoutLibraryFilter, _ sort: WorkoutLibrarySort? = nil, text: String = ""
    ) -> PlainWordSentence {
        PlainWordSentence(input: input, locale: "zh_Hans_CN", expected: .init(text: text, filter: filter, sort: sort))
    }

    private static func traditional(
        _ input: String, _ filter: WorkoutLibraryFilter, _ sort: WorkoutLibrarySort? = nil, text: String = ""
    ) -> PlainWordSentence {
        PlainWordSentence(input: input, locale: "zh_Hant_TW", expected: .init(text: text, filter: filter, sort: sort))
    }

    private static let half = 21_097.5
    private static let marathon = 42_195.0
    private static let heartRate = WorkoutLibraryDataFilters(requiresHeartRate: true)
    private static let laps = WorkoutLibraryDataFilters(requiresRecordedLaps: true)

    private static func about(_ value: Double) -> WorkoutLibraryLimit { .init(minimum: value * 0.95, maximum: value * 1.05) }
    private static func over(_ value: Double) -> WorkoutLibraryLimit { .init(minimum: value) }
    private static func under(_ value: Double) -> WorkoutLibraryLimit { .init(maximum: value) }
    private static func tagged(_ index: Int) -> WorkoutLibraryTagFilter { .selected(tagIDs: [tags[index].id], match: .any) }

    private static func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        PlainWordSearchTests.utc.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private static func days(
        _ year: Int, _ month: Int, _ first: Int, to endYear: Int, _ endMonth: Int, _ last: Int
    ) -> WorkoutLibraryDateFilter {
        .custom(start: day(year, month, first), end: day(endYear, endMonth, last).addingTimeInterval(86_399))
    }

    private static func since(_ year: Int, _ month: Int, _ first: Int) -> WorkoutLibraryDateFilter {
        .custom(start: day(year, month, first), end: nil)
    }

    private static func last(_ unit: Calendar.Component, _ count: Int) -> WorkoutLibraryDateFilter {
        let now = PlainWordSearchTests.now
        return .custom(start: PlainWordSearchTests.utc.date(byAdding: unit, value: -count, to: now)!, end: now)
    }

    /// Monday 28 December to Sunday 3 January.
    private static let thisWeek = days(2026, 12, 28, to: 2027, 1, 3)
}
