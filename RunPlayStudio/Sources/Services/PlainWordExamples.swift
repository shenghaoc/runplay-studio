import FoundationModels

/// The phrase of each topic, copied from the sentence. Empty when not said.
@Generable
nonisolated struct PlainWordPhrases: Equatable, Sendable {
    @Guide(description: "The date or period.")
    var when: String
    @Guide(description: "The distance.")
    var distance: String
    @Guide(description: "The hours or minutes that the whole run took, such as under 25 minutes.")
    var duration: String
    @Guide(description: "The pace, with words such as pace, per km or per mile.")
    var pace: String
    @Guide(description: "The name of a place, person or event.")
    var name: String
}

/// Worked examples for each question that ``PlainWordReader`` asks. The model
/// copies their form, so a Chinese sentence gets Chinese examples.
nonisolated struct PlainWordExamples {
    typealias Example<Reading> = (sentence: String, reading: Reading)

    var phrases: [Example<PlainWordPhrases>]
    var distance: [Example<PlainWordReading.Distance>]
    var duration: [Example<PlainWordReading.Duration>]
    var pace: [Example<PlainWordReading.Pace>]
    var when: [Example<PlainWordReading.When>]

    static let english = PlainWordExamples(
        phrases: [
            ("my long runs", said()),
            ("3k runs with  in 40 to 55 minutes, last 14 days", said(when: "last 14 days", distance: "3k", duration: "40 to 55 minutes")),
            ("slower than 7:05/km around Hyde Park since August 2022", said(when: "since August 2022", pace: "slower than 7:05/km", name: "Hyde Park")),
            ("marathons with  in 2019", said(when: "2019", distance: "marathons")),
            ("runs over 18 miles tagged dawn", said(distance: "over 18 miles", name: "dawn")),
            ("4 km runs", said(distance: "4 km")),
            ("8k runs under 55 minutes", said(distance: "8k", duration: "under 55 minutes")),
            ("runs between 14 and 17 km before March 2018", said(when: "before March 2018", distance: "between 14 and 17 km")),
            ("runs under 2 hours with Tom", said(duration: "under 2 hours", name: "Tom")),
            ("hill runs from 2 April to 5 July", said(when: "from 2 April to 5 July", name: "hill")),
        ],
        distance: [
            ("3k", length(.exactly, 3)),
            ("18 mile", length(.exactly, 18, 0, .miles)),
            ("4 mile", length(.exactly, 4, 0, .miles)),
            ("16 km", length(.exactly, 16)),
            ("over 18 miles", length(.atLeast, 18, 0, .miles)),
            ("longer than 13 km", length(.atLeast, 13)),
            ("under 7 km", length(.atMost, 7)),
            ("7 to 9 km", length(.between, 7, 9)),
            ("between 3 and 8 km", length(.between, 3, 8)),
            ("between 14 and 17 km", length(.between, 14, 17)),
            ("half marathon", length(.exactly, 1, 0, .halfMarathons)),
            ("marathons", length(.exactly, 1, 0, .marathons)),
            ("22 km", length(.exactly, 22)),
        ],
        duration: [
            ("35 minutes", time(.exactly, 0, 35)),
            ("under 2 hours", time(.atMost, 2, 0)),
            ("over 1 hour 20 minutes", time(.atLeast, 1, 20)),
            ("less than 55 minutes", time(.atMost, 0, 55)),
            ("over 1.5 hours", time(.atLeast, 1, 30)),
            ("35 to 55 minutes", time(.between, 0, 35, 0, 55)),
            ("between 65 and 80 minutes", time(.between, 0, 65, 0, 80)),
        ],
        pace: [
            ("5:40 per km", speed(.exactly, 5, 40)),
            ("faster than 5:35/km", speed(.fasterThan, 5, 35)),
            ("under 6:20 per km", speed(.fasterThan, 6, 20)),
            ("slower than 9:05 per mile", speed(.slowerThan, 9, 5, 0, 0, .mile)),
            ("6:10 to 6:50/km", speed(.between, 6, 10, 6, 50)),
        ],
        when: [
            ("last 14 days", date(.lastDays, n: 14)),
            ("past 3 weeks", date(.lastWeeks, n: 3)),
            ("last 4 months", date(.lastMonths, n: 4)),
            ("April", date(.onDate, 0, 4)),
            ("in April 2022", date(.onDate, 2022, 4)),
            ("2021", date(.onDate, 2021)),
            ("8 April", date(.onDate, 0, 4, 8)),
            ("since August", date(.sinceDate, 0, 8)),
            ("before 2020", date(.beforeDate, 2020)),
            ("before 2017", date(.beforeDate, 2017)),
            ("before March 2018", date(.beforeDate, 2018, 3)),
            ("2019", date(.onDate, 2019)),
            ("July 2020", date(.onDate, 2020, 7)),
            ("2 April to 5 July 2021", date(.fromDateToDate, 2021, 4, 2, to: (2021, 7, 5))),
        ],
    )

    static let chinese = PlainWordExamples(
        phrases: [
            ("我的长跑", said()),
            ("的跑步，18公里以上", said(distance: "18公里以上")),
            ("11月標籤為晨跑、不到兩小時、的跑步", said(when: "11月", duration: "不到兩小時", name: "晨跑")),
            ("的半马，配速5分40秒以内", said(distance: "半马", pace: "配速5分40秒以内")),
            ("2019年外灘的馬拉松", said(when: "2019年", distance: "馬拉松", name: "外灘")),
            ("超过13公里的跑步", said(distance: "超过13公里")),
            ("用时三小时以内的30公里", said(distance: "30公里", duration: "用时三小时以内")),
            ("6公里35分钟以内", said(distance: "6公里", duration: "35分钟以内")),
            ("4月到7月的跑步", said(when: "4月到7月")),
            ("超過兩個半小時的跑步", said(duration: "超過兩個半小時")),
            ("超过三小时的跑步", said(duration: "超过三小时")),
            ("5月不到3小时的跑步", said(when: "5月", duration: "不到3小时")),
            ("過去四週的跑步", said(when: "過去四週")),
            ("超过1小时20分的跑步，慢于7分", said(duration: "超过1小时20分", pace: "慢于7分")),
        ],
        distance: [
            ("3公里", length(.exactly, 3)),
            ("8公里", length(.exactly, 8)),
            ("15公里", length(.exactly, 15)),
            ("17公里", length(.exactly, 17)),
            ("18英里", length(.exactly, 18, 0, .miles)),
            ("18公里以上", length(.atLeast, 18)),
            ("超過13公里", length(.atLeast, 13)),
            ("至少16公里", length(.atLeast, 16)),
            ("不到7公里", length(.atMost, 7)),
            ("少於9公里", length(.atMost, 9)),
            ("7到9公里", length(.between, 7, 9)),
            ("半马", length(.exactly, 1, 0, .halfMarathons)),
            ("半程馬拉松", length(.exactly, 1, 0, .halfMarathons)),
            ("馬拉松", length(.exactly, 1, 0, .marathons)),
            ("全程马拉松", length(.exactly, 1, 0, .marathons)),
            ("22公里", length(.exactly, 22)),
        ],
        duration: [
            ("35分钟", time(.exactly, 0, 35)),
            ("两小时以内", time(.atMost, 2, 0)),
            ("不到兩小時", time(.atMost, 2, 0)),
            ("55分鐘以內", time(.atMost, 0, 55)),
            ("超过1小时20分", time(.atLeast, 1, 20)),
            ("一個半小時以上", time(.atLeast, 1, 30)),
            ("超過兩個半小時", time(.atLeast, 2, 30)),
            ("一个半小时", time(.exactly, 1, 30)),
            ("超过三小时", time(.atLeast, 3, 0)),
            ("用时不到三小时", time(.atMost, 3, 0)),
            ("35到55分鐘", time(.between, 0, 35, 0, 55)),
        ],
        pace: [
            ("配速5分40秒", speed(.exactly, 5, 40)),
            ("7分配速", speed(.exactly, 7, 0)),
            ("配速5分35秒以内", speed(.fasterThan, 5, 35)),
            ("快於6分20秒", speed(.fasterThan, 6, 20)),
            ("快于8分", speed(.fasterThan, 8, 0)),
            ("配速慢于7分", speed(.slowerThan, 7, 0)),
            ("慢於8分40秒", speed(.slowerThan, 8, 40)),
        ],
        when: [
            ("过去14天", date(.lastDays, n: 14)),
            ("最近三周", date(.lastWeeks, n: 3)),
            ("最近4個月", date(.lastMonths, n: 4)),
            ("4月", date(.onDate, 0, 4)),
            ("2022年4月", date(.onDate, 2022, 4)),
            ("2021年", date(.onDate, 2021)),
            ("4月8日", date(.onDate, 0, 4, 8)),
            ("8月以来", date(.sinceDate, 0, 8)),
            ("2020年以前", date(.beforeDate, 2020)),
            ("2019年", date(.onDate, 2019)),
            ("2020年7月", date(.onDate, 2020, 7)),
            ("2021年4月到6月", date(.fromDateToDate, 2021, 4, 0, to: (2021, 6, 0))),
            ("3月到9月", date(.fromDateToDate, 0, 3, 0, to: (0, 9, 0))),
        ],
    )
}

// MARK: - Short forms

private nonisolated func said(
    when: String = "", distance: String = "", duration: String = "", pace: String = "", name: String = ""
) -> PlainWordPhrases {
    PlainWordPhrases(when: when, distance: distance, duration: duration, pace: pace, name: name)
}

private nonisolated func length(
    _ comparison: PlainWordReading.Comparison, _ value: Double, _ upperValue: Double = 0,
    _ unit: PlainWordReading.Distance.Unit = .kilometres
) -> PlainWordReading.Distance {
    PlainWordReading.Distance(comparison: comparison, value: value, upperValue: upperValue, unit: unit)
}

/// Hours and minutes, then the hours and minutes of the second time.
private nonisolated func time(
    _ comparison: PlainWordReading.Comparison, _ hours: Int, _ minutes: Int,
    _ upperHours: Int = 0, _ upperMinutes: Int = 0
) -> PlainWordReading.Duration {
    PlainWordReading.Duration(
        comparison: comparison,
        value: PlainWordReading.Clock(hours: hours, minutes: minutes, seconds: 0),
        upperValue: PlainWordReading.Clock(hours: upperHours, minutes: upperMinutes, seconds: 0)
    )
}

/// Minutes and seconds, then the minutes and seconds of the second pace.
private nonisolated func speed(
    _ comparison: PlainWordReading.Pace.PaceComparison, _ minutes: Int, _ seconds: Int,
    _ upperMinutes: Int = 0, _ upperSeconds: Int = 0, _ per: PlainWordReading.Pace.Unit = .kilometre
) -> PlainWordReading.Pace {
    PlainWordReading.Pace(
        comparison: comparison, minutes: minutes, seconds: seconds,
        upperMinutes: upperMinutes, upperSeconds: upperSeconds, per: per
    )
}

private nonisolated func date(
    _ kind: PlainWordReading.When.Kind, n count: Int = 0, _ year: Int = 0, _ month: Int = 0, _ day: Int = 0,
    to end: (Int, Int, Int) = (0, 0, 0)
) -> PlainWordReading.When {
    PlainWordReading.When(
        kind: kind, count: count,
        date: PlainWordReading.NamedDate(year: year, month: month, day: day),
        endDate: PlainWordReading.NamedDate(year: end.0, month: end.1, day: end.2)
    )
}
