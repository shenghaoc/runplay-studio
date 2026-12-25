import Foundation
import SwiftData

// The library's rows. They stay inside `SwiftDataWorkoutLibraryStore`: every
// value that leaves the store is a struct. Rows refer to each other by UUID
// and not by relationship, because fetching a model also queries its to-many
// relationships.

/// The library itself: one row, inserted by the first save. A store without
/// it holds no library yet.
@Model
final class LibraryRecord {
    static let onlyKey = 0

    @Attribute(.unique) var key: Int = LibraryRecord.onlyKey
    var selectedWorkoutID: UUID?

    init() {}
}

/// One listed run: the values of its `WorkoutSummary`, its place in the
/// library and its favourite marker. The route is in `RunPayload`.
@Model
final class RunRecord {
    @Attribute(.unique) var workoutID: UUID
    /// Sort key of the library order. Positions rise but may have gaps.
    var position: Int
    var isFavorite: Bool = false

    var name: String?
    var notes: String?
    var activityType: String = ""
    var startDate: Date?
    var endDate: Date?
    var deviceName: String?
    var recordedUTCOffsetSeconds: Int?
    var source: String = ""

    var totalDistanceMeters: Double = 0
    var totalElapsedSeconds: Double = 0
    var totalActiveSeconds: Double = 0
    var totalMovingSeconds: Double = 0
    var averagePaceSecondsPerKilometer: Double = 0
    var elapsedPaceSecondsPerKilometer: Double = 0
    var movingPaceSecondsPerKilometer: Double = 0
    var averageSpeedMetersPerSecond: Double = 0
    var elapsedAverageSpeedMetersPerSecond: Double = 0
    var movingAverageSpeedMetersPerSecond: Double = 0
    var elevationGainMeters: Double = 0
    var elevationLossMeters: Double = 0
    var rawElevationGainMeters: Double?
    var rawElevationLossMeters: Double?
    var averageHeartRateBPM: Double?
    var maxHeartRateBPM: Double?
    var caloriesEstimate: Double?
    var averagePowerWatts: Double?
    var maxPowerWatts: Double?
    var best20MinutePowerWatts: Double?
    var averageGroundContactTimeMilliseconds: Double?
    var averageVerticalOscillationMillimeters: Double?
    var averageVerticalRatioPercent: Double?
    var averageStanceTimeBalancePercent: Double?
    var averageStepLengthMeters: Double?
    var distanceProvenance: String = ""

    var hasRecordedLaps: Bool = false
    var pointCount: Int = 0
    var firstPointID: UUID?
    var lastPointID: UUID?
    var firstPointTimestamp: Date?

    /// JSON of the structured parts of the summary.
    var personalRecords: Data?
    var importProvenance: Data?
    var demElevationCorrection: Data?

    init(workoutID: UUID, position: Int) {
        self.workoutID = workoutID
        self.position = position
    }
}

/// A complete run, encoded. Without a `RunRecord` of the same ID it belongs
/// to a batch import that did not commit, and the library does not list it.
@Model
final class RunPayload {
    @Attribute(.unique) var workoutID: UUID
    /// `RunWorkout` as JSON.
    @Attribute(.externalStorage) var data: Data

    init(workoutID: UUID, data: Data) {
        self.workoutID = workoutID
        self.data = data
    }
}

/// A photo on a run's route. The image is in `RunPhotoPayload`, so listing
/// a run's photos reads no image.
@Model
final class RunPhotoRecord {
    @Attribute(.unique) var photoID: UUID
    var workoutID: UUID
    var position: Int
    var captureDate: Date?
    var distanceFromStartMeters: Double
    var latitude: Double
    var longitude: Double
    var basis: String

    init(_ photo: RunPhoto, position: Int) {
        photoID = photo.id
        workoutID = photo.workoutID
        self.position = position
        captureDate = photo.captureDate
        distanceFromStartMeters = photo.placement.distanceFromStartMeters
        latitude = photo.placement.latitude
        longitude = photo.placement.longitude
        basis = photo.placement.basis.rawValue
    }

    var value: RunPhoto {
        RunPhoto(
            id: photoID,
            workoutID: workoutID,
            captureDate: captureDate,
            placement: RunPhotoPlacement(
                distanceFromStartMeters: distanceFromStartMeters,
                latitude: latitude,
                longitude: longitude,
                basis: RunPhotoPlacement.Basis(rawValue: basis) ?? .location
            )
        )
    }
}

/// The library's copy of a photo: downscaled, without metadata.
@Model
final class RunPhotoPayload {
    @Attribute(.unique) var photoID: UUID
    var workoutID: UUID
    @Attribute(.externalStorage) var data: Data

    init(photoID: UUID, workoutID: UUID, data: Data) {
        self.photoID = photoID
        self.workoutID = workoutID
        self.data = data
    }
}

@Model
final class TagRecord {
    @Attribute(.unique) var tagID: UUID
    var position: Int
    var name: String
    var color: String

    init(_ tag: WorkoutTag, position: Int) {
        tagID = tag.id
        self.position = position
        name = tag.name
        color = tag.color.rawValue
    }

    var value: WorkoutTag {
        WorkoutTag(id: tagID, name: name, color: WorkoutTagColor(rawValue: color) ?? .default)
    }

    func setValue(_ tag: WorkoutTag) {
        name = tag.name
        color = tag.color.rawValue
    }
}

/// One tag on one run.
@Model
final class TagAssignmentRecord {
    #Unique<TagAssignmentRecord>([\.workoutID, \.tagID])

    struct Key: Hashable {
        let workoutID: UUID
        let tagID: UUID
    }

    var workoutID: UUID
    var tagID: UUID

    init(workoutID: UUID, tagID: UUID) {
        self.workoutID = workoutID
        self.tagID = tagID
    }

    var key: Key { Key(workoutID: workoutID, tagID: tagID) }
}

@Model
final class SmartCollectionRecord {
    @Attribute(.unique) var collectionID: UUID
    var position: Int
    var name: String
    /// `WorkoutLibrarySavedQuery` as JSON.
    var query: Data

    init(_ collection: WorkoutSmartCollection, position: Int) throws {
        collectionID = collection.id
        self.position = position
        name = collection.name
        query = try JSONEncoder().encode(collection.query)
    }

    func value() throws -> WorkoutSmartCollection {
        WorkoutSmartCollection(
            id: collectionID,
            name: name,
            query: try JSONDecoder().decode(WorkoutLibrarySavedQuery.self, from: query)
        )
    }

    func setValue(_ collection: WorkoutSmartCollection) throws {
        name = collection.name
        query = try JSONEncoder().encode(collection.query)
    }
}

@Model
final class RouteGroupRecord {
    @Attribute(.unique) var groupID: UUID
    var name: String?
    var derivedName: String?
    var pinnedRepresentativeWorkoutID: UUID?
    /// `WorkoutRouteGroupSummary` as JSON.
    var representativeSummary: Data?

    init(_ group: WorkoutRouteGroup) throws {
        groupID = group.id
        try setValue(group)
    }

    func value() throws -> WorkoutRouteGroup {
        WorkoutRouteGroup(
            id: groupID,
            name: name,
            pinnedRepresentativeWorkoutID: pinnedRepresentativeWorkoutID,
            representativeSummary: try representativeSummary.map {
                try JSONDecoder().decode(WorkoutRouteGroupSummary.self, from: $0)
            },
            derivedName: derivedName
        )
    }

    func setValue(_ group: WorkoutRouteGroup) throws {
        name = group.name
        derivedName = group.derivedName
        pinnedRepresentativeWorkoutID = group.pinnedRepresentativeWorkoutID
        representativeSummary = try group.representativeSummary.map { try JSONEncoder().encode($0) }
    }
}

/// The route group of one run. A run without a row has not been matched yet;
/// a row without a group is a run that belongs to none.
@Model
final class RouteGroupAssignmentRecord {
    @Attribute(.unique) var workoutID: UUID
    var groupID: UUID?
    var removedByUser: Bool

    init(_ assignment: WorkoutRouteGroupAssignment) {
        workoutID = assignment.workoutID
        groupID = assignment.groupID
        removedByUser = assignment.removedByUser
    }

    var value: WorkoutRouteGroupAssignment {
        WorkoutRouteGroupAssignment(workoutID: workoutID, groupID: groupID, removedByUser: removedByUser)
    }

    func setValue(_ assignment: WorkoutRouteGroupAssignment) {
        groupID = assignment.groupID
        removedByUser = assignment.removedByUser
    }
}

// MARK: - Run summary

extension RunRecord {
    /// Take over every value of `summary`; `workoutID` stays.
    func update(from summary: WorkoutSummary) throws {
        updateMetadata(from: summary.metadata)
        updateTotals(from: summary.summary)
        source = summary.source.rawValue
        hasRecordedLaps = summary.hasRecordedLaps
        pointCount = summary.pointCount
        firstPointID = summary.firstPointID
        lastPointID = summary.lastPointID
        firstPointTimestamp = summary.firstPointTimestamp
        let encoder = JSONEncoder()
        personalRecords = try summary.personalRecords.map { try encoder.encode($0) }
        importProvenance = try summary.importProvenance.map { try encoder.encode($0) }
        demElevationCorrection = try summary.demElevationCorrection.map { try encoder.encode($0) }
    }

    private func updateMetadata(from metadata: WorkoutMetadata) {
        name = metadata.name
        notes = metadata.notes
        activityType = metadata.activityType
        startDate = metadata.startDate
        endDate = metadata.endDate
        deviceName = metadata.deviceName
        recordedUTCOffsetSeconds = metadata.recordedUTCOffsetSeconds
    }

    private func updateTotals(from totals: RunSummary) {
        totalDistanceMeters = totals.totalDistanceMeters
        totalElapsedSeconds = totals.totalElapsedSeconds
        totalActiveSeconds = totals.totalActiveSeconds
        totalMovingSeconds = totals.totalMovingSeconds
        movingPaceSecondsPerKilometer = totals.movingPaceSecondsPerKilometer
        movingAverageSpeedMetersPerSecond = totals.movingAverageSpeedMetersPerSecond
        averagePaceSecondsPerKilometer = totals.averagePaceSecondsPerKilometer
        elapsedPaceSecondsPerKilometer = totals.elapsedPaceSecondsPerKilometer
        averageSpeedMetersPerSecond = totals.averageSpeedMetersPerSecond
        elapsedAverageSpeedMetersPerSecond = totals.elapsedAverageSpeedMetersPerSecond
        elevationGainMeters = totals.elevationGainMeters
        elevationLossMeters = totals.elevationLossMeters
        averageHeartRateBPM = totals.averageHeartRateBPM
        maxHeartRateBPM = totals.maxHeartRateBPM
        caloriesEstimate = totals.caloriesEstimate
        averagePowerWatts = totals.averagePowerWatts
        maxPowerWatts = totals.maxPowerWatts
        best20MinutePowerWatts = totals.best20MinutePowerWatts
        averageGroundContactTimeMilliseconds = totals.averageGroundContactTimeMilliseconds
        averageVerticalOscillationMillimeters = totals.averageVerticalOscillationMillimeters
        averageVerticalRatioPercent = totals.averageVerticalRatioPercent
        averageStanceTimeBalancePercent = totals.averageStanceTimeBalancePercent
        averageStepLengthMeters = totals.averageStepLengthMeters
        rawElevationGainMeters = totals.rawElevationGainMeters
        rawElevationLossMeters = totals.rawElevationLossMeters
        distanceProvenance = totals.distanceProvenance.rawValue
    }

    /// The run's summary. A structured value that cannot be decoded is left
    /// out and reported, so one damaged row does not hide the library.
    func summary() -> (summary: WorkoutSummary, isDamaged: Bool) {
        var isDamaged = false
        func decoded<Value: Decodable>(_ type: Value.Type, _ data: Data?) -> Value? {
            guard let data else { return nil }
            let value = try? JSONDecoder().decode(type, from: data)
            if value == nil { isDamaged = true }
            return value
        }
        let summary = WorkoutSummary(
            id: workoutID,
            metadata: metadata,
            source: WorkoutSource(rawValue: source) ?? .unknown,
            summary: totals,
            personalRecords: decoded(WorkoutPersonalRecords.self, personalRecords),
            importProvenance: decoded(WorkoutImportProvenance.self, importProvenance),
            demElevationCorrection: decoded(DEMElevationCorrection.self, demElevationCorrection),
            hasRecordedLaps: hasRecordedLaps,
            pointCount: pointCount,
            firstPointID: firstPointID,
            lastPointID: lastPointID,
            firstPointTimestamp: firstPointTimestamp
        )
        return (summary, isDamaged)
    }

    private var metadata: WorkoutMetadata {
        WorkoutMetadata(
            name: name,
            notes: notes,
            activityType: activityType,
            startDate: startDate,
            endDate: endDate,
            deviceName: deviceName,
            recordedUTCOffsetSeconds: recordedUTCOffsetSeconds
        )
    }

    private var totals: RunSummary {
        RunSummary(
            totalDistanceMeters: totalDistanceMeters,
            totalElapsedSeconds: totalElapsedSeconds,
            totalActiveSeconds: totalActiveSeconds,
            totalMovingSeconds: totalMovingSeconds,
            movingPaceSecondsPerKilometer: movingPaceSecondsPerKilometer,
            movingAverageSpeedMetersPerSecond: movingAverageSpeedMetersPerSecond,
            averagePaceSecondsPerKilometer: averagePaceSecondsPerKilometer,
            elapsedPaceSecondsPerKilometer: elapsedPaceSecondsPerKilometer,
            averageSpeedMetersPerSecond: averageSpeedMetersPerSecond,
            elapsedAverageSpeedMetersPerSecond: elapsedAverageSpeedMetersPerSecond,
            elevationGainMeters: elevationGainMeters,
            elevationLossMeters: elevationLossMeters,
            averageHeartRateBPM: averageHeartRateBPM,
            maxHeartRateBPM: maxHeartRateBPM,
            caloriesEstimate: caloriesEstimate,
            averagePowerWatts: averagePowerWatts,
            maxPowerWatts: maxPowerWatts,
            best20MinutePowerWatts: best20MinutePowerWatts,
            averageGroundContactTimeMilliseconds: averageGroundContactTimeMilliseconds,
            averageVerticalOscillationMillimeters: averageVerticalOscillationMillimeters,
            averageVerticalRatioPercent: averageVerticalRatioPercent,
            averageStanceTimeBalancePercent: averageStanceTimeBalancePercent,
            averageStepLengthMeters: averageStepLengthMeters,
            rawElevationGainMeters: rawElevationGainMeters,
            rawElevationLossMeters: rawElevationLossMeters,
            distanceProvenance: SummaryDistanceProvenance(rawValue: distanceProvenance) ?? .gpsDerived
        )
    }
}
