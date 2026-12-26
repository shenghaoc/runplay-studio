import MapKit
import SwiftUI
import RunPlayCore

/// Overview tab showing a map with route overlay as the default landing view.
///
/// The shared current-metrics panel, replay controls, and summary are provided
/// by the parent `WorkoutDetailView` below all tabs; this view focuses on the
/// map/route context only.
///
/// `currentPointIndex` is passed explicitly from the parent, which reads the
/// observable replay position, so the map marker tracks it at 30 fps and this
/// view needs no `ReplayController`.
///
/// Metric route coloring is owned by `mapViewModel` and must not rebuild on
/// every replay tick — only workout identity / analysis context updates should
/// refresh the view model.
struct OverviewView: View {
    let workout: RunWorkout
    let currentPointIndex: Int
    /// `ReplayController.seekCount` and the replay speed, for Follow Runner.
    var replaySeekCount = 0
    var playbackSpeed = 1.0
    var mapViewModel: WorkoutRouteMapViewModel?
    var displayMode: Binding<RouteMapDisplayMode> = .constant(.twoD)
    /// Cumulative-distance window emphasized on the route (personal-record
    /// navigation); `nil` draws no overlay.
    var highlightedRangeMeters: ClosedRange<Double>? = nil
    let announcementPolicy: AccessibilityAnnouncementPolicy

    /// Look Around belongs to this map: it ends when the map goes away or
    /// shows another run.
    @State private var lookAround: LookAroundModel<MKLookAroundScene>?

    var body: some View {
        if workout.hasRoute {
            MapReferenceView(
                routePoints: workout.routePoints,
                runID: workout.id,
                currentPointIndex: currentPointIndex,
                replaySeekCount: replaySeekCount,
                playbackSpeed: playbackSpeed,
                mapViewModel: mapViewModel,
                displayMode: displayMode,
                highlightedRangeMeters: highlightedRangeMeters,
                lookAround: lookAround
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                if lookAround == nil {
                    lookAround = LookAroundModel(source: .mapKit(), announcementPolicy: announcementPolicy)
                }
            }
            .onDisappear { lookAround?.close() }
            .onChange(of: workout.id) { _, _ in lookAround?.close() }
        } else {
            // A map with nothing to draw is a blank canvas, not an answer.
            ContentUnavailableView {
                Label(RouteLessNoticePresentation.mapTitle, systemImage: "location.slash")
            } description: {
                Text(RouteLessNoticePresentation.mapDetail(hasHeartRate: workout.hasHeartRateData))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
