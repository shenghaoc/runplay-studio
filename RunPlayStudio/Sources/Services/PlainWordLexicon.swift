import Foundation

/// Reads the words with one fixed meaning, and the user's own tag names. The
/// model gets only what is left: dates, numbers and names.
nonisolated enum PlainWordLexicon {
    static func read(_ text: inout PlainWordText, tagNames: [String]) -> PlainWordReading {
        var reading = PlainWordReading()
        // Tags first, so that "laps" in the tag "Fast laps" is not the laps
        // filter.
        var mentions: [(range: Range<Int>, meaning: Meaning)] = []
        for (range, name) in tags(tagNames, in: &text) {
            mentions.append((range, .tag(name)))
        }
        reading.periods = periods(in: &text)
        for (words, meaning) in fixedWords {
            for word in words {
                for range in text.ranges(of: word) {
                    text.markRead(range)
                    mentions.append((range, meaning))
                }
            }
        }
        for mention in mentions.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            if let negation = negation(before: mention.range.lowerBound, in: text) {
                // The model does not see "without laps", and it turns nothing on.
                text.markRead(negation.lowerBound..<mention.range.upperBound, isNegated: true)
            } else {
                mention.meaning.apply(to: &reading)
            }
        }
        reading.distance = marathon(in: &text)
        return reading
    }

    /// Whether `rest` has more than words such as "runs with".
    static func hasContent(_ rest: String) -> Bool {
        let folded = PlainWordText.fold(rest)
        let words = folded.replacing(/[a-z']+/) { fillers.contains(String($0.output)) ? "" : $0.output }
        return chineseFillers.reduce(words) { $0.replacing($1, with: "") }
            .contains { $0.isLetter || $0.isNumber }
    }

    // MARK: - Words

    // Chinese words are Simplified here and match both scripts. In each list
    // a longer phrase comes before a shorter one that it contains.

    private enum Meaning {
        case tag(String), favourite, heartRate, laps
        case fileFormat(PlainWordReading.FileFormat)
        case order(PlainWordReading.Order)

        func apply(to reading: inout PlainWordReading) {
            switch self {
            case .tag(let name): if !reading.tags.contains(name) { reading.tags.append(name) }
            case .favourite: reading.favourite = true
            case .heartRate: reading.heartRate = true
            case .laps: reading.laps = true
            case .fileFormat(let format): reading.fileFormat = reading.fileFormat ?? format
            case .order(let order): reading.order = reading.order ?? order
            }
        }
    }

    private static let fixedWords: [([String], Meaning)] = [
        (["favourites", "favourite", "favorites", "favorite", "favourited", "favorited", "收藏"], .favourite),
        (["heart rate", "heart-rate", "heartrate", "心率", "心跳"], .heartRate),
        (["laps", "圈数", "分圈", "计圈"], .laps),
        (["gpx"], .fileFormat(.gpx)), (["tcx"], .fileFormat(.tcx)),
        (["fit"], .fileFormat(.fit)), (["json"], .fileFormat(.json)),
        (["longest time", "longest duration", "用时最长", "时间最长", "最久"], .order(.longestTime)),
        (["shortest time", "shortest duration", "用时最短", "时间最短"], .order(.shortestTime)),
        (["fastest", "quickest", "最快"], .order(.fastest)),
        (["slowest", "最慢"], .order(.slowest)),
        (["longest", "farthest", "furthest", "距离最长", "最长", "最远"], .order(.longestDistance)),
        (["shortest", "距离最短", "最短"], .order(.shortestDistance)),
        (["newest", "latest", "most recent", "最新"], .order(.newest)),
        (["oldest", "earliest", "最早", "最旧"], .order(.oldest)),
    ]

    private static let marathons: [([String], PlainWordReading.Distance.Unit)] = [
        (["half marathons", "half marathon", "half-marathons", "half-marathon", "半程马拉松", "半马"], .halfMarathons),
        (["full marathons", "full marathon", "marathons", "marathon", "全程马拉松", "全马", "马拉松"], .marathons),
    ]

    private static let periodWords: [(String, PlainWordReading.Period.Kind)] = [
        ("day before yesterday", .dayBeforeYesterday),
        ("week before last week", .weekBeforeLast), ("week before last", .weekBeforeLast),
        ("month before last month", .monthBeforeLast), ("month before last", .monthBeforeLast),
        ("year before last year", .yearBeforeLast), ("year before last", .yearBeforeLast),
        ("前天", .dayBeforeYesterday), ("前年", .yearBeforeLast),
        ("上上周", .weekBeforeLast), ("上上个星期", .weekBeforeLast), ("上上星期", .weekBeforeLast),
        ("上上个月", .monthBeforeLast), ("上上月", .monthBeforeLast),
        ("today", .today), ("yesterday", .yesterday),
        ("this week", .thisWeek), ("last week", .lastWeek), ("previous week", .lastWeek),
        ("this month", .thisMonth), ("last month", .lastMonth), ("previous month", .lastMonth),
        ("this year", .thisYear), ("last year", .lastYear), ("previous year", .lastYear),
        ("今天", .today), ("今日", .today), ("昨天", .yesterday), ("昨日", .yesterday),
        ("本周", .thisWeek), ("这周", .thisWeek), ("这个星期", .thisWeek), ("这星期", .thisWeek),
        ("上周", .lastWeek), ("上个星期", .lastWeek), ("上星期", .lastWeek),
        ("本月", .thisMonth), ("这个月", .thisMonth), ("上个月", .lastMonth), ("上月", .lastMonth),
        ("今年", .thisYear), ("本年", .thisYear), ("去年", .lastYear),
    ]

    private static let fillers: Set<String> = [
        "a", "all", "and", "any", "by", "data", "every", "file", "files", "find", "first", "for", "from", "get",
        "had", "has", "have", "i", "in", "is", "list", "me", "my", "of", "on", "only", "or", "order", "ordered",
        "please", "ran", "run", "running", "runs", "search", "show", "sort", "sorted", "tag", "tagged", "tags",
        "that", "the", "were", "which", "with", "workout", "workouts",
    ]
    private static let chineseFillers = [
        "跑步", "标签", "排序", "格式", "文件", "档案", "所有", "全部", "显示", "查找", "记录", "数据", "多少", "多远",
        "哪些", "我", "的", "跑", "了", "有", "带", "为", "是", "按", "在", "和", "与", "且", "并", "次",
    ]

    // MARK: - Matching

    /// The words that negate the phrase at `position`: "without", "no
    /// recorded", or "without laps or", where "without laps" is read already.
    private static func negation(before position: Int, in text: PlainWordText) -> Range<Int>? {
        let before = text.text(before: position)
        let direct = /(?:\b(?:without|no|not|non|never|exclude|excluding|except|lacking|[a-z]+n['’]t)\b|没有|没|无|不带|不含|不包含|不包括|不要|不是|除了|未|非|不)(?:[\s\-]|\b(?:a|any|the|my|have|has|having|include|recorded|tagged|in)\b|任何|带|标签|标记|为)*$/
        if let match = before.firstMatch(of: direct) {
            return position - match.output.count..<position
        }
        // A negated phrase that is read, then "or".
        let joined = /(\x{FFFC})\s*(?:data|数据|记录)?\s*(?:,?\s*\b(?:and|or|nor)\b|[、或和与及])\s*(?:\b(?:a|any|the|my|recorded)\b\s*|任何)*$/
        guard let match = before.firstMatch(of: joined) else { return nil }
        let start = position - match.output.0.count
        return text.isNegated(at: start) ? start + 1..<position : nil
    }

    /// Find the tags from left to right, and mark them read. Of two tags that
    /// start at the same place, the longer one counts.
    private static func tags(_ names: [String], in text: inout PlainWordText) -> [(Range<Int>, String)] {
        let candidates = names.flatMap { name in text.ranges(of: name).map { ($0, name) } }
            .sorted { ($0.0.lowerBound, $1.0.count) < ($1.0.lowerBound, $0.0.count) }
        let ordinary = Set(names.filter(isOrdinary))
        var found: [(Range<Int>, String)] = []
        var listEnd: Int?
        for (range, name) in candidates where range.lowerBound >= found.last?.0.upperBound ?? 0 {
            let isListed = isInTagList(range.lowerBound, listEnd: listEnd, in: text)
                || isBeforeTagWord(range.upperBound, names: candidates.map(\.0), in: text)
            // "10K" is a distance unless the sentence calls it a tag.
            guard isListed || !ordinary.contains(name) else { continue }
            if isListed { listEnd = range.upperBound }
            text.markRead(range)
            found.append((range, name))
        }
        return found
    }

    /// Whether a whole tag name has a normal meaning in a sentence: a
    /// distance, number, date or fixed word. A weekday has none, because the
    /// app has no weekday filter.
    private static func isOrdinary(_ name: String) -> Bool {
        var text = PlainWordText(name)
        _ = read(&text, tagNames: [])
        let amount = /(?:[0-9]+(?:[.:,][0-9]+)*|\b(?:one|two|three|four|five|six|seven|eight|nine|ten)\b)[\s\-]*(?:(?:st|nd|rd|th|k|kms?|kilomet(?:re|er)s?|m|met(?:re|er)s?|mi|miles?|h|hrs?|hours?|mins?|minutes?|s|secs?|seconds?|days?|weeks?|months?|years?)\b)?/
        let chineseAmount = /[0-9一二两三四五六七八九十百千零〇半个.]+(?:公里|千米|英里|米|小时|分钟|分|秒|天|日|号|周|星期|月|年)半?/
        let word = /\b(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?|over|under|than|longer|shorter|more|less|at|least|most|between|to|since|before|last|past|per|km|mile)\b|不超过|超过|不到|少于|多于|至少|最多|以上|以下|以内|以来|以前|最近|过去|到/
        let rest = PlainWordText.fold(text.rest)
            .replacing(chineseAmount, with: " ").replacing(amount, with: " ").replacing(word, with: " ")
            .replacing(/[一二两三四五六七八九十百千零〇半]+/, with: " ")
        return !hasContent(rest)
    }

    /// Whether `position` follows words that say "tagged", or continues the
    /// list of tags that ends at `listEnd`.
    private static func isInTagList(_ position: Int, listEnd: Int?, in text: PlainWordText) -> Bool {
        let before = text.text(before: position)
        if before.contains(/(?:\b(?:tagged|tag|tags)\b|标签)(?:[\s"“'‘「:]|\b(?:as|with|both|either)\b|为|是)*$/) { return true }
        guard let listEnd else { return false }
        return before.dropFirst(listEnd).wholeMatch(of: listSeparator) != nil
    }

    /// Whether the name that ends at `position` has the word "tag" after it,
    /// or is in a list of names that does: 带半马和10K标签. In 半马标签为晨跑
    /// the word belongs to the name after it.
    private static func isBeforeTagWord(_ position: Int, names: [Range<Int>], in text: PlainWordText) -> Bool {
        let after = text.text(after: position)
        if after.contains(/^[\s"”'’」]*(?:\btags?\b|标签)(?!\s*(?::|为|是|as\b))/) { return true }
        guard let separator = after.prefixMatch(of: listSeparator)?.output else { return false }
        let next = position + separator.count
        return names.contains { $0.lowerBound == next && isBeforeTagWord($0.upperBound, names: names, in: text) }
    }

    /// The words and marks between two names in a list.
    private static var listSeparator: Regex<Substring> {
        /["”'’」\s]*(?:,\s*(?:and|or)\b|\b(?:and|or)\b|[,、&+\/和与及或])[\s"“'‘「]*/
    }

    /// "Half marathons" alone. With a number or a word such as "over" it is
    /// left for the model.
    private static func marathon(in text: inout PlainWordText) -> PlainWordReading.Distance? {
        for (words, unit) in marathons {
            for range in words.flatMap({ text.ranges(of: $0) }) {
                let before = text.text(before: range.lowerBound), after = text.text(after: range.upperBound)
                guard !before.contains(/(?:[0-9]|\b(?:over|under|than|above|below|least|most|to|and)|过|于|到|至少|最多|以上|以下)\s*(?:\b(?:a|the)\b)?\s*$/),
                      !after.contains(/^\s*(?:以上|以下|以内|以内|到|or\b|to\b)/) else { return nil }
                text.markRead(range)
                return PlainWordReading.Distance(comparison: .exactly, value: 1, upperValue: 0, unit: unit)
            }
        }
        return nil
    }

    /// Where a time such as "over 2 hours" stands, for when the model does not
    /// copy it. A number of minutes per kilometre is a pace.
    static func duration(in text: PlainWordText) -> Range<Int>? {
        let english = /(?:\b(?:over|under|within|(?:longer|shorter|more|less) than|at (?:least|most))\s+)?\b[0-9]+(?:\.[0-9]+)?\s*(?:hours?|minutes?|mins?)\b(?:\s+(?:and\s+)?[0-9]+\s*(?:minutes?|mins?)\b)?(?!\s*(?:per\b|a\b|\/))/
        let chinese = /(?:不超过|超过|不到|少于|多于|至少|最多)?[0-9一二两三四五六七八九十个半]+(?:小时|分钟)(?:[0-9一二两三四五六七八九十]+分钟?)?(?:以上|以下|以内)?/
        let sentence = text.text(after: 0)
        guard let match = sentence.firstMatch(of: english)?.range ?? sentence.firstMatch(of: chinese)?.range else { return nil }
        let start = sentence.distance(from: sentence.startIndex, to: match.lowerBound)
        return start..<start + sentence.distance(from: match.lowerBound, to: match.upperBound)
    }

    // MARK: - Periods

    private static func periods(in text: inout PlainWordText) -> [PlainWordReading.Period] {
        var found: [(start: Int, period: PlainWordReading.Period)] = []
        for (word, kind) in periodWords {
            for range in text.ranges(of: word) {
                let after = text.text(after: range.upperBound)
                // 上上上周 and 大前天 are longer ago than the words in them.
                let previous = text.text(before: range.lowerBound).last
                if word.hasPrefix("上") && previous == "上" || word.hasPrefix("前") && previous == "大" { continue }
                // 上周三 is a day, not the week.
                if word.hasSuffix("周") || word.hasSuffix("星期"), after.contains(/^[一二三四五六日天末]/) { continue }
                let (relation, whole) = relation(of: range, in: text)
                found.append((range.lowerBound, PlainWordReading.Period(kind: kind, relation: relation)))
                text.markRead(whole)
            }
        }
        return found.sorted { $0.start < $1.start }.map(\.period)
    }

    /// "Since last month" and 去年以来, with the range of all these words.
    private static func relation(
        of range: Range<Int>, in text: PlainWordText
    ) -> (PlainWordReading.Period.Relation, Range<Int>) {
        let before = text.text(before: range.lowerBound)
        let after = text.text(after: range.upperBound)
        if let match = before.firstMatch(of: /\b(since|before)\s+(?:the\s+)?$/) {
            return (match.output.1 == "since" ? .since : .before, range.lowerBound - match.output.0.count..<range.upperBound)
        }
        if let match = after.firstMatch(of: /^(?:以来|至今|以前|之前)/) {
            let isBefore = match.output.hasSuffix("前")
            return (isBefore ? .before : .since, range.lowerBound..<range.upperBound + match.output.count)
        }
        return (.during, range)
    }
}
