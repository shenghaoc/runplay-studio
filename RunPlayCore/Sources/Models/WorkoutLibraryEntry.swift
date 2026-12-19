import Foundation

/// Lightweight library row used for search, filter, sort, and table display.
///
/// Built once per library revision from a `WorkoutSummary`, so ordinary
/// queries never iterate GPS.
public struct WorkoutLibraryEntry: Identifiable, Hashable, Sendable {
    public let id: UUID
    /// Position in the library manifest (`workoutIDs` order).
    public private(set) var manifestIndex: Int
    public private(set) var isFavorite: Bool

    public let displayName: String
    public let metadataName: String?
    public let notes: String?
    public let activityType: String
    public let deviceName: String?
    public let source: WorkoutSource
    public let importProvider: WorkoutImportProvider?
    /// Safe basename / archive-relative name only (never absolute paths).
    public let originalFilename: String?

    /// Canonical start date used for Recent, date filters, and date sorting.
    public let startDate: Date?
    public let totalDistanceMeters: Double
    /// Active pace (seconds per kilometre). Non-finite or non-positive is invalid.
    public let activePaceSecondsPerKilometer: Double
    public let totalElapsedSeconds: Double

    public let hasHeartRate: Bool
    public let hasCorrectedElevation: Bool
    public let hasRecordedLaps: Bool

    /// Cheap revision token for cache invalidation after metadata edits.
    public let nameNotesRevision: String

    /// Assigned tag IDs (empty when untagged).
    public private(set) var tagIDs: Set<UUID>
    /// Deterministically ordered display names for assigned tags.
    public private(set) var tagNames: [String]
    /// Revision of tag IDs + names for search-document invalidation.
    public private(set) var tagRevision: String

    /// Route group this workout belongs to, when route assignment has placed
    /// it on one. `nil` covers both pending assignment and deliberately
    /// ungrouped workouts.
    public private(set) var routeGroupID: UUID?

    /// Maximum chips shown in compact table cells before `+N`.
    public static let visibleTagChipLimit = 3

    public init(
        id: UUID,
        manifestIndex: Int,
        isFavorite: Bool,
        displayName: String,
        metadataName: String?,
        notes: String?,
        activityType: String,
        deviceName: String?,
        source: WorkoutSource,
        importProvider: WorkoutImportProvider?,
        originalFilename: String?,
        startDate: Date?,
        totalDistanceMeters: Double,
        activePaceSecondsPerKilometer: Double,
        totalElapsedSeconds: Double,
        hasHeartRate: Bool,
        hasCorrectedElevation: Bool,
        hasRecordedLaps: Bool,
        nameNotesRevision: String,
        tagIDs: Set<UUID> = [],
        tagNames: [String] = [],
        tagRevision: String = "",
        routeGroupID: UUID? = nil
    ) {
        self.id = id
        self.manifestIndex = manifestIndex
        self.isFavorite = isFavorite
        self.displayName = displayName
        self.metadataName = metadataName
        self.notes = notes
        self.activityType = activityType
        self.deviceName = deviceName
        self.source = source
        self.importProvider = importProvider
        self.originalFilename = originalFilename
        self.startDate = startDate
        self.totalDistanceMeters = totalDistanceMeters
        self.activePaceSecondsPerKilometer = activePaceSecondsPerKilometer
        self.totalElapsedSeconds = totalElapsedSeconds
        self.hasHeartRate = hasHeartRate
        self.hasCorrectedElevation = hasCorrectedElevation
        self.hasRecordedLaps = hasRecordedLaps
        self.nameNotesRevision = nameNotesRevision
        self.tagIDs = tagIDs
        self.tagNames = tagNames
        self.tagRevision = tagRevision.isEmpty
            ? Self.makeTagRevision(tagIDs: tagIDs, tagNames: tagNames)
            : tagRevision
        self.routeGroupID = routeGroupID
    }

    /// Build a search/filter entry.
    public static func make(
        from workout: WorkoutSummary,
        manifestIndex: Int,
        isFavorite: Bool,
        tagIDs: Set<UUID> = [],
        tagsByID: [UUID: WorkoutTag] = [:],
        routeGroupID: UUID? = nil
    ) -> WorkoutLibraryEntry {
        let startDate = Self.canonicalStartDate(for: workout)
        let hasHeartRate =
            (workout.summary.averageHeartRateBPM.map { $0.isFinite && $0 > 0 } ?? false)
            || (workout.summary.maxHeartRateBPM.map { $0.isFinite && $0 > 0 } ?? false)
        // Corrected elevation availability uses summary elevation metrics (and
        // the DEM record) so entry construction does not walk route points for
        // large libraries.
        let hasCorrectedElevation = workout.hasCorrectedElevationTotals
        let name = workout.metadata.name
        let notes = workout.metadata.notes
        let orderedTagNames = Self.orderedTagNames(tagIDs: tagIDs, tagsByID: tagsByID)
        return WorkoutLibraryEntry(
            id: workout.id,
            manifestIndex: manifestIndex,
            isFavorite: isFavorite,
            displayName: workout.displayName,
            metadataName: name,
            notes: notes,
            activityType: workout.metadata.activityType,
            deviceName: workout.metadata.deviceName,
            source: workout.source,
            importProvider: workout.importProvenance?.provider,
            originalFilename: workout.importProvenance?.originalFilename,
            startDate: startDate,
            totalDistanceMeters: workout.summary.totalDistanceMeters,
            activePaceSecondsPerKilometer: workout.summary.averagePaceSecondsPerKilometer,
            totalElapsedSeconds: workout.summary.totalElapsedSeconds,
            hasHeartRate: hasHeartRate,
            hasCorrectedElevation: hasCorrectedElevation,
            hasRecordedLaps: workout.hasRecordedLaps,
            nameNotesRevision: "\(name ?? "")|\(notes ?? "")",
            tagIDs: tagIDs,
            tagNames: orderedTagNames,
            routeGroupID: routeGroupID
        )
    }

    /// Canonical workout date: metadata start, else first route-point timestamp.
    public static func canonicalStartDate(for workout: RunWorkout) -> Date? {
        if let start = workout.metadata.startDate {
            return start
        }
        return workout.routePoints.first?.timestamp
    }

    /// `canonicalStartDate(for:)` of the summarized workout.
    public static func canonicalStartDate(for workout: WorkoutSummary) -> Date? {
        workout.metadata.startDate ?? workout.firstPointTimestamp
    }

    /// Copy with a different route-group membership (organisation-only
    /// update; identity and every other field are unchanged).
    public func withRouteGroupID(_ routeGroupID: UUID?) -> WorkoutLibraryEntry {
        copy { $0.routeGroupID = routeGroupID }
    }

    public static func orderedTagNames(
        tagIDs: Set<UUID>,
        tagsByID: [UUID: WorkoutTag]
    ) -> [String] {
        tagIDs
            .compactMap { tagsByID[$0]?.name }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public static func makeTagRevision(tagIDs: Set<UUID>, tagNames: [String]) -> String {
        let ids = tagIDs.map(\.uuidString).sorted().joined(separator: ",")
        let names = tagNames.joined(separator: "|")
        return "\(ids)#\(names)"
    }

    /// Copy with updated favourite flag.
    public func withFavorite(_ isFavorite: Bool) -> WorkoutLibraryEntry {
        copy { $0.isFavorite = isFavorite }
    }

    /// Copy with updated tag assignment / names.
    public func withTags(tagIDs: Set<UUID>, tagNames: [String]) -> WorkoutLibraryEntry {
        copy {
            $0.tagIDs = tagIDs
            $0.tagNames = tagNames
            $0.tagRevision = Self.makeTagRevision(tagIDs: tagIDs, tagNames: tagNames)
        }
    }

    /// Copy with updated manifest index.
    public func withManifestIndex(_ index: Int) -> WorkoutLibraryEntry {
        copy { $0.manifestIndex = index }
    }

    /// The one copy path of every `with…` method. It starts from `self`, so
    /// each stored property, including one added later, reaches the copy
    /// unless the change sets it.
    private func copy(_ change: (inout WorkoutLibraryEntry) -> Void) -> WorkoutLibraryEntry {
        var entry = self
        change(&entry)
        return entry
    }
}
