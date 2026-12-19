import Foundation
import RunPlayCore

/// Conversion from the decode-time report to the persisted snapshot model.
extension WorkoutDeveloperFieldSummary {

    /// Build the persisted summary; returns nil when the report carries no
    /// developer data at all.
    static func make(from report: FITDeveloperFieldReport) -> WorkoutDeveloperFieldSummary? {
        guard !report.isEmpty else { return nil }

        let sources = report.sources.map { source in
            Source(
                developerDataIndex: Int(source.developerDataIndex),
                developerIDHex: source.developerIDHex,
                applicationIDHex: source.applicationIDHex,
                manufacturerID: source.manufacturerID.map(Int.init),
                applicationVersion: source.applicationVersion.map(Int.init)
            )
        }

        let orderedStats = orderedForRetention(report.fieldStats)
        var notes: [String] = []
        let fields = retainedFields(
            orderedStats, pointCount: max(1, report.totalPointCount), notes: &notes
        )
        if let note = nonDefaultScaleOrOffsetNote(orderedStats) {
            notes.append(note)
        }
        notes.append(contentsOf: skippedValueNotes(report))

        return WorkoutDeveloperFieldSummary(
            sources: sources,
            fields: fields,
            powerSourceDeveloperDataIndex: report.powerDeveloperDataIndex.map(Int.init),
            powerSourceIsNativeRecordField:
                report.nativeRecordPowerPointCount > 0
                && report.developerPowerPointCount == 0,
            dynamicsSourceIsNativeRecordField:
                report.nativeRecordDynamicsPointCount > 0
                && report.developerDynamicsPointCount == 0,
            notes: notes
        )
    }

    /// Mapped fields first so the fields the app understands are never the
    /// ones truncated; a stable (index, field number) order follows.
    private static func orderedForRetention(
        _ fieldStats: [FITDeveloperFieldReport.FieldStat]
    ) -> [FITDeveloperFieldReport.FieldStat] {
        fieldStats.sorted { lhs, rhs in
            let lhsMapped = lhs.metric?.routePointKey != nil
            let rhsMapped = rhs.metric?.routePointKey != nil
            if lhsMapped != rhsMapped {
                return lhsMapped
            }
            if lhs.developerDataIndex != rhs.developerDataIndex {
                return lhs.developerDataIndex < rhs.developerDataIndex
            }
            return lhs.fieldNumber < rhs.fieldNumber
        }
    }

    /// The retained fields up to the retention cap, noting the fields beyond
    /// it and each field that declares accumulation.
    private static func retainedFields(
        _ orderedStats: [FITDeveloperFieldReport.FieldStat], pointCount: Int, notes: inout [String]
    ) -> [Field] {
        var fields: [Field] = []
        fields.reserveCapacity(min(orderedStats.count, maximumRetainedFieldCount))

        for stat in orderedStats {
            guard fields.count < maximumRetainedFieldCount else {
                let omitted = orderedStats.count - fields.count
                notes.append(
                    platformLocalized("\(omitted) additional developer fields not retained (cap \(maximumRetainedFieldCount)).")
                )
                break
            }
            let status: FieldStatus
            switch stat.metric?.routePointKey {
            case .some: status = .mapped
            case .none where stat.metric != nil: status = .recognizedRetained
            case .none: status = .retained
            }
            fields.append(Field(
                fieldName: stat.fieldName,
                unit: stat.unit,
                baseType: stat.baseTypeName,
                scale: stat.scale,
                offset: stat.offset,
                developerDataIndex: Int(stat.developerDataIndex),
                mappedMetric: stat.metric?.routePointKey,
                status: status,
                sampleCount: stat.sampleCount,
                coverage: Double(stat.sampleCount) / Double(pointCount),
                minimum: stat.minimum,
                maximum: stat.maximum,
                mean: stat.mean
            ))
            if stat.declaresAccumulation {
                notes.append(
                    platformLocalized("\"\(stat.fieldName)\" declares accumulation; values were decoded as instantaneous samples.")
                )
            }
        }
        return fields
    }

    /// A non-default developer scale or offset is rare in the wild
    /// (nearly every field ships scale 1 / offset 0), which is exactly
    /// why it must be surfaced: a non-zero offset is the only case where
    /// the subtract-vs-add sign convention is observable, and a non-unit
    /// scale is the only case where the C++ SDK's hard-coded 1.0 (which
    /// declines developer scale/offset entirely) would disagree with the
    /// Swift SDK's applied conversion this importer follows. The first
    /// real file carrying either should make the assumption visible
    /// instead of silently decoding wrong. Scanned across every stat,
    /// not just the retained ones, so a field beyond the retention cap
    /// still gets flagged.
    private static func nonDefaultScaleOrOffsetNote(_ orderedStats: [FITDeveloperFieldReport.FieldStat]) -> String? {
        let nonDefaultFieldNames = orderedStats
            .filter { $0.offset != 0 || $0.scale != 1 }
            .map(\.fieldName)
        guard !nonDefaultFieldNames.isEmpty else { return nil }
        let named = nonDefaultFieldNames.prefix(maximumNamedOffsetFields)
        let remainder = nonDefaultFieldNames.count - named.count
        let list = named.map { "\"\($0)\"" }.joined(separator: ", ")
        let count = nonDefaultFieldNames.count
        return remainder > 0
            ? platformLocalized("\(count) developer fields declare a non-default scale or offset (\(list) and \(remainder) more); decoded as raw / scale - offset, matching the Garmin Swift SDK.")
            : platformLocalized("\(count) developer fields declare a non-default scale or offset (\(list)); decoded as raw / scale - offset, matching the Garmin Swift SDK.")
    }

    /// The notes for developer values and descriptions that were skipped or
    /// dropped.
    private static func skippedValueNotes(_ report: FITDeveloperFieldReport) -> [String] {
        var notes: [String] = []
        if report.missingDescriptionValueCount > 0 {
            notes.append(
                platformLocalized("\(report.missingDescriptionValueCount) developer field values skipped: no field_description message defined them.")
            )
        }
        if report.invalidValueCount > 0 {
            notes.append(
                platformLocalized("\(report.invalidValueCount) developer field values skipped: invalid or non-numeric.")
            )
        }
        if report.conflictingPowerValueCount > 0 {
            notes.append(
                platformLocalized("\(report.conflictingPowerValueCount) power values ignored: more than one developer source supplied power; the first was kept.")
            )
        }
        if report.droppedValueCount > 0 {
            notes.append(
                platformLocalized("\(report.droppedValueCount) developer field values dropped: retention limit reached.")
            )
        }
        if report.droppedDescriptionCount > 0 {
            notes.append(
                platformLocalized("\(report.droppedDescriptionCount) field_description messages dropped: description table limit reached.")
            )
        }
        return notes
    }
}
