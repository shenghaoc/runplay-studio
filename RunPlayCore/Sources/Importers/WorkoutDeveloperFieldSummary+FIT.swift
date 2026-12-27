import Foundation

/// Conversion from the decode-time report to the persisted snapshot model.
extension WorkoutDeveloperFieldSummary {

    /// Build the persisted summary; returns nil when the report is empty: no
    /// developer data and no native power or running dynamics.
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
        let fields = retainedFields(orderedStats, pointCount: max(1, report.totalPointCount))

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
            notes: nonDefaultScaleOrOffsetNote(orderedStats).map { [$0] } ?? []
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

    /// The retained fields up to the retention cap.
    private static func retainedFields(
        _ orderedStats: [FITDeveloperFieldReport.FieldStat], pointCount: Int
    ) -> [Field] {
        orderedStats.prefix(maximumRetainedFieldCount).map { stat in
            let status: FieldStatus
            switch stat.metric?.routePointKey {
            case .some: status = .mapped
            case .none where stat.metric != nil: status = .recognizedRetained
            case .none: status = .retained
            }
            return Field(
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
            )
        }
    }

    /// A non-default developer scale or offset is rare in the wild
    /// (nearly every field ships scale 1 / offset 0), which is exactly
    /// why it must be surfaced: either one makes the C++ SDK, which declines
    /// developer scale and offset, disagree with the Swift SDK's conversion
    /// this importer follows (see
    /// `FITDeveloperFieldResolver.physicalValue(of:description:)`). Scanned
    /// across every stat, not just the retained ones, so a field beyond the
    /// retention cap still gets flagged.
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
            ? coreLocalized("\(count) developer fields declare a non-default scale or offset (\(list) and \(remainder) more); decoded as raw / scale - offset, matching the Garmin Swift SDK.")
            : coreLocalized("\(count) developer fields declare a non-default scale or offset (\(list)); decoded as raw / scale - offset, matching the Garmin Swift SDK.")
    }
}
