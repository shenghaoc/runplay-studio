import Foundation
import RunPlayCore

/// What happened to the photos of one "add photos" action.
nonisolated struct RunPhotoImportOutcome: Equatable, Sendable {
    /// Photos now on the route.
    var addedCount = 0
    /// Photos with no place on the route, by reason.
    var notPlaced: [RunPhotoPlacer.Failure: Int] = [:]
    /// Items that could not be read as an image.
    var unreadableCount = 0
    /// Set when the library could not save the photos.
    var saveError: String?

    var notPlacedCount: Int { notPlaced.values.reduce(0, +) }
    var isEmpty: Bool { addedCount == 0 && notPlacedCount == 0 && unreadableCount == 0 && saveError == nil }

    /// Whether the user has to be told: all photos placed needs no message.
    var needsNotice: Bool { notPlacedCount > 0 || unreadableCount > 0 || saveError != nil }

    /// The reasons in a fixed order, so the message does not change between
    /// two equal outcomes.
    private static let reasonOrder: [RunPhotoPlacer.Failure] = [
        .noLocationOrTime, .farFromRouteAndOutsideRunTime, .farFromRoute,
        .outsideRunTime, .timeZoneUnknown, .noRoute,
    ]

    var title: String {
        if saveError != nil { return studioLocalized("Photos Not Added") }
        if addedCount == 0 { return studioLocalized("No Photos Added") }
        return studioLocalized("\(addedCount) photos added")
    }

    var message: String {
        var lines: [String] = []
        if let saveError { lines.append(saveError) }
        for reason in Self.reasonOrder {
            guard let count = notPlaced[reason], count > 0 else { continue }
            lines.append(Self.line(for: reason, count: count))
        }
        if unreadableCount > 0 {
            lines.append(studioLocalized("\(unreadableCount) items could not be read as images."))
        }
        if notPlacedCount > 0 {
            lines.append(studioLocalized("A photo is placed only by its own GPS position or capture time."))
        }
        return lines.joined(separator: "\n")
    }

    private static func line(for reason: RunPhotoPlacer.Failure, count: Int) -> String {
        switch reason {
        case .noLocationOrTime:
            return studioLocalized("\(count) photos have no GPS position and no capture time.")
        case .farFromRouteAndOutsideRunTime:
            return studioLocalized("\(count) photos were taken away from the route and not during the run.")
        case .farFromRoute:
            return studioLocalized("\(count) photos were taken away from the route and have no usable capture time.")
        case .outsideRunTime:
            return studioLocalized("\(count) photos have no GPS position and were not taken during the run.")
        case .timeZoneUnknown:
            return studioLocalized("\(count) photos have no GPS position, and their capture time has no time zone.")
        case .noRoute:
            return studioLocalized("\(count) photos cannot be placed because the run has no route.")
        }
    }
}
