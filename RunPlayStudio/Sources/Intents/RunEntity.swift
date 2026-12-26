import AppIntents
import CoreSpotlight
import Foundation
import RunPlayCore

/// A library run as Shortcuts and Spotlight see it: its name, date and
/// distance, and nothing else of the run.
nonisolated struct RunEntity: IndexedEntity, Hashable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Run")
    static let defaultQuery = RunEntityQuery()

    let id: UUID
    let name: String
    let date: Date?
    let distanceMeters: Double

    init(_ workout: WorkoutSummary) {
        id = workout.id
        name = workout.displayName
        date = workout.metadata.startDate ?? workout.firstPointTimestamp
        distanceMeters = workout.summary.totalDistanceMeters
    }

    /// The runs of the persisted library, newest first. A bundled demo is in
    /// `workouts` but not in `libraryWorkoutIDs`, so it is never an entity.
    static func libraryRuns(workouts: [WorkoutSummary], libraryWorkoutIDs: Set<UUID>) -> [RunEntity] {
        workouts
            .filter { libraryWorkoutIDs.contains($0.id) }
            .map(RunEntity.init)
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// Date and distance in one line, for example "24 Dec 2026 at 07:30 · 10.02 km".
    var detail: String {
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
    func matches(_ text: String) -> Bool {
        name.localizedStandardContains(text) || detail.localizedStandardContains(text)
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(detail)")
    }

    /// What Spotlight stores for the run: the name, the date, and the date
    /// and distance text. No coordinates and no heart rate (docs/privacy.md).
    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = defaultAttributeSet
        attributes.displayName = name
        attributes.contentDescription = detail
        attributes.contentCreationDate = date
        return attributes
    }
}
