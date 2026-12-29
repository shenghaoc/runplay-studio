import AppIntents
import CoreSpotlight
import Foundation
import RunPlayCore

/// A library run as Shortcuts and Spotlight see it.
///
/// Shortcuts can read every `@Property`. No property is a place or a note, and
/// a value that the run does not have is nil. Spotlight gets a run made by
/// `init(_:)`, which holds the name, date and distance only (docs/privacy.md).
///
/// The members are `nonisolated` one by one, because `@Property` does not
/// compile in a `nonisolated` type.
struct RunEntity: nonisolated IndexedEntity {
    nonisolated static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Run")
    nonisolated static let defaultQuery = RunEntityQuery()

    nonisolated let id: UUID
    @Property(title: "Name")
    var name: String
    @Property(title: "Date")
    var date: Date?
    @Property(title: "Distance")
    var distance: Measurement<UnitLength>?
    @Property(title: "Active Time")
    var activeTime: Measurement<UnitDuration>?
    /// Shortcuts has no pace, so this is the time for one kilometre.
    @Property(title: "Average Pace per Kilometre")
    var averagePace: Measurement<UnitDuration>?
    @Property(title: "Average Heart Rate (bpm)")
    var averageHeartRate: Int?
    @Property(title: "Tags")
    var tags: [String]

    nonisolated let distanceMeters: Double

    /// The run as Spotlight indexes it: the other values are empty.
    nonisolated init(_ workout: WorkoutSummary) {
        id = workout.id
        distanceMeters = workout.summary.totalDistanceMeters
        name = workout.displayName
        date = workout.metadata.startDate ?? workout.firstPointTimestamp
        distance = Self.positive(distanceMeters / 1_000).map { Measurement(value: $0, unit: .kilometers) }
        activeTime = nil
        averagePace = nil
        averageHeartRate = nil
        tags = []
    }

    /// The run as Shortcuts reads it.
    nonisolated init(_ workout: WorkoutSummary, tagNames: [String]) {
        self.init(workout)
        let summary = workout.summary
        activeTime = Self.positive(summary.totalActiveSeconds).map { Measurement(value: $0, unit: .seconds) }
        averagePace = Self.positive(summary.averagePaceSecondsPerKilometer).map { Measurement(value: $0, unit: .seconds) }
        averageHeartRate = summary.averageHeartRateBPM.flatMap(Self.positive).map { Int($0.rounded()) }
        tags = tagNames
    }

    private nonisolated static func positive(_ value: Double) -> Double? {
        value.isFinite && value > 0 ? value : nil
    }

    /// The runs of the persisted library, newest first. A bundled demo is in
    /// `workouts` but not in `libraryWorkoutIDs`, so it is never an entity.
    nonisolated static func libraryRuns(
        workouts: [WorkoutSummary], libraryWorkoutIDs: Set<UUID>,
        entity: (WorkoutSummary) -> RunEntity = { RunEntity($0) }
    ) -> [RunEntity] {
        workouts
            .filter { libraryWorkoutIDs.contains($0.id) }
            .map(entity)
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// Date and distance in one line, for example "24 Dec 2026 at 07:30 · 10.02 km".
    nonisolated var detail: String {
        var parts: [String] = []
        if let date {
            parts.append(date.formatted(date: .abbreviated, time: .shortened))
        }
        if distanceMeters.isFinite, distanceMeters > 0 {
            parts.append(DisplayFormatter.formatDistance(distanceMeters))
        }
        return parts.joined(separator: " · ")
    }

    /// True when the name, or the date and distance text, contains `text`.
    nonisolated func matches(_ text: String) -> Bool {
        name.localizedStandardContains(text) || detail.localizedStandardContains(text)
    }

    nonisolated var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(detail)")
    }

    /// What Spotlight stores for the run: the name, the date, and the date
    /// and distance text. No coordinates and no heart rate (docs/privacy.md).
    nonisolated var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.displayName = name
        attributes.contentDescription = detail
        attributes.contentCreationDate = date
        return attributes
    }
}
