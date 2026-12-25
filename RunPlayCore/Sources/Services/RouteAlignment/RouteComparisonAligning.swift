import Foundation

/// Aligns two workouts by route shape.
public protocol RouteComparisonAligning: Sendable {
    /// Aligns `comparison` to `primary`.
    ///
    /// Cancellation and expected failures are results, not errors: when
    /// `isCancelled` reports cancellation, or the routes cannot be aligned,
    /// the method returns a snapshot whose `availability` is
    /// `.unavailable` with the reason (`.cancelled` for cancellation). A
    /// thrown error is an unexpected failure.
    func align(
        primary: RunWorkout,
        comparison: RunWorkout,
        primaryContext: WorkoutAnalysisContext,
        comparisonContext: WorkoutAnalysisContext,
        policy: RouteAlignmentPolicy,
        isCancelled: @Sendable () -> Bool
    ) throws -> RouteAlignmentSnapshot
}

/// Thrown inside the aligner when `isCancelled` reports cancellation; `align`
/// returns it as `.unavailable(.cancelled)`.
struct RouteAlignmentCancellation: Error, Equatable, Sendable {}
