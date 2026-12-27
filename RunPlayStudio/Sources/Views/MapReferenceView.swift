import CoreLocation
import MapKit
import RunPlayCore
import SwiftUI

/// Displays a route on one Apple Maps surface with an in-map 2D/3D control
/// and optional metric route coloring for the single-workout map.
///
/// Comparison and heatmap maps use other views and must not pass a metric
/// view model here.
struct MapReferenceView: View {
    let routePoints: [RoutePoint]
    /// The run that the route belongs to, where the map shows one run.
    /// Follow Runner ends when it changes.
    var runID: UUID?
    /// Replay's point; nil on a map without replay.
    var currentPointIndex: Int?
    /// `ReplayController.seekCount` and the replay speed, for Follow Runner.
    var replaySeekCount = 0
    var playbackSpeed = 1.0
    var showAnnotations: Bool = true
    /// When non-nil, drives metric route coloring. Solid primary color otherwise.
    var mapViewModel: WorkoutRouteMapViewModel?
    /// Optional cumulative-distance window emphasized on the route
    /// (personal-record navigation). Highlight lines are cached so replay
    /// ticks never re-slice route points.
    var highlightedRangeMeters: ClosedRange<Double>? = nil
    /// When non-nil, the map has a Look Around button for replay's point.
    var lookAround: LookAroundModel<MKLookAroundScene>?

    @AppStorage("routeColorMode") private var storedColorModeRaw: String = WorkoutRouteColorMode.solid.rawValue
    @AppStorage(RouteMapStyleChoice.storageKey) private var storedMapStyleRaw = RouteMapStyleChoice.standard.rawValue
    /// Follow Runner. It ends when the user moves the map, fits the route or
    /// opens another run, and starts again only from its control.
    @State private var isFollowingRunner = false
    @State private var followCamera = RunnerFollowCamera()
    @State private var followTarget: RunnerFollowTarget?
    @Binding private var displayMode: RouteMapDisplayMode
    @State private var fitRequest = 0
    @State private var presentationRequest = 0
    @State private var highlightLines: [RouteMapLine] = []
    @State private var appliedHighlightKey: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        routePoints: [RoutePoint],
        runID: UUID? = nil,
        currentPointIndex: Int? = nil,
        replaySeekCount: Int = 0,
        playbackSpeed: Double = 1,
        showAnnotations: Bool = true,
        mapViewModel: WorkoutRouteMapViewModel? = nil,
        displayMode: Binding<RouteMapDisplayMode> = .constant(.twoD),
        highlightedRangeMeters: ClosedRange<Double>? = nil,
        lookAround: LookAroundModel<MKLookAroundScene>? = nil
    ) {
        self.routePoints = routePoints
        self.runID = runID
        self.currentPointIndex = currentPointIndex
        self.replaySeekCount = replaySeekCount
        self.playbackSpeed = playbackSpeed
        self.showAnnotations = showAnnotations
        self.mapViewModel = mapViewModel
        self._displayMode = displayMode
        self.highlightedRangeMeters = highlightedRangeMeters
        self.lookAround = lookAround
    }

    private var currentDistanceMeters: Double? {
        guard let currentPointIndex, routePoints.indices.contains(currentPointIndex) else { return nil }
        return routePoints[currentPointIndex].distanceFromStartMeters
    }

    private var currentPoint: RoutePoint? {
        guard let currentPointIndex, routePoints.indices.contains(currentPointIndex) else { return nil }
        return routePoints[currentPointIndex]
    }

    /// Called only by the Look Around button: replay never requests a scene.
    private func lookAroundAtCurrentPoint() {
        guard let point = currentPoint else { return }
        let distance = DisplayFormatter.formatDistanceKm(point.distanceFromStartMeters)
        lookAround?.look(
            at: CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude),
            placeLabel: studioLocalized("Look Around at \(distance)")
        )
    }

    /// Called only by the Open in Maps button and menu command.
    private func openCurrentPointInMaps() {
        guard let point = currentPoint else { return }
        MapsOpener().show(point)
    }

    private func setFollowingRunner(_ isOn: Bool) {
        isFollowingRunner = isOn
        followCamera.reset()
        followTarget = nil
        updateFollowTarget()
    }

    /// Runs on every replay tick. `RunnerFollowCamera` lets only a few
    /// targets a second through, so the map camera does not move per tick.
    private func updateFollowTarget() {
        guard isFollowingRunner, let currentPointIndex else { return }
        if let target = followCamera.target(
            points: routePoints,
            index: currentPointIndex,
            now: .now,
            seekCount: replaySeekCount,
            playbackSpeed: playbackSpeed
        ) {
            followTarget = target
        }
    }

    private var mapStyle: RouteMapStyleChoice {
        RouteMapStyleChoice(rawValue: storedMapStyleRaw) ?? .standard
    }

    private var routeSummary: RouteAccessibilitySummary {
        let presentation = mapViewModel?.presentation
        let modeName = presentation?.effectiveMode.displayName ?? preferredMode.displayName
        let coverage = presentation?.profile?.validCoverageFraction
        return RouteAccessibilitySummary.make(
            routePoints: routePoints,
            currentDistanceMeters: currentDistanceMeters,
            colorModeName: modeName,
            coverageFraction: coverage
        )
    }

    private var preferredMode: WorkoutRouteColorMode {
        WorkoutRouteColorMode(rawValue: storedColorModeRaw) ?? .solid
    }

    private var routes: [RouteMapLine] {
        var lines: [RouteMapLine]
        if let presentation = mapViewModel?.presentation, !presentation.lines.isEmpty {
            lines = presentation.lines
        } else {
            lines = RouteMapContent.segmentedRoutes(idPrefix: "route", points: routePoints, style: .primary)
        }
        lines.append(contentsOf: highlightLines)
        return lines
    }

    var markers: [RouteMapMarker] {
        guard showAnnotations else { return [] }
        var markers = RouteMapContent.endpointMarkers(points: routePoints, idPrefix: "route")
        if let currentPointIndex,
           let current = RouteMapContent.currentMarker(points: routePoints, index: currentPointIndex) {
            markers.append(current)
        }
        return markers
    }

    var body: some View {
        RouteMapCanvas(
            displayMode: $displayMode,
            routes: routes,
            markers: markers,
            fitRequest: fitRequest,
            presentationRequest: presentationRequest,
            controlBottomInset: legendBottomInset,
            animateCamera: !reduceMotion,
            followTarget: followTarget,
            onUserCameraChange: {
                if isFollowingRunner {
                    setFollowingRunner(false)
                }
            }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Workout route map")
        .accessibilityValue(routeSummary.spokenSummary)
        .overlay(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
                HStack(spacing: AppDesign.Spacing.small) {
                    if mapViewModel != nil {
                        routeColorControl
                    }
                    mapStyleControl
                }
                if currentPoint != nil {
                    followRunnerControl
                }
            }
            .padding()
        }
        .overlay(alignment: .topTrailing) {
            if currentPoint != nil {
                // One above the other: beside each other they reach the
                // controls on the left at the minimum window.
                VStack(alignment: .trailing, spacing: AppDesign.Spacing.small) {
                    openInMapsControl
                    if let lookAround {
                        LookAroundControl(model: lookAround) { lookAroundAtCurrentPoint() }
                    }
                }
                .padding()
            }
        }
        .overlay(alignment: .bottomLeading) {
            if mapViewModel != nil {
                // Above Apple's logo and Legal link, which must stay visible.
                metricLegendOverlay
                    .padding()
                    .padding(.bottom, 12)
            }
        }
        .focusedSceneValue(\.mapActions, MapActions(
            isAvailable: { !routePoints.isEmpty },
            fit: {
                setFollowingRunner(false)
                fitRequest += 1
            },
            togglePresentation: {
                displayMode = displayMode == .threeD ? .twoD : .threeD
                presentationRequest += 1
            },
            canTogglePresentation: { !routePoints.isEmpty },
            canFollowRunner: { currentPoint != nil },
            isFollowingRunner: { isFollowingRunner },
            setFollowingRunner: { setFollowingRunner($0) },
            canOpenInMaps: { currentPoint != nil },
            openInMaps: { openCurrentPointInMaps() },
            supportsRouteColor: { mapViewModel != nil },
            routeColorMode: { preferredMode },
            canSelectRouteColor: { $0.isSelectable(in: mapViewModel?.availability) },
            selectRouteColor: { selectRouteColor($0) }
        ))
        .onAppear {
            syncPreferredMode()
            syncHighlightLines()
        }
        .onChange(of: storedColorModeRaw) { _, _ in
            syncPreferredMode()
        }
        .onChange(of: highlightedRangeMeters) { _, _ in
            syncHighlightLines()
        }
        .onChange(of: routePoints.count) { _, _ in
            syncHighlightLines()
        }
        // Not the point count: two runs can have the same number of points.
        .onChange(of: runID) { _, _ in
            setFollowingRunner(false)
        }
        .onChange(of: currentPointIndex) { _, _ in
            updateFollowTarget()
        }
        // A seek can stay on the same point, which playback may have reached
        // without giving the camera a target.
        .onChange(of: replaySeekCount) { _, _ in
            updateFollowTarget()
        }
        // The end of a drag. The camera value holds the newest point; this
        // closure's own `currentPointIndex` is the one from when it started.
        .task(id: followCamera.heldUntil) {
            guard let due = followCamera.heldUntil,
                  (try? await Task.sleep(until: due, clock: .continuous)) != nil,
                  let target = followCamera.heldTarget(points: routePoints, now: .now) else { return }
            followTarget = target
        }
    }

    /// Re-slices the highlight overlay only when the window or route payload
    /// changes; the 30 fps replay ticks never pay for it.
    private func syncHighlightLines() {
        let key = [
            highlightedRangeMeters.map { "\($0.lowerBound)-\($0.upperBound)" } ?? "none",
            "\(routePoints.count)"
        ].joined(separator: "|")
        guard key != appliedHighlightKey else { return }
        appliedHighlightKey = key
        guard let range = highlightedRangeMeters else {
            highlightLines = []
            return
        }
        highlightLines = RouteMapContent.highlightedRangeLines(
            idPrefix: "route",
            points: routePoints,
            startDistanceMeters: range.lowerBound,
            endDistanceMeters: range.upperBound
        )
    }

    private var legendBottomInset: CGFloat {
        guard mapViewModel != nil else { return 0 }
        if mapViewModel?.presentation?.effectiveMode == .solid || mapViewModel?.presentation?.effectiveMode == nil {
            return mapViewModel?.isBuilding == true ? 36 : 8
        }
        return 96
    }


    /// Icon of the Route Color pull-down, drawn through `DecorativeMenuSymbol`.
    nonisolated static let routeColorSymbolName = "paintpalette"

    private var routeColorControl: some View {
        HStack(spacing: AppDesign.Spacing.small) {
            Menu {
                ForEach(WorkoutRouteColorMode.allCases, id: \.self) { mode in
                    let available = mode.isSelectable(in: mapViewModel?.availability)
                    let modeHelp = routeColorModeHelp(mode, available: available)
                    // A Toggle, not a Button with a checkmark image: a macOS
                    // menu flattens an HStack label to its first Text and
                    // drops the image, but draws a Toggle row's check mark
                    // itself and exposes it as the item's AX mark character.
                    Toggle(isOn: mode.menuCheck(
                        selectedMode: { preferredMode },
                        select: { selectRouteColor($0) }
                    )) {
                        if !available {
                            Text("\(mode.displayName) — Unavailable")
                        } else {
                            Text(mode.displayName)
                        }
                    }
                    .disabled(!available)
                    .help(modeHelp)
                    .accessibilityHint(modeHelp)
                }
            } label: {
                // The accessibility label below repeats this title, but any
                // label override puts the symbol's generated name ("Paint
                // palette") in the Item Chooser entry.
                Label {
                    Text(studioLocalized("Route Color"))
                } icon: {
                    DecorativeMenuSymbol.image(systemName: Self.routeColorSymbolName)
                }
                .font(AppDesign.Typography.compactMetric)
            }
            .menuStyle(.borderlessButton)
            .padding(.horizontal, AppDesign.Spacing.medium)
            .padding(.vertical, AppDesign.Spacing.small)
            .background(.regularMaterial)
            .clipShape(Capsule())
            .help(studioLocalized("Color the route by solid, relative pace, heart rate, power, or corrected elevation"))
            .accessibilityLabel(studioLocalized("Route Color"))
            .accessibilityValue(preferredMode.displayName)
            .accessibilityHint(studioLocalized("Choose how the workout route is colored on the map"))

            if mapViewModel?.isBuilding == true {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(studioLocalized("Updating route colors"))
            }
        }
    }

    /// Icon of the Map Style pull-down, drawn through `DecorativeMenuSymbol`.
    nonisolated static let mapStyleSymbolName = "map"
    nonisolated static let followRunnerSymbolName = "location.north.line"
    nonisolated static let openInMapsSymbolName = "mappin.and.ellipse"

    private var mapStyleControl: some View {
        Menu {
            ForEach(RouteMapStyleChoice.allCases, id: \.self) { style in
                Toggle(style.displayName, isOn: Binding(
                    get: { mapStyle == style },
                    set: { isOn in
                        if isOn { storedMapStyleRaw = style.rawValue }
                    }
                ))
            }
        } label: {
            Label {
                Text(studioLocalized("Map Style"))
            } icon: {
                DecorativeMenuSymbol.image(systemName: Self.mapStyleSymbolName)
            }
            .font(AppDesign.Typography.compactMetric)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, AppDesign.Spacing.medium)
        .padding(.vertical, AppDesign.Spacing.small)
        .background(.regularMaterial)
        .clipShape(Capsule())
        .help(studioLocalized("Show the map as a standard map, satellite imagery, or both"))
        .accessibilityLabel(studioLocalized("Map Style"))
        .accessibilityValue(mapStyle.displayName)
        .accessibilityHint(studioLocalized("Show the map as a standard map, satellite imagery, or both"))
    }

    private var followRunnerControl: some View {
        Toggle(isOn: Binding(
            get: { isFollowingRunner },
            set: { setFollowingRunner($0) }
        )) {
            Label(studioLocalized("Follow Runner"), systemImage: Self.followRunnerSymbolName)
                .font(AppDesign.Typography.compactMetric)
        }
        .toggleStyle(.button)
        .buttonStyle(.borderless)
        .padding(.horizontal, AppDesign.Spacing.medium)
        .padding(.vertical, AppDesign.Spacing.small)
        .background(.regularMaterial)
        .clipShape(Capsule())
        .help(studioLocalized("Keeps the map on the runner during replay. In 3D the map turns with the direction of travel. Moving the map turns this off."))
        .accessibilityLabel(studioLocalized("Follow Runner"))
        .accessibilityHint(studioLocalized("Keeps the map on the runner during replay. In 3D the map turns with the direction of travel. Moving the map turns this off."))
    }

    private var openInMapsControl: some View {
        Button(action: openCurrentPointInMaps) {
            Label("Open in Maps", systemImage: Self.openInMapsSymbolName)
                .font(AppDesign.Typography.compactMetric)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, AppDesign.Spacing.medium)
        .padding(.vertical, AppDesign.Spacing.small)
        .background(.regularMaterial)
        .clipShape(Capsule())
        .help("Opens the replay position in Apple Maps. This hands the location of that point to Apple Maps.")
        .accessibilityLabel("Open in Maps")
        .accessibilityHint("Opens the replay position in Apple Maps. This hands the location of that point to Apple Maps.")
    }

    @ViewBuilder
    private var metricLegendOverlay: some View {
        if let presentation = mapViewModel?.presentation {
            VStack(alignment: .leading, spacing: AppDesign.Spacing.xSmall) {
                if let reason = presentation.fallbackReason, presentation.effectiveMode == .solid {
                    Text(reason)
                        .font(AppDesign.Typography.compactLabel)
                        .foregroundStyle(.secondary)
                        .padding(AppDesign.Spacing.small)
                        .background(.regularMaterial)
                        .clipShape(RoundedRectangle(cornerRadius: AppDesign.Radius.small))
                        .accessibilityLabel(reason)
                }

                if presentation.effectiveMode != .solid,
                   let profile = presentation.profile,
                   let scale = profile.scale {
                    RouteMetricLegendView(
                        mode: presentation.effectiveMode,
                        scale: scale,
                        showsNoData: profile.diagnostics.noDataIntervalCount > 0,
                        coverageFraction: profile.validCoverageFraction
                    )
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: presentation.effectiveMode)
        }
    }

    private func selectRouteColor(_ mode: WorkoutRouteColorMode) {
        storedColorModeRaw = mode.rawValue
        mapViewModel?.preferredMode = mode
    }

    private func syncPreferredMode() {
        let mode = preferredMode
        if mapViewModel?.preferredMode != mode {
            mapViewModel?.preferredMode = mode
        }
    }

    private func routeColorModeHelp(_ mode: WorkoutRouteColorMode, available: Bool) -> String {
        if !available, let reason = mode.unavailableReason {
            return reason
        }
        switch mode {
        case .solid:
            return studioLocalized("Show the route in the primary color.")
        case .pace:
            return studioLocalized("Color the route by relative pace within this workout.")
        case .heartRate:
            return studioLocalized("Color the route by relative heart rate within this workout.")
        case .power:
            return studioLocalized("Color the route by relative running power within this workout.")
        case .correctedElevation:
            return studioLocalized("Color the route by corrected elevation within this workout.")
        }
    }
}
