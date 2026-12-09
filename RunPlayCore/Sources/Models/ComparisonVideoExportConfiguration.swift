import Foundation

/// User-facing configuration for two-workout comparison replay video export.
///
/// Sheet-local only — never persisted into application session state.
public struct ComparisonVideoExportConfiguration: Codable, Hashable, Sendable {
    public var duration: WorkoutVideoDuration
    public var appearance: PNGSummaryExportAppearance
    public var alignmentMode: ComparisonAlignmentMode

    public init(
        duration: WorkoutVideoDuration = .thirtySeconds,
        appearance: PNGSummaryExportAppearance = .light,
        alignmentMode: ComparisonAlignmentMode = .distance
    ) {
        self.duration = duration
        self.appearance = appearance
        self.alignmentMode = alignmentMode
    }
}

/// Comparison-domain kind used by the offline frame plan.
public enum ComparisonVideoDomain: String, Hashable, Sendable, Codable {
    case commonDistance
    case alignedProgress

    public var displayName: String {
        switch self {
        case .commonDistance: return coreLocalized("Common Distance")
        case .alignedProgress: return coreLocalized("Matched Route")
        }
    }
}

/// Progress phases for comparison-video preparation and encoding.
///
/// Reuses the single-workout phase vocabulary where possible and adds
/// alignment-specific states for the comparison sheet.
public enum ComparisonVideoExportPhase: String, Hashable, Sendable {
    case idle
    case preparingAlignment
    case alignmentUnavailable
    case preparingRoute
    case loadingMap
    case renderingPoster
    case awaitingDestination
    case encoding
    case cancelling
    case finalizing
    case completed
    case cancelled
    case failed

    /// Phases the single-workout export also has take its label; only the
    /// alignment phases and the two-route preparation have their own.
    public var displayName: String {
        switch self {
        case .idle: return WorkoutVideoExportPhase.idle.displayName
        case .preparingAlignment: return coreLocalized("Aligning routes")
        case .alignmentUnavailable: return coreLocalized("Route-Aware unavailable")
        case .preparingRoute: return coreLocalized("Preparing routes")
        case .loadingMap: return WorkoutVideoExportPhase.loadingMap.displayName
        case .renderingPoster: return WorkoutVideoExportPhase.renderingPoster.displayName
        case .awaitingDestination: return WorkoutVideoExportPhase.awaitingDestination.displayName
        case .encoding: return WorkoutVideoExportPhase.encoding.displayName
        case .cancelling: return WorkoutVideoExportPhase.cancelling.displayName
        case .finalizing: return WorkoutVideoExportPhase.finalizing.displayName
        case .completed: return WorkoutVideoExportPhase.completed.displayName
        case .cancelled: return WorkoutVideoExportPhase.cancelled.displayName
        case .failed: return WorkoutVideoExportPhase.failed.displayName
        }
    }
}

/// Structured errors for comparison video export.
public enum ComparisonVideoExportError: Error, LocalizedError, Sendable, Equatable {
    case ineligiblePair(String)
    case noUsableRoute
    case noCommonDistance
    case routeAwareUnavailable(RouteAlignmentUnavailableReason)
    case routeAwarePolicyMismatch
    case invalidConfiguration(String)
    case mapPreparationFailed(String)
    case encodingFailed(WorkoutVideoExportError)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .ineligiblePair(let detail):
            return detail
        case .noUsableRoute:
            return coreLocalized("One or both workouts have no usable GPS route for comparison video export.")
        case .noCommonDistance:
            return coreLocalized("These workouts have no positive common distance for Distance-aligned export.")
        case .routeAwareUnavailable(let reason):
            return reason.userFacingExplanation
        case .routeAwarePolicyMismatch:
            return coreLocalized("Route-Aware alignment is incompatible with the current alignment policy.")
        case .invalidConfiguration(let detail):
            return coreLocalized("Invalid comparison video configuration: \(detail)")
        case .mapPreparationFailed(let detail):
            return coreLocalized("Map preparation failed: \(detail)")
        case .encodingFailed(let error):
            return error.errorDescription
        case .cancelled:
            return coreLocalized("Comparison video export cancelled.")
        }
    }

    public var isCancellation: Bool {
        if case .cancelled = self { return true }
        if case .encodingFailed(let error) = self { return error.isCancellation }
        return false
    }
}

/// Portable eligibility for comparison video export (no MapKit).
public enum ComparisonVideoExportEligibility: Sendable {
    public struct Assessment: Equatable, Sendable {
        public let canExportDistance: Bool
        public let canExportRouteAware: Bool
        public let distanceUnavailableHelp: String?
        public let routeAwareUnavailableHelp: String?
        public let routeAwareUnavailableReason: RouteAlignmentUnavailableReason?

        public init(
            canExportDistance: Bool,
            canExportRouteAware: Bool,
            distanceUnavailableHelp: String?,
            routeAwareUnavailableHelp: String?,
            routeAwareUnavailableReason: RouteAlignmentUnavailableReason? = nil
        ) {
            self.canExportDistance = canExportDistance
            self.canExportRouteAware = canExportRouteAware
            self.distanceUnavailableHelp = distanceUnavailableHelp
            self.routeAwareUnavailableHelp = routeAwareUnavailableHelp
            self.routeAwareUnavailableReason = routeAwareUnavailableReason
        }
    }

    /// True when the workout has at least one coordinate usable for a route map.
    public static func hasUsableRoute(_ workout: RunWorkout) -> Bool {
        workout.routePoints.contains { point in
            GeoDistance.isValidCoordinate(lat: point.latitude, lon: point.longitude)
        }
    }

    public static func commonDistanceMeters(
        primaryContext: WorkoutAnalysisContext,
        comparisonContext: WorkoutAnalysisContext
    ) -> Double {
        min(
            primaryContext.timeline.totalDistanceMeters,
            comparisonContext.timeline.totalDistanceMeters
        )
    }

    /// Distance-mode eligibility for an ordered pair.
    public static func distanceAssessment(
        pair: ComparisonPair,
        primaryContext: WorkoutAnalysisContext,
        comparisonContext: WorkoutAnalysisContext
    ) -> Assessment {
        if pair.primary.id == pair.comparison.id {
            return Assessment(
                canExportDistance: false,
                canExportRouteAware: false,
                distanceUnavailableHelp: coreLocalized("Select two different workouts to export a comparison video."),
                routeAwareUnavailableHelp: coreLocalized("Select two different workouts to export a comparison video.")
            )
        }
        let primaryRoute = hasUsableRoute(pair.primary)
        let comparisonRoute = hasUsableRoute(pair.comparison)
        if !primaryRoute || !comparisonRoute {
            return Assessment(
                canExportDistance: false,
                canExportRouteAware: false,
                distanceUnavailableHelp:
                    coreLocalized("One or both workouts have no usable GPS route for comparison video export."),
                routeAwareUnavailableHelp:
                    coreLocalized("One or both workouts have no usable GPS route for comparison video export."),
                routeAwareUnavailableReason: .insufficientRouteData
            )
        }
        let common = commonDistanceMeters(
            primaryContext: primaryContext,
            comparisonContext: comparisonContext
        )
        if !(common.isFinite && common > 0) {
            return Assessment(
                canExportDistance: false,
                canExportRouteAware: false,
                distanceUnavailableHelp:
                    coreLocalized("These workouts have no positive common distance for Distance-aligned export."),
                routeAwareUnavailableHelp:
                    coreLocalized("These workouts have no positive common distance for Distance-aligned export.")
            )
        }
        return Assessment(
            canExportDistance: true,
            canExportRouteAware: false,
            distanceUnavailableHelp: nil,
            routeAwareUnavailableHelp: coreLocalized("Route-Aware alignment has not been prepared yet."),
            routeAwareUnavailableReason: nil
        )
    }

    /// Full Distance + Route-Aware assessment when a snapshot is available.
    public static func assessment(
        pair: ComparisonPair,
        primaryContext: WorkoutAnalysisContext,
        comparisonContext: WorkoutAnalysisContext,
        snapshot: RouteAlignmentSnapshot?,
        policy: RouteAlignmentPolicy = .default
    ) -> Assessment {
        let base = distanceAssessment(
            pair: pair,
            primaryContext: primaryContext,
            comparisonContext: comparisonContext
        )
        guard base.canExportDistance else { return base }

        guard let snapshot else {
            return base
        }

        if snapshot.policyVersion != policy.algorithmVersion {
            return Assessment(
                canExportDistance: true,
                canExportRouteAware: false,
                distanceUnavailableHelp: nil,
                routeAwareUnavailableHelp:
                    coreLocalized("Route-Aware alignment is incompatible with the current alignment policy."),
                routeAwareUnavailableReason: .algorithmFailure
            )
        }

        switch snapshot.availability {
        case .unavailable(let reason):
            return Assessment(
                canExportDistance: true,
                canExportRouteAware: false,
                distanceUnavailableHelp: nil,
                routeAwareUnavailableHelp: reason.userFacingExplanation,
                routeAwareUnavailableReason: reason
            )
        case .available:
            let aligned = snapshot.totalAlignedDistanceMeters
            let hasBlocks = !snapshot.blocks.isEmpty
            if aligned.isFinite, aligned > 0, hasBlocks {
                return Assessment(
                    canExportDistance: true,
                    canExportRouteAware: true,
                    distanceUnavailableHelp: nil,
                    routeAwareUnavailableHelp: nil,
                    routeAwareUnavailableReason: nil
                )
            }
            return Assessment(
                canExportDistance: true,
                canExportRouteAware: false,
                distanceUnavailableHelp: nil,
                routeAwareUnavailableHelp:
                    RouteAlignmentUnavailableReason.insufficientMatchedDistance.userFacingExplanation,
                routeAwareUnavailableReason: .insufficientMatchedDistance
            )
        }
    }

    public static func canExport(
        mode: ComparisonAlignmentMode,
        assessment: Assessment
    ) -> Bool {
        switch mode {
        case .distance: return assessment.canExportDistance
        case .routeAware: return assessment.canExportRouteAware
        }
    }
}
