import QuickLook
import SwiftUI
import RunPlayCore

/// Main detail view for a selected workout showing Apple Maps, charts, and summary.
struct WorkoutDetailView: View {
    let workout: RunWorkout
    @Bindable var appState: AppState
    private let replayController: ReplayController
    private let elevationCorrection: ElevationCorrectionModel

    /// Owns metric route map lines; must not rebuild on replay ticks.
    @State private var routeMapViewModel = WorkoutRouteMapViewModel()

    /// Replay announcements go through the app's one policy and announcer.
    private var announcementPolicy: AccessibilityAnnouncementPolicy {
        appState.announcementPolicy
    }
    /// Whole-library standing records held by this workout, recomputed only
    /// when the library's record windows change — never on replay ticks.
    @State private var standingRecordBadges: [StandingRecordBadge] = []
    /// How this workout's heart rate is charted. Derived from the workout, so it
    /// is recomputed only when the workout changes — never on replay ticks.
    @State private var heartRateChartPlan: HeartRateChartPlan = .none
    /// Derived from the route and its elevation, not on replay ticks.
    @State private var gradeAdjustedPaces = GradeAdjustedPaces()

    init(workout: RunWorkout, appState: AppState) {
        self.workout = workout
        _appState = Bindable(wrappedValue: appState)
        self.replayController = appState.replayController
        self.elevationCorrection = appState.elevationCorrection
    }

    enum ViewTab: String, CaseIterable, Identifiable {
        case overview = "Overview"
        case charts = "Charts"
        case splits = "Splits"
        case segments = "Segments"

        var id: String { rawValue }

        /// Display title; the raw value is the persisted session value.
        var title: String {
            switch self {
            case .overview: return studioLocalized("Overview")
            case .charts: return studioLocalized("Charts")
            case .splits: return studioLocalized("Splits")
            case .segments: return studioLocalized("Segments")
            }
        }
    }

    private var selectedTab: ViewTab {
        ViewTab(rawValue: appState.workoutDetailTabRaw) ?? .overview
    }

    private var selectedTabBinding: Binding<ViewTab> {
        Binding(
            get: { ViewTab(rawValue: appState.workoutDetailTabRaw) ?? .overview },
            set: {
                appState.workoutDetailTabRaw = $0.rawValue
            }
        )
    }

    private var mapDisplayModeBinding: Binding<RouteMapDisplayMode> {
        Binding(
            get: {
                RouteMapDisplayMode(rawValue: appState.workoutMapDisplayModeRaw) ?? .twoD
            },
            set: {
                appState.workoutMapDisplayModeRaw = $0.rawValue
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if !workout.hasRoute {
                gpsWarningBanner
            }
            if !workout.analysisWarnings.isEmpty {
                analysisWarningBanner
            }
            if let message = elevationCorrection.singleRunCorrectionMessage(for: workout.id) {
                elevationCorrectionResultBanner(message)
            }

            WorkoutHeaderView(
                workout: workout,
                elevationAvailable: appState.analysisContext(for: workout)
                    .elevationProfile.hasMeaningfulElevation
            )

            if !standingRecordBadges.isEmpty {
                StandingRecordsBadgesRow(badges: standingRecordBadges)
            }

            Divider()

            VStack(spacing: AppDesign.Spacing.large) {
                TabBarView(selectedTab: selectedTabBinding)
                mainContentArea
                    .layoutPriority(1)
                replayDock
            }
            .padding(AppDesign.Spacing.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppDesign.workspaceBackground, ignoresSafeAreaEdges: .all)
        .focusedSceneValue(\.workoutTabSelection, selectedTabBinding)
        .focusedSceneValue(\.elevationActions, elevationActions)
        .focusedSceneValue(\.replayActions, ReplayActions(
            isAvailable: { replayController.hasPlayableTimeline },
            togglePlayPause: {
                let wasPlaying = replayController.isPlaying
                replayController.togglePlayPause()
                if wasPlaying {
                    announcementPolicy.handle(.replayPaused)
                } else {
                    announcementPolicy.handle(.replayPlayed)
                }
            },
            seekBackward: { replayController.seekBySeconds(-5) },
            seekForward: { replayController.seekBySeconds(5) },
            stepBackward: { replayController.stepBackward() },
            stepForward: { replayController.stepForward() },
            slower: {
                let speed = replayController.slower()
                announcementPolicy.handle(
                    .speedChanged(label: ReplayState(playbackSpeed: speed).formattedSpeed)
                )
            },
            faster: {
                let speed = replayController.faster()
                announcementPolicy.handle(
                    .speedChanged(label: ReplayState(playbackSpeed: speed).formattedSpeed)
                )
            },
            restart: {
                replayController.restart()
                announcementPolicy.handle(.replayRestarted)
            }
        ))
        .onChange(of: replayController.isPlaying) { wasPlaying, isPlaying in
            // Announce reaching the end once when the engine auto-pauses.
            if wasPlaying, !isPlaying,
               replayController.state.totalDuration > 0,
               abs(replayController.state.currentTime - replayController.state.totalDuration) < 0.05 {
                announcementPolicy.handle(.replayReachedEnd)
            }
        }
        .onAppear {
            refreshRouteMapModel()
            refreshStandingRecordBadges()
            refreshHeartRateChartPlan()
            refreshGradeAdjustedPaces()
        }
        .onChange(of: appState.personalRecordsLibraryRevision) { _, _ in
            refreshStandingRecordBadges()
        }
        // Photos belong to library runs; a demo has none.
        .task(id: libraryPhotoWorkoutID) {
            await appState.runPhotos.show(workoutID: libraryPhotoWorkoutID)
        }
        .quickLookPreview(photoPreviewURL, in: appState.runPhotos.previewURLs)
        .onChange(of: workout.id) { _, _ in
            refreshRouteMapModel()
            refreshStandingRecordBadges()
            refreshHeartRateChartPlan()
            refreshGradeAdjustedPaces()
        }
        .onChange(of: workout.routePoints.count) { _, _ in
            refreshRouteMapModel()
            refreshHeartRateChartPlan()
            refreshGradeAdjustedPaces()
        }
        // An elevation correction changes the gradients and nothing else here.
        .onChange(of: workout.demElevationCorrection) { _, _ in
            refreshGradeAdjustedPaces()
        }
        .onDisappear {
            routeMapViewModel.cancel()
        }
    }

    private func refreshRouteMapModel() {
        routeMapViewModel.update(
            workout: workout,
            analysisContext: appState.analysisContext(for: workout)
        )
    }

    private func refreshGradeAdjustedPaces() {
        gradeAdjustedPaces = GradeAdjustedPaces(
            workout: workout, context: appState.analysisContext(for: workout)
        )
    }

    private func refreshHeartRateChartPlan() {
        heartRateChartPlan = HeartRateChartPlan.plan(for: workout)
    }

    /// The active record-window highlight, when it belongs to this workout.
    private var highlightedRangeMeters: ClosedRange<Double>? {
        guard let range = appState.highlightedWorkoutRange,
              range.workoutID == workout.id else {
            return nil
        }
        return range.startDistanceMeters...range.endDistanceMeters
    }

    /// Segment panel rows: the detected highlights plus any long record
    /// window this run actually attempted (1 mile and up). Windows shorter
    /// than that already appear as their own segment kinds; windows longer
    /// than the run are not attempted and never shown.
    private var segmentPanelHighlights: [SegmentHighlight] {
        let rows = appState.detectedSegments
            + LongRecordSegmentRow.rows(for: workout.personalRecords)
        return rows.sorted { $0.displayPriority < $1.displayPriority }
    }

    /// Whole-library standing records held by this workout. By design a run
    /// whose record was later beaten shows nothing here — its history lives
    /// in the Records workspace progression.
    private func refreshStandingRecordBadges() {
        standingRecordBadges = PersonalRecordsViewModel.standingBadges(
            forWorkoutID: workout.id,
            workouts: appState.workouts
        )
    }

    // MARK: - GPS Warning Banner

    private var gpsWarningBanner: some View {
        HStack(spacing: AppDesign.Spacing.small) {
            Image(systemName: "location.slash")
                .foregroundStyle(AppDesign.warmYellow)
            Text(RouteLessNoticePresentation.message(hasHeartRate: workout.hasHeartRateData))
                .font(AppDesign.Typography.secondary)
            Spacer()
        }
        .padding(.horizontal, AppDesign.Spacing.xLarge)
        .padding(.vertical, AppDesign.Spacing.small)
        .background(AppDesign.warmYellow.opacity(0.08))
    }

    private var analysisWarningBanner: some View {
        HStack(alignment: .top, spacing: AppDesign.Spacing.small) {
            Image(systemName: "waveform.path.ecg.rectangle")
                .foregroundStyle(AppDesign.warmYellow)
            VStack(alignment: .leading, spacing: 2) {
                Text("Analysis notes")
                    .font(AppDesign.Typography.secondary.weight(.semibold))
                ForEach(Array(workout.analysisWarnings.enumerated()), id: \.offset) { _, warning in
                    Text(warning.message)
                        .font(AppDesign.Typography.secondary)
                }
            }
            Spacer()
        }
        .padding(.horizontal, AppDesign.Spacing.xLarge)
        .padding(.vertical, AppDesign.Spacing.small)
        .background(AppDesign.warmYellow.opacity(0.08))
        .accessibilityElement(children: .combine)
    }

    /// The Workout menu's elevation commands. Their availability depends on the
    /// pass task, which is not observable, and a pass that corrects no run
    /// changes nothing else, so this reads the pass state to refresh the menu.
    var elevationActions: ElevationActions {
        _ = elevationCorrection.demCorrectionPassState
        return ElevationActions(
            canCorrect: { elevationCorrection.canCorrectElevation(of: workout) },
            correct: { Task { await elevationCorrection.correctElevation(of: workout) } },
            canChooseRecorded: { elevationCorrection.canChooseRecordedElevation(for: workout) },
            usesRecordedElevation: { elevationCorrection.usesRecordedElevation(workout) },
            setUsesRecordedElevation: { usesRecorded in
                Task { await elevationCorrection.setUsesRecordedElevation(usesRecorded, for: workout) }
            }
        )
    }

    /// The result of Workout ▸ Correct Elevation, in the same strip as the
    /// other detail banners, so it shows on every tab and can be dismissed.
    private func elevationCorrectionResultBanner(_ message: String) -> some View {
        HStack(spacing: AppDesign.Spacing.small) {
            Image(systemName: "mountain.2")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(message)
                .font(AppDesign.Typography.secondary)
            Spacer()
            Button {
                elevationCorrection.dismissSingleRunCorrectionStatus()
            } label: {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss elevation correction result")
        }
        .padding(.horizontal, AppDesign.Spacing.xLarge)
        .padding(.vertical, AppDesign.Spacing.small)
        .background(Color.secondary.opacity(0.08))
        .accessibilityElement(children: .contain)
    }

    // MARK: - Main Content

    /// The run's ID when its photos can be shown: only library runs have any.
    private var libraryPhotoWorkoutID: UUID? {
        appState.libraryWorkoutIDs.contains(workout.id) ? workout.id : nil
    }

    /// The photo that Quick Look shows. Closing Quick Look sets it to nil,
    /// and the model then removes its temporary copies.
    private var photoPreviewURL: Binding<URL?> {
        Binding(
            get: { appState.runPhotos.previewURL },
            set: { url in
                appState.runPhotos.previewURL = url
                appState.runPhotos.previewDidChange()
            }
        )
    }

    @ViewBuilder
    private var mainContentArea: some View {
        switch selectedTab {
        case .overview:
            OverviewView(
                workout: workout,
                currentPointIndex: replayController.state.currentPointIndex,
                mapViewModel: routeMapViewModel,
                displayMode: mapDisplayModeBinding,
                highlightedRangeMeters: highlightedRangeMeters,
                announcementPolicy: appState.announcementPolicy,
                photos: libraryPhotoWorkoutID == nil ? nil : appState.runPhotos
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: AppDesign.Radius.large))
        case .charts:
            let context = appState.analysisContext(for: workout)
            let elevationProfile = context.elevationProfile
            // The chart stack scrolls inside its own panel: its natural
            // height can exceed the minimum window, and the replay dock below
            // must stay on screen.
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    MetricsChartView(
                        routePoints: workout.routePoints,
                        elevationProfile: elevationProfile,
                        smoothedSpeed: context.smoothedSpeed,
                        summary: workout.summary,
                        currentMetrics: replayController.selectedMetrics,
                        onSeek: { distance in
                            replayController.pause()
                            replayController.seekToDistance(distance)
                        },
                        highlightedRangeMeters: highlightedRangeMeters,
                        elevationSource: ElevationSourceSummary(
                            workout: workout,
                            sourceCounts: elevationProfile.sourceCounts
                        ),
                        heartRate: heartRateChartPlan
                    )
                    .padding(.vertical, AppDesign.Spacing.large)

                    if workout.hasHeartRateData {
                        HeartRateZonesPanel(workout: workout, timeline: context.timeline)
                            .padding(.bottom, AppDesign.Spacing.large)
                    }

                    if workout.hasPowerData || workout.developerFieldSummary != nil {
                        RunningDynamicsPanel(workout: workout)
                            .padding(.bottom, AppDesign.Spacing.large)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .panelBackground()
        case .splits:
            SplitTableView(
                splits: workout.splits,
                recordedLaps: workout.recordedLaps,
                hasRoute: workout.hasRoute,
                gradeAdjustedPaces: gradeAdjustedPaces,
                currentSplitIndex: replayController.selectedMetrics.splitIndex,
                currentRecordedLapIndex: replayController.selectedMetrics.recordedLapIndex,
                onSeekToRecordedLap: { lap in
                    seekToRecordedLap(lap)
                }
            )
            .padding(AppDesign.Spacing.xLarge)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .panelBackground()
        case .segments:
            SegmentHighlightsPanel(
                segments: segmentPanelHighlights,
                selectedSegment: $appState.selectedSegment,
                onSelect: { segment in
                    seekToSegment(segment)
                },
                onClear: {}
            )
            .padding(AppDesign.Spacing.xLarge)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .panelBackground()
        }
    }

    // MARK: - Replay Dock

    // The side-by-side dock is chosen only when the metrics panel at its own
    // width and the controls fit together, so it sizes to the panel's labels in
    // the active language instead of to a share picked for English.
    // Otherwise the dock stacks, and the panel gets the full row. The panel is
    // fixed at its ideal width beside the controls, so `HStack` cannot offer it
    // less than it needs: the controls would overflow and widen the whole detail
    // view past the window, clipping the Splits table's first and last columns
    // at the 720 pt window minimum.
    private var replayDock: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: AppDesign.Spacing.xxLarge) {
                currentMetricsPanel
                    .fixedSize(horizontal: true, vertical: false)

                Divider()
                    .frame(height: 48)

                ReplayControlsView(controller: replayController)
                    .frame(maxWidth: .infinity)
            }

            VStack(alignment: .leading, spacing: AppDesign.Spacing.medium) {
                scrollingMetricsPanel

                ReplayControlsView(controller: replayController)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, AppDesign.Spacing.xLarge)
        .padding(.vertical, AppDesign.Spacing.medium)
        .panelBackground()
        .fixedSize(horizontal: false, vertical: true)
    }

    // Compressing the panel wraps its labels one letter per line ("Moving"
    // does at a 1200 pt window), so below its ideal width it scrolls instead.
    private var scrollingMetricsPanel: some View {
        ViewThatFits(in: .horizontal) {
            currentMetricsPanel
            ScrollView(.horizontal) {
                currentMetricsPanel
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var currentMetricsPanel: some View {
        CurrentMetricsPanel(
            metrics: replayController.selectedMetrics,
            hasHeartRate: workout.hasHeartRateData,
            hasCadence: workout.hasCadenceData,
            hasPower: workout.hasPowerData
        )
    }

    private func seekToSegment(_ segment: SegmentHighlight) {
        replayController.seekToDistance(segment.startDistanceMeters)
    }

    private func seekToRecordedLap(_ lap: RecordedLap) {
        replayController.pause()
        replayController.seekToTime(lap.startElapsedSeconds)
    }

}

// MARK: - Extracted Static Subviews

/// Restrained, factual record chips shown under the workout header when this
/// run currently holds a whole-library record. Analytical styling only —
/// semantic metric colors, monospaced digits, no trophy art or exclamations.
private struct StandingRecordsBadgesRow: View {
    let badges: [StandingRecordBadge]

    // A chip's text never wraps: squeezed into the detail column at the 720 pt
    // window minimum, titles would break one letter per line and the row would
    // grow tall enough to leave the Splits table no height at all. Chips that
    // do not fit move to further rows; a scroll view would hide their values.
    var body: some View {
        // Every chips-per-row count is tried, widest first, so nine chips
        // that fit two to a row take five rows, not nine.
        ViewThatFits(in: .horizontal) {
            ForEach(Array(stride(from: max(badges.count, 1), through: 1, by: -1)), id: \.self) { perRow in
                chipRows(perRow: perRow)
            }
        }
        .padding(.horizontal, AppDesign.Spacing.xxLarge)
        .padding(.bottom, AppDesign.Spacing.medium)
    }

    /// The chips in order, `perRow` to a row.
    private func chipRows(perRow: Int) -> some View {
        let rows = stride(from: 0, to: badges.count, by: perRow).map {
            Array(badges[$0..<min($0 + perRow, badges.count)])
        }
        return VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
            ForEach(rows.indices, id: \.self) { index in
                HStack(spacing: AppDesign.Spacing.medium) {
                    chips(rows[index])
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func chips(_ badges: [StandingRecordBadge]) -> some View {
        ForEach(badges) { badge in
            HStack(spacing: AppDesign.Spacing.xxSmall) {
                Image(systemName: "stopwatch")
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Text("\(badge.category.displayName)")
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(.secondary)
                Text(badge.valueText)
                    .font(AppDesign.Typography.compactLabel.weight(.semibold).monospacedDigit())
            }
            .fixedSize()
            .padding(.horizontal, AppDesign.Spacing.medium)
            .padding(.vertical, AppDesign.Spacing.xxSmall)
            .background(AppDesign.panelBackground)
            .clipShape(Capsule())
            .help("This run currently holds the whole-library \(badge.category.displayName.lowercased()) record. Runs whose records were later beaten show no badge; their history is in the Records workspace.")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(badge.category.displayName) record")
            .accessibilityValue(badge.valueText)
        }
    }
}

/// Workout metrics header — isolated from replay controller so SwiftUI skips
/// diffing this sub-tree during 30fps playback ticks.
private struct WorkoutHeaderView: View {
    let workout: RunWorkout
    let elevationAvailable: Bool

    // The metric row has a hard minimum of roughly 750 pt (each metric keeps
    // 72 pt or its value's width, with 24 pt gaps). The window's minimum is
    // 720 pt, which leaves about 470 pt of detail column beside the sidebar,
    // and a row that cannot shrink would widen the whole detail view past the
    // column: the overflow is clipped on both edges, taking the Splits
    // table's first and last columns with it. When the row does not fit, the
    // metrics scroll instead, so every summary value stays reachable.
    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: AppDesign.Spacing.xxxLarge) {
                    // `ViewThatFits` measures ideal widths. The full name and
                    // every label on one line do not fit the default 1200 pt
                    // window, so here both report the least they need: the name
                    // truncates and the labels wrap.
                    title(maxWidth: 260)
                        .frame(idealWidth: Self.titleMinimumWidth)
                    Spacer(minLength: AppDesign.Spacing.xLarge)
                    metrics(labelsWrap: true)
                }
                HStack(alignment: .center, spacing: AppDesign.Spacing.xLarge) {
                    title(maxWidth: 160)
                    ScrollView(.horizontal) {
                        metrics(labelsWrap: false)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            // A distance the source reported, not one measured along a route,
            // says so. A GPS-derived distance needs no caption.
            if let provenance = DistanceProvenancePresentation.label(for: workout) {
                HStack(spacing: AppDesign.Spacing.xSmall) {
                    Image(systemName: "location.slash")
                        .accessibilityHidden(true)
                    Text(provenance)
                }
                .font(AppDesign.Typography.compactLabel)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, AppDesign.Spacing.xxLarge)
        .padding(.vertical, AppDesign.Spacing.large)
        .background(AppDesign.panelBackground)
    }

    private static let metricMinimumWidth: CGFloat = 72
    /// Room left for a truncated name, roughly "Morning…".
    private static let titleMinimumWidth: CGFloat = 96

    private func title(maxWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.xSmall) {
            Text("WORKOUT")
                .font(.caption2.weight(.semibold))
                .tracking(1.2)
                .foregroundStyle(.tertiary)
            Text(workout.displayName)
                .font(AppDesign.Typography.heading2)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: maxWidth, alignment: .leading)
        // The name takes its width before the metrics shrink toward their
        // minimum, so it truncates last.
        .layoutPriority(1)
        .help(workout.displayName)
    }

    private func metrics(labelsWrap: Bool) -> some View {
        // A label that wraps must not lift its value out of the row.
        HStack(alignment: .top, spacing: AppDesign.Spacing.xxxLarge) {
            headerMetric(
                studioLocalized("Distance"),
                workout.summary.formattedDistance,
                AppDesign.MetricColor.distance,
                help: DistanceProvenancePresentation.distanceHelp(for: workout),
                labelsWrap: labelsWrap
            )
            headerMetric(
                studioLocalized("Elapsed"),
                workout.summary.formattedElapsed,
                AppDesign.MetricColor.duration,
                help: studioLocalized("Elapsed time includes pauses and recording gaps."),
                labelsWrap: labelsWrap
            )
            headerMetric(
                studioLocalized("Active"),
                workout.summary.formattedActive,
                AppDesign.MetricColor.duration,
                help: studioLocalized("Active time excludes recording gaps between route segments."),
                labelsWrap: labelsWrap
            )
            headerMetric(
                studioLocalized("Moving (est.)"),
                workout.summary.formattedMoving,
                AppDesign.MetricColor.duration,
                help: studioLocalized("Estimated moving time. Uncertain active intervals count as moving."),
                labelsWrap: labelsWrap
            )
            headerMetric(
                studioLocalized("Moving Pace (est.)"),
                workout.summary.formattedMovingPace,
                AppDesign.MetricColor.pace,
                help: studioLocalized("Estimated pace while moving. The canonical Pace remains active-time based."),
                labelsWrap: labelsWrap
            )
            headerMetric(
                studioLocalized("Pace"),
                workout.summary.formattedPace,
                AppDesign.MetricColor.pace,
                help: studioLocalized("Pace uses active time and excludes recording gaps."),
                labelsWrap: labelsWrap
            )
            headerMetric(
                String(
                    localized: "workout.header.elevation_gain",
                    defaultValue: "Elevation",
                    bundle: .main,
                    comment: "Header metric: the run's total elevation gain"
                ),
                elevationAvailable
                    ? DisplayFormatter.formatElevation(workout.summary.elevationGainMeters)
                    : "—",
                AppDesign.MetricColor.elevation,
                help: elevationAvailable
                    ? studioLocalized("Corrected, threshold-confirmed elevation gain.")
                    : studioLocalized("Elevation analysis is unavailable for this workout."),
                labelsWrap: labelsWrap
            )
            if let heartRate = AverageHeartRateDisplay.value(for: workout.summary) {
                headerMetric(
                    studioLocalized("Avg HR"),
                    DisplayFormatter.formatHeartRate(heartRate),
                    AppDesign.MetricColor.heartRate,
                    help: studioLocalized("Average recorded heart rate."),
                    labelsWrap: labelsWrap
                )
            }
        }
    }

    private func headerMetric(_ label: String, _ value: String, _ color: Color, help: String, labelsWrap: Bool) -> some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.xxSmall) {
            Text(value)
                .font(AppDesign.Typography.metricLarge.monospacedDigit())
                .fixedSize()
                .foregroundStyle(color)
            Text(label)
                .font(AppDesign.Typography.compactLabel)
                .foregroundStyle(.tertiary)
                .frame(idealWidth: labelsWrap ? 0 : nil, alignment: .leading)
        }
        .frame(minWidth: Self.metricMinimumWidth, alignment: .leading)
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityHint(help)
    }
}

/// Tab bar with contextual help — isolated from replay controller so SwiftUI
/// skips diffing this sub-tree during 30fps playback ticks.
private struct TabBarView: View {
    @Binding var selectedTab: WorkoutDetailView.ViewTab

    var body: some View {
        HStack {
            Picker("View", selection: $selectedTab) {
                ForEach(WorkoutDetailView.ViewTab.allCases) { tab in
                    Text(tab.title)
                        .tag(tab)
                        .help(tab == .overview
                              ? "Map and route visualization (⌘1)"
                              : tab == .charts
                              ? "Pace, HR, and elevation charts (⌘2)"
                              : tab == .splits
                              ? "Kilometer split table (⌘3)"
                              : "Auto-detected segments (⌘4)")
                }
            }
            .pickerStyle(.tabs)
            // The tabs name themselves; a visible "View" label also comes and
            // goes between selections, which shifts the row.
            .labelsHidden()

            Spacer()
        }
        // The window subtitle describes the selected tab; beside the tabs the
        // grey text would read as a disabled button.
        .navigationSubtitle(tabContext)
    }

    private var tabContext: String {
        switch selectedTab {
        case .overview: return studioLocalized("Route replay")
        case .charts: return studioLocalized("Use Jump to distance or chart accessibility actions to seek")
        case .splits: return studioLocalized("Kilometer breakdown")
        case .segments: return studioLocalized("Detected highlights")
        }
    }
}
