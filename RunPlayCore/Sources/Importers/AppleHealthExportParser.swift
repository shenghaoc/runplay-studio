import Foundation

/// Errors raised while streaming an Apple Health `export.xml`.
enum AppleHealthExportError: Error, Equatable, LocalizedError, Sendable {

    /// `XMLParser` reported a failure and no more specific cause was known.
    ///
    /// Raised whenever the parser reports an error, even when `parse()` itself
    /// returned true: a parser in libxml2's recovery mode can report success
    /// for a document it had to repair.
    case malformedDocument(String)

    /// Reading the document failed partway, so what was read is not the whole
    /// export.
    ///
    /// Taken from the stream's own report, not from `XMLParser`: Apple's parser
    /// reports a generic parse error, or none, in place of a stream's error,
    /// so its verdict alone would call a read failure a malformed document.
    case readFailed(String)

    /// The export contained no `HealthData` root element, so it is not the
    /// document this parser reads.
    case notAHealthExport

    /// The heart-rate index reached `AppleHealthHeartRateIndex.maximumSampleCount`
    /// and the source could not be read a second time.
    ///
    /// Raised only by `parse(stream:)`, which has no way to reopen a consumed
    /// stream. `parse(openStream:)` handles this itself by running the filtered
    /// second pass, so a caller that can reopen the document never sees it.
    case heartRateIndexNeedsSecondPass

    /// The heart-rate index reached its ceiling on *both* passes.
    ///
    /// Means the workout windows between them are so wide that filtered
    /// retention is no smaller than whole-life retention, so no bounded pass can
    /// succeed and this is a refusal rather than another retry.
    ///
    /// `ceiling` is the value actually enforced, not necessarily
    /// `AppleHealthHeartRateIndex.maximumSampleCount`: the ceiling is injectable
    /// so tests can reach the two-pass fallback, and reporting the static
    /// constant from such a run would state a number the import never used.
    case heartRateCeilingExceededEvenWhenFiltered(ceiling: Int)

    public var errorDescription: String? {
        switch self {
        case .malformedDocument(let detail):
            return coreLocalized("This Apple Health export could not be read. \(detail)")
        case .readFailed(let detail):
            return coreLocalized("This Apple Health export could not be read to the end. \(detail)")
        case .notAHealthExport:
            return coreLocalized(
                "This file is not an Apple Health export. Export your data from the Health app and try again."
            )
        case .heartRateIndexNeedsSecondPass:
            return coreLocalized(
                "This Apple Health export has more heart-rate history than RunPlay Studio indexes in one pass, and this source cannot be read twice. It was not imported."
            )
        case .heartRateCeilingExceededEvenWhenFiltered(let ceiling):
            return coreLocalized(
                "This Apple Health export has too much heart-rate history inside its workout windows to import (more than \(ceiling) samples). It was not imported."
            )
        }
    }
}

/// What one streaming pass over `export.xml` produced.
///
/// Deliberately not a `RunWorkout`: turning a window plus its joined heart rate
/// plus the workout's linked route GPX into a workout is a later layer's
/// decision, and this type is the raw material for it. Keeping the scan separate
/// from workout construction is what lets the scan be tested against
/// generated documents with no fixture files on disk.
public struct AppleHealthExportScan: Sendable {

    /// One `Workout` element, with everything the scan could attribute to it.
    public struct WorkoutEntry: Sendable {

        /// The workout's own reported window.
        public var window: AppleHealthWorkoutWindow

        /// `WorkoutStatistics` rows belonging to this workout, keyed by nothing —
        /// carried verbatim so the layer that decides what a summary is can read
        /// `type`, `sum`, `average`, `minimum`, `maximum` and `unit` itself.
        public var statistics: [AppleHealthWorkoutStatistic]

        /// Archive-relative path from this workout's `FileReference`, if any.
        ///
        /// Already resolved to the form the archive actually stores: the export
        /// writes `/workout-routes/route_….gpx` (leading slash, no
        /// `apple_health_export` prefix) while the entry is at
        /// `apple_health_export/workout-routes/route_….gpx`. Measured over all
        /// 738 references, prefixing `apple_health_export/` resolves every one
        /// with zero dangling, so the rule is applied here rather than left to
        /// each caller.
        ///
        /// A path is **not** a workout identity: one of the 738 is shared by two
        /// workouts, so it must never be used as a key.
        public var routeArchivePath: String?

        /// Heart rate joined to this workout by time overlap.
        ///
        /// Empty when the export carries no heart rate for the window — which is
        /// the common case for older workouts, since the measured export's
        /// heart-rate history spans 799 days against a workout history of 2,184,
        /// and 9.3% of its running workouts have none.
        ///
        /// This is the only heart rate the scan publishes. The whole-life index
        /// that made the join possible is released when the pass ends, so a
        /// caller cannot reach a reading outside some workout's window.
        public var heartRate: [AppleHealthHeartRateReading]

        public init(
            window: AppleHealthWorkoutWindow,
            statistics: [AppleHealthWorkoutStatistic] = [],
            routeArchivePath: String? = nil,
            heartRate: [AppleHealthHeartRateReading] = []
        ) {
            self.window = window
            self.statistics = statistics
            self.routeArchivePath = routeArchivePath
            self.heartRate = heartRate
        }
    }

    /// `locale` from the `HealthData` root element.
    public var locale: String?

    /// `value` from the single `ExportDate` element, if the export has one.
    public var exportDate: Date?

    /// Every `Workout` element, in document order.
    ///
    /// Document order is chronological in the measured export (all 1,444
    /// `Workout@startDate` values are non-decreasing), but nothing here depends
    /// on that.
    public var workouts: [WorkoutEntry]

    /// How many forward passes the scan needed.
    ///
    /// One whenever the heart-rate index fit inside its ceiling, which is the
    /// designed path; two when the ceiling forced the filtered fallback.
    /// Recorded because the cost difference is a read of the whole document and
    /// a caller is entitled to know which happened.
    public var passCount: Int

    /// Heart-rate `Record` elements the scan saw, before any filtering.
    public var heartRateRecordCount: Int

    /// Non-heart-rate `Record` elements ignored inside `Workout`, counted by
    /// their type identifier. These are unsupported metrics, not lost heart rate.
    /// Records without a type use the diagnostic key `missing-type`. The types
    /// come from the document, so at most 64 are kept by name; any further type
    /// is counted under `other-types`.
    public var ignoredNonHeartRateRecords: [String: Int]

    /// Distinct record types `ignoredNonHeartRateRecords` keeps by name.
    static let maximumIgnoredRecordTypes = 64

    /// The key that counts record types past `maximumIgnoredRecordTypes`.
    static let otherIgnoredRecordTypes = "other-types"

    /// All `Record` elements ignored inside `Workout`, including any nested
    /// heart rate. Retained as a nesting diagnostic; only the non-HR subset is
    /// reported by `ignoredNonHeartRateRecords`. Top-level records are not counted.
    public var nestedRecordCount: Int

    /// Running `Workout` elements left out because their window could not be
    /// read. A workout of another activity is not counted.
    ///
    /// The reason is unreadable dates: a workout is dropped when its
    /// `startDate` or `endDate` attribute is missing or cannot be parsed. Without
    /// a window it can be joined to no heart rate and placed at no instant, and
    /// inventing either would attribute data the export never claimed.
    ///
    /// Counted under its own reason rather than folded into `nestedRecordCount`,
    /// because the two are different findings: nested records can contain
    /// unsupported metrics such as effort scores, while a dropped workout is a
    /// workout the user can see in Health that this import will not offer. A
    /// nonzero count here is what lets the import report name the loss instead
    /// of dropping a visible workout in silence.
    public var droppedWorkoutCount: Int

    /// True when the first pass exceeded the ceiling and a second pass ran.
    public var usedFilteredSecondPass: Bool { passCount > 1 }

    public init(
        locale: String? = nil,
        exportDate: Date? = nil,
        workouts: [WorkoutEntry] = [],
        passCount: Int = 1,
        heartRateRecordCount: Int = 0,
        nestedRecordCount: Int = 0,
        droppedWorkoutCount: Int = 0,
        ignoredNonHeartRateRecords: [String: Int] = [:]
    ) {
        self.locale = locale
        self.exportDate = exportDate
        self.workouts = workouts
        self.passCount = passCount
        self.heartRateRecordCount = heartRateRecordCount
        self.nestedRecordCount = nestedRecordCount
        self.droppedWorkoutCount = droppedWorkoutCount
        self.ignoredNonHeartRateRecords = ignoredNonHeartRateRecords
    }
}

/// One `WorkoutStatistics` row, verbatim.
public struct AppleHealthWorkoutStatistic: Equatable, Hashable, Sendable {

    /// `type`, for example `HKQuantityTypeIdentifierDistanceWalkingRunning`.
    public var type: String
    /// `unit`, for example `km` or `count/min`. Absent on some rows: the DTD
    /// declares it `#IMPLIED` and 79,309 `Record` elements in the measured
    /// export omit it.
    public var unit: String?
    /// `sum`, when present. Distance and energy arrive this way.
    public var sum: Double?
    /// `average`, when present. Heart rate and speed arrive this way.
    public var average: Double?
    /// `minimum`, when present.
    public var minimum: Double?
    /// `maximum`, when present.
    public var maximum: Double?

    public init(
        type: String,
        unit: String? = nil,
        sum: Double? = nil,
        average: Double? = nil,
        minimum: Double? = nil,
        maximum: Double? = nil
    ) {
        self.type = type
        self.unit = unit
        self.sum = sum
        self.average = average
        self.minimum = minimum
        self.maximum = maximum
    }
}

/// Streaming reader for Apple Health's `export.xml`.
///
/// ## What it does
///
/// One forward pass over a document that is 1.36 GB uncompressed in the measured
/// export, retaining the heart-rate index and the workout windows while holding
/// nothing else. Never materializes the document: `XMLParser(stream:)` pulls
/// straight from the stream. Measured, `XMLParser` sustains 167,434 elements
/// per second, so the real export's 5.14M elements parse in about 31 seconds —
/// the parser is not the bottleneck and no hand-rolled scanner is warranted.
///
/// ## Why one pass usually suffices
///
/// Every heart-rate record precedes every `Workout` element, so the readings can
/// be accumulated and sorted before the first window needs them. The readings
/// are **not** chronological in document order (84.5% are displaced from their
/// final sorted position), which rules out a merge join and makes the buffer
/// mandatory rather than an optimization.
///
/// When the buffer would exceed its ceiling the scan runs a second pass keeping
/// only in-window readings. See `AppleHealthHeartRateIndex` for the sizing.
///
/// ## Cancellation
///
/// Checked before and after each pass, every 1,024 elements during it, and
/// while translating results. A cancelled pass also closes its stream, because
/// `abortParsing()` alone lets `XMLParser` read the rest of the document.
public struct AppleHealthExportParser: Sendable {

    /// Element and attribute names in the export's own vocabulary.
    ///
    /// Named once here so a misspelling is one diff rather than a silent
    /// zero-count scan.
    enum Element {
        static let healthData = "HealthData"
        static let exportDate = "ExportDate"
        static let record = "Record"
        static let workout = "Workout"
        static let workoutStatistics = "WorkoutStatistics"
        static let fileReference = "FileReference"
    }

    enum Attribute {
        static let locale = "locale"
        static let type = "type"
        static let unit = "unit"
        static let value = "value"
        static let startDate = "startDate"
        static let endDate = "endDate"
        static let workoutActivityType = "workoutActivityType"
        static let path = "path"
        static let sum = "sum"
        static let average = "average"
        static let minimum = "minimum"
        static let maximum = "maximum"
    }

    /// The heart-rate quantity type. The only `Record` type indexed.
    ///
    /// `HKQuantityTypeIdentifierRestingHeartRate` (1,449 in the measured
    /// export) and `HKQuantityTypeIdentifierHeartRateVariabilitySDNN` (8,756,
    /// with 511,320 nested `InstantaneousBeatsPerMinute` children) are distinct
    /// quantities that must not be mistaken for workout heart rate.
    static let heartRateType = "HKQuantityTypeIdentifierHeartRate"
    static let runningActivityType = "HKWorkoutActivityTypeRunning"

    /// Directory prefix the export's own `FileReference@path` omits.
    ///
    /// The parser resolves route paths through it, and `AppleHealthArchiveService`
    /// finds the export document in the same directory. `package`, not `public`:
    /// the archive layout is not part of the library's external surface.
    package static let archiveRoot = "apple_health_export"

    /// Ceiling passed to each `AppleHealthHeartRateIndex` this parser builds.
    ///
    /// Injectable for the same reason as on the index itself: the two-pass
    /// fallback only runs when the ceiling is reached, and at the production
    /// ceiling of 2,000,000 no test could reach it. Tests lower this so the
    /// fallback executes through the real production path end to end, rather than
    /// being verified against a separate small-scale implementation that could
    /// drift from the shipped one.
    private let heartRateCeiling: Int

    /// Production entry point: parses at the index's own production ceiling.
    public init() {
        self.init(heartRateCeiling: AppleHealthHeartRateIndex.maximumSampleCount)
    }

    /// Test seam for the ceiling.
    ///
    /// Internal rather than a defaulted public argument: the ceiling constant
    /// lives on an internal type, and a default argument is part of the public
    /// interface — it is inlined at the call site, so it may not name an
    /// internal symbol. Keeping the seam internal also keeps the choice of
    /// ceiling out of the product API, where no caller should be making it.
    init(heartRateCeiling: Int) {
        self.heartRateCeiling = heartRateCeiling
    }

    /// Parse `export.xml`, opening the document through `openStream`.
    ///
    /// ## Why a factory and not a stream
    ///
    /// The two-pass fallback has to read the document **twice**, and a consumed
    /// `InputStream` cannot be rewound — so a parser handed one open stream
    /// could detect the ceiling and then be unable to act on it. Taking a
    /// factory lets this parser own the second pass entirely, which is what makes
    /// the fallback real rather than advisory.
    ///
    /// A caller with only a single non-reopenable source passes a factory that
    /// returns it once and throws on any second call; such a caller then gets
    /// `.heartRateIndexNeedsSecondPass` instead of a silently wrong result.
    ///
    /// ## Why not a URL
    ///
    /// Reading `export.zip` is `AppleHealthArchiveService`'s job. Accepting a
    /// factory keeps every test here running against a generated document,
    /// with no fixture files and no ZIP reader involved.
    ///
    /// `parse()` returning true is not taken as the verdict: each pass
    /// checks, in order, cancellation, the
    /// ceiling refusal, a failed read, and then any error the parser reported,
    /// because every earlier cause can leave the parser reporting a misleading
    /// failure of its own.
    public func parse(
        openStream: () throws -> InputStream,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) throws -> AppleHealthExportScan {
        let first = try runPass(
            openStream: openStream,
            windowFilter: nil,
            isCancelled: isCancelled
        )

        guard first.releasedByCeiling else {
            return first.scan
        }

        // The whole-life index did not fit. Re-scan keeping only readings that
        // overlap a workout window, which the first pass has already collected —
        // that is what makes pass two cheaper in memory rather than merely
        // slower. Measured on the real export: 65,828 of 871,413 readings
        // (7.6%) land inside a window, about 1.6 MB against 48 MB.
        // A filtered pass that exceeds the ceiling again is refused inside
        // `runPass`, which stops parsing as soon as the refusal is certain.
        let windows = first.scan.workouts.map(\.window)
        let second = try runPass(
            openStream: openStream,
            windowFilter: windows,
            isCancelled: isCancelled
        )

        var scan = second.scan
        scan.passCount = 2
        return scan
    }

    /// Parse a single non-reopenable stream.
    ///
    /// Convenience over `parse(openStream:)` for the common case. Throws
    /// `.heartRateIndexNeedsSecondPass` if the ceiling is reached, because this
    /// entry point has no way to read the document again.
    public func parse(
        stream: InputStream,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) throws -> AppleHealthExportScan {
        var isOpen = true
        return try parse(
            openStream: {
                guard isOpen else {
                    throw AppleHealthExportError.heartRateIndexNeedsSecondPass
                }
                isOpen = false
                return stream
            },
            isCancelled: isCancelled
        )
    }

    /// Run one forward pass, optionally restricted to readings inside `windowFilter`.
    private func runPass(
        openStream: () throws -> InputStream,
        windowFilter: [AppleHealthWorkoutWindow]?,
        isCancelled: @escaping @Sendable () -> Bool
    ) throws -> PassResult {
        guard !isCancelled() else { throw CancellationError() }

        let input = try openStream()

        let delegate = Delegate(
            windowFilter: windowFilter,
            heartRateCeiling: heartRateCeiling,
            input: input,
            isCancelled: isCancelled
        )

        let parser = XMLParser(stream: input)
        // XMLParser.delegate is unowned(unsafe); `delegate` is held until parse() returns.
        unsafe parser.delegate = delegate
        // Matches GPXImporter and TCXImporter: no namespace handling, and no
        // external entity resolution. The export declares no namespace on
        // HealthData, and resolving entities would be both a network hazard and
        // a billion-laughs hazard.
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false

        let parsed = parser.parse()

        // `parse()` alone is not the verdict. The causes are checked in this
        // order, each before the parser's own error, because each can leave
        // that error set and misleading.
        //
        // 1. Cancellation.
        guard !delegate.stoppedByCancellation, !isCancelled() else { throw CancellationError() }

        // 2. The ceiling refusal. A filtered pass that reached the ceiling
        //    stopped itself with `abortParsing()`, which sets `parserError`.
        if windowFilter != nil, delegate.releasedByCeiling {
            throw AppleHealthExportError.heartRateCeilingExceededEvenWhenFiltered(
                ceiling: heartRateCeiling
            )
        }

        // 3. A failed read, named as itself: Apple's parser reports a generic
        //    parse error, or none, in place of the stream's error.
        if input.streamStatus == .error {
            throw AppleHealthExportError.readFailed(
                input.streamError?.localizedDescription
                    ?? CocoaError(.fileReadUnknown).localizedDescription
            )
        }

        // 4. Any parser error, even when `parse()` returned true: a parser in
        //    libxml2's recovery mode can report success for a document it had
        //    to repair.
        if let parserError = parser.parserError {
            throw AppleHealthExportError.malformedDocument(parserError.localizedDescription)
        }
        guard parsed else {
            throw AppleHealthExportError.malformedDocument("The document ended unexpectedly.")
        }

        guard delegate.sawHealthData else {
            throw AppleHealthExportError.notAHealthExport
        }

        let lookup = delegate.finalizeIndex()
        return PassResult(
            scan: try delegate.buildScan(lookup: lookup, isCancelled: isCancelled),
            releasedByCeiling: delegate.releasedByCeiling
        )
    }

    private struct PassResult {
        let scan: AppleHealthExportScan
        let releasedByCeiling: Bool
    }
}

/// The `XMLParserDelegate` that does the actual scanning.
///
/// A class because `XMLParser` takes an object and does not retain it, and
/// because the delegate mutates during the parse while the caller keeps the only
/// strong reference. Not part of the public API.
private final class Delegate: NSObject, XMLParserDelegate {

    private var index: AppleHealthHeartRateIndex

    private var locale: String?
    private var exportDate: Date?
    /// Internal, not private: `AppleHealthExportParser.runPass` reads it after
    /// the parse to tell a health export from some other well-formed document.
    /// `Delegate` is itself file-private, so this widens nothing outside the file.
    /// Set only when `HealthData` is the document's root element.
    var sawHealthData = false

    /// Whether the document's root element has started: the first element to
    /// start is the root.
    private var sawRootElement = false

    /// Open `Workout` elements only.
    ///
    /// Counting Workout depth alone is sufficient and is the part worth being
    /// careful about: a `Record` can never contain a `Workout`, so the 1,440,512
    /// non-self-closing top-level `Record` elements — which do have closing tags
    /// and would otherwise have to be tracked — cannot affect the decision.
    /// Nested records are scoped to their parent workout. Only top-level HR is
    /// indexed by this parser; nested non-HR types are counted as unsupported
    /// metrics rather than described as dropped heart-rate history.
    private var workoutDepth = 0

    private var pendingWorkouts: [AppleHealthExportScan.WorkoutEntry] = []
    private var currentWorkout: AppleHealthExportScan.WorkoutEntry?
    private var currentRoutePath: String?

    private var heartRateRecordCount = 0
    private var nestedRecordCount = 0
    private var ignoredNonHeartRateRecords: [String: Int] = [:]
    private var droppedWorkoutCount = 0

    /// True on the filtered second pass, where reaching the ceiling is final.
    private let isFilteredPass: Bool

    /// Elements between two cancellation checks.
    private static let cancellationStride = 1_024
    private var startedElementCount = 0
    private let input: InputStream
    private let isCancelled: @Sendable () -> Bool

    /// Whether this pass stopped itself because it saw a cancel.
    private(set) var stoppedByCancellation = false

    init(
        windowFilter: [AppleHealthWorkoutWindow]?,
        heartRateCeiling: Int,
        input: InputStream,
        isCancelled: @escaping @Sendable () -> Bool
    ) {
        self.input = input
        self.isCancelled = isCancelled
        index = AppleHealthHeartRateIndex(sampleCountCeiling: heartRateCeiling)
        isFilteredPass = windowFilter != nil
        super.init()
        if let windows = windowFilter {
            // A second pass restricts retention to readings that overlap a
            // window, which is what makes it cheaper in memory than the first
            // rather than merely slower. An empty window list retains nothing:
            // with no workouts there is no heart rate to join, so an empty index
            // is the correct answer rather than a failure.
            index.beginFilteredPass(windows: windows)
        }
    }

    var releasedByCeiling: Bool { index.releasedByCeiling }

    func finalizeIndex() -> AppleHealthHeartRateLookup {
        index.finalize()
    }

    func buildScan(
        lookup: AppleHealthHeartRateLookup,
        isCancelled: @Sendable () -> Bool
    ) throws -> AppleHealthExportScan {
        var workouts = pendingWorkouts
        if let current = currentWorkout {
            workouts.append(current)
        }

        // Join heart rate to each workout by time overlap. Done here rather than
        // during the parse because the index is not sortable until the pass ends,
        // and a range query over unsorted readings would silently miss some.
        //
        // Cancellation is checked here, not only around the native parse: this is
        // a real translation loop, one range query per workout over the whole
        // retained index, and on a large export it is the largest piece of work
        // after the parse itself. Throwing unwinds before any scan is returned,
        // so a cancelled import yields no scan at all rather than one holding a
        // prefix of the workouts — a caller cannot mistake a partial join for a
        // complete one.
        for position in workouts.indices {
            guard !isCancelled() else { throw CancellationError() }
            let window = workouts[position].window
            workouts[position].heartRate = lookup.readings(in: window)
        }
        // A cancellation that arrived during the last query is still seen.
        guard !isCancelled() else { throw CancellationError() }

        return AppleHealthExportScan(
            locale: locale,
            exportDate: exportDate,
            workouts: workouts,
            passCount: 1,
            heartRateRecordCount: heartRateRecordCount,
            nestedRecordCount: nestedRecordCount,
            droppedWorkoutCount: droppedWorkoutCount,
            ignoredNonHeartRateRecords: ignoredNonHeartRateRecords
        )
    }

    // MARK: - XMLParserDelegate

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        // Every element counts, not only heart rate: most records are neither
        // heart rate nor part of a workout.
        startedElementCount += 1
        if startedElementCount.isMultiple(of: Self.cancellationStride), isCancelled() {
            stoppedByCancellation = true
            parser.abortParsing()
            input.close()
            return
        }

        let isRoot = !sawRootElement
        sawRootElement = true

        switch elementName {
        case AppleHealthExportParser.Element.healthData:
            // Only a root `HealthData` makes the document an export. One nested
            // inside another root does not, so that document is refused as not
            // a Health export; a second one inside the export sets nothing.
            if isRoot {
                sawHealthData = true
                locale = attributeDict[AppleHealthExportParser.Attribute.locale]
            }

        case AppleHealthExportParser.Element.exportDate:
            // Only the first ExportDate counts; the export has exactly one.
            if exportDate == nil,
               let raw = attributeDict[AppleHealthExportParser.Attribute.value] {
                exportDate = Self.date(from: raw)
            }

        case AppleHealthExportParser.Element.workout:
            startWorkout(attributes: attributeDict)

        case AppleHealthExportParser.Element.workoutStatistics:
            if workoutDepth >= 1, var workout = currentWorkout {
                workout.statistics.append(Self.statistic(from: attributeDict))
                currentWorkout = workout
            }

        case AppleHealthExportParser.Element.fileReference:
            startFileReference(attributes: attributeDict)

        case AppleHealthExportParser.Element.record:
            startRecord(parser, attributes: attributeDict)

        default:
            break
        }
    }

    /// A top-level `Workout` flushes the previous one and opens a new entry,
    /// or counts a dropped workout when its window cannot be read. A nested
    /// one only deepens the nesting.
    private func startWorkout(attributes attributeDict: [String: String]) {
        workoutDepth += 1
        if workoutDepth == 1 {
            flushPendingWorkout()
            if let window = Self.window(
                from: attributeDict,
                typeKey: AppleHealthExportParser.Attribute.workoutActivityType
            ) {
                currentWorkout = AppleHealthExportScan.WorkoutEntry(window: window)
                currentRoutePath = nil
            } else if attributeDict[AppleHealthExportParser.Attribute.workoutActivityType]
                == AppleHealthExportParser.runningActivityType {
                // Unreadable window: no dates, or dates that do not parse.
                // The run is dropped, and counted under that reason so
                // the loss surfaces instead of vanishing; see
                // `AppleHealthExportScan.droppedWorkoutCount`.
                droppedWorkoutCount += 1
            }
        }
    }

    /// FileReference is a child of WorkoutRoute, which is a child of
    /// Workout. Only the first per workout is kept: no workout in the
    /// measured export has more than one route, and a path is not an
    /// identity anyway.
    private func startFileReference(attributes attributeDict: [String: String]) {
        if workoutDepth >= 1, currentWorkout != nil, currentRoutePath == nil,
           let path = attributeDict[AppleHealthExportParser.Attribute.path] {
            currentRoutePath = Self.resolveArchivePath(path)
        }
    }

    /// A `Record` inside a workout is only counted. A top-level heart-rate
    /// record is indexed; every other top-level record is skipped.
    private func startRecord(_ parser: XMLParser, attributes attributeDict: [String: String]) {
        if workoutDepth >= 1 {
            countNestedRecord(attributes: attributeDict)
            return
        }
        guard attributeDict[AppleHealthExportParser.Attribute.type]
            == AppleHealthExportParser.heartRateType else { return }
        heartRateRecordCount += 1
        guard let reading = Self.reading(from: attributeDict) else { return }
        index.append(reading)
        // A filtered pass that reaches the ceiling has its answer, a
        // refusal, so the rest of the document is not parsed. `runPass`
        // reports the refusal ahead of the error `abortParsing()` sets.
        if isFilteredPass, index.releasedByCeiling {
            parser.abortParsing()
        }
    }

    /// Counts a record nested in a workout, and an ignored non-heart-rate one
    /// under its type.
    private func countNestedRecord(attributes attributeDict: [String: String]) {
        nestedRecordCount += 1
        let type = attributeDict[AppleHealthExportParser.Attribute.type] ?? "missing-type"
        if type != AppleHealthExportParser.heartRateType {
            // The type is chosen by the document, so the map is capped: a
            // file with endless distinct types cannot grow it without bound.
            let key = ignoredNonHeartRateRecords[type] != nil
                || ignoredNonHeartRateRecords.count < AppleHealthExportScan.maximumIgnoredRecordTypes
                ? type
                : AppleHealthExportScan.otherIgnoredRecordTypes
            ignoredNonHeartRateRecords[key, default: 0] += 1
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName {
        case AppleHealthExportParser.Element.workout:
            if workoutDepth > 0 { workoutDepth -= 1 }
            if workoutDepth == 0 { flushPendingWorkout() }

        default:
            break
        }
    }

    /// Move the in-progress workout into the completed list, attaching its route.
    private func flushPendingWorkout() {
        guard var workout = currentWorkout else { return }
        workout.routeArchivePath = currentRoutePath
        pendingWorkouts.append(workout)
        currentWorkout = nil
        currentRoutePath = nil
    }

    // MARK: - Attribute translation

    private static func window(
        from attributeDict: [String: String],
        typeKey: String
    ) -> AppleHealthWorkoutWindow? {
        guard let startRaw = attributeDict[AppleHealthExportParser.Attribute.startDate],
              let endRaw = attributeDict[AppleHealthExportParser.Attribute.endDate],
              let startParsed = AppleHealthDateParser.parse(startRaw),
              let end = seconds(from: endRaw) else { return nil }
        let start = Int64(startParsed.date.timeIntervalSince1970.rounded(.down))
        // A reversed window is not rejected outright: clamping keeps the workout
        // visible to later layers, which can then report the anomaly instead of
        // silently dropping a workout the user can see in Health. The offset
        // stays the one written on the start, which is what trends buckets by.
        return AppleHealthWorkoutWindow(
            startSeconds: min(start, end),
            endSeconds: max(start, end),
            activityType: attributeDict[typeKey] ?? "",
            utcOffsetSeconds: startParsed.utcOffsetSeconds
        )
    }

    private static func reading(
        from attributeDict: [String: String]
    ) -> AppleHealthHeartRateReading? {
        guard let startRaw = attributeDict[AppleHealthExportParser.Attribute.startDate],
              let start = seconds(from: startRaw) else { return nil }

        var duration: UInt32 = 0
        if let endRaw = attributeDict[AppleHealthExportParser.Attribute.endDate],
           let end = seconds(from: endRaw), end > start {
            let span = end - start
            // Saturate into the stored width rather than wrapping, so a hostile
            // or corrupt duration cannot produce a reading whose end precedes
            // its start and make it unqueryable.
            duration = span > Int64(UInt32.max) ? UInt32.max : UInt32(truncatingIfNeeded: span)
        }

        // A missing or unparseable value still yields a reading, with nil bpm
        // upstream — but this type has no nil bpm, so such records are dropped
        // here. Dropping is right: an HR record with no bpm contributes nothing
        // to a series, and inventing one would corrupt heart-rate analysis.
        guard let valueRaw = attributeDict[AppleHealthExportParser.Attribute.value],
              let bpm = Double(valueRaw), bpm.isFinite else { return nil }

        return AppleHealthHeartRateReading(
            startSeconds: start,
            durationSeconds: duration,
            beatsPerMinute: bpm
        )
    }

    private static func statistic(
        from attributeDict: [String: String]
    ) -> AppleHealthWorkoutStatistic {
        AppleHealthWorkoutStatistic(
            type: attributeDict[AppleHealthExportParser.Attribute.type] ?? "",
            unit: attributeDict[AppleHealthExportParser.Attribute.unit],
            sum: numeric(attributeDict[AppleHealthExportParser.Attribute.sum]),
            average: numeric(attributeDict[AppleHealthExportParser.Attribute.average]),
            minimum: numeric(attributeDict[AppleHealthExportParser.Attribute.minimum]),
            maximum: numeric(attributeDict[AppleHealthExportParser.Attribute.maximum])
        )
    }

    private static func numeric(_ raw: String?) -> Double? {
        guard let raw, !raw.isEmpty else { return nil }
        guard let value = Double(raw), value.isFinite else { return nil }
        return value
    }

    /// Whole UTC seconds for a fixed-width Apple Health timestamp.
    private static func seconds(from raw: String) -> Int64? {
        guard let parsed = AppleHealthDateParser.parse(raw) else { return nil }
        return Int64(parsed.date.timeIntervalSince1970.rounded(.down))
    }

    private static func date(from raw: String) -> Date? {
        AppleHealthDateParser.parse(raw)?.date
    }

    /// Turn the export's `FileReference@path` into an archive entry path.
    ///
    /// The export writes `/workout-routes/route_….gpx` — a leading slash and no
    /// `apple_health_export` prefix — while the archive stores
    /// `apple_health_export/workout-routes/route_….gpx`. Measured over all 738
    /// references: zero contain `..`, all 738 end in `.gpx`, all 738 start with
    /// a slash, and prefixing `apple_health_export/` resolves all 738 with zero
    /// dangling. So the leading slash is collapsed and the prefix added.
    ///
    /// A path that escapes the archive root (`..`) is rejected rather than
    /// normalized, because it would be a traversal out of the user's own export.
    private static func resolveArchivePath(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard !trimmed.contains("..") else { return nil }

        var components: [String] = trimmed
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard !components.isEmpty else { return nil }
        if components[0] == AppleHealthExportParser.archiveRoot {
            components.removeFirst()
        }
        guard !components.isEmpty else { return nil }
        components.insert(AppleHealthExportParser.archiveRoot, at: 0)
        return components.joined(separator: "/")
    }
}
