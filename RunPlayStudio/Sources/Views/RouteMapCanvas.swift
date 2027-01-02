import MapKit
import RunPlayCore
import SwiftUI

private extension RouteMapLineStyle {
    var swiftUIColor: Color {
        switch self {
        case .primary:
            return AppDesign.primaryBlue
        case .comparison:
            return AppDesign.comparisonOrange
        case .metric(let mode, let bucket):
            return AppDesign.RouteMetric.color(mode: mode, bucket: bucket)
        case .highlight:
            return AppDesign.primaryBlue
        }
    }

    var lineWidth: CGFloat {
        switch self {
        case .primary, .comparison:
            return 4
        case .metric(_, .noData):
            return 3.5
        case .metric:
            return 4
        case .highlight:
            return 7
        }
    }
}

private extension RouteMapMarkerStyle {
    var swiftUIColor: Color {
        switch self {
        case .start: return .green
        case .finish: return .red
        case .current: return .yellow
        case .primaryCurrent: return .blue
        case .comparisonCurrent: return .orange
        }
    }
}

/// Whether the map still shows the route as the last fit framed it.
///
/// `MapCameraPosition.positionedByUser` alone cannot tell: the 2D/3D command
/// and Follow Runner set the position in code, which clears it, also when the
/// map no longer shows the whole route.
struct RouteMapFitState: Equatable {
    /// True from a fit until the user moves the map or the camera follows the
    /// runner. The automatic position a map starts with frames its content too.
    private(set) var showsFittedRoute = true

    /// The map was fitted to its content.
    mutating func didFit() {
        showsFittedRoute = true
    }

    /// The 2D/3D command is about to set the position in code. The view stays
    /// a fitted one only if it was one and the user had not moved the map.
    mutating func willSetPitch(positionedByUser: Bool) {
        showsFittedRoute = showsFittedRoute && !positionedByUser
    }

    /// The camera now follows the runner. The view it leaves behind when
    /// following ends is not a fitted one either, until the next fit.
    mutating func didFollowRunner() {
        showsFittedRoute = false
    }

    /// Whether a resized map fits its content again: only while it shows the
    /// fitted route and the user has not moved it since.
    func refitsOnResize(positionedByUser: Bool) -> Bool {
        showsFittedRoute && !positionedByUser
    }
}

/// One SwiftUI Map surface whose 2D/3D control switches the same route between
/// flat 2D and realistic-elevation 3D presentations.
struct RouteMapCanvas: View {
    @Binding var displayMode: RouteMapDisplayMode
    let routes: [RouteMapLine]
    let markers: [RouteMapMarker]
    let areas: [RouteMapArea]
    let fitRequest: Int
    /// Explicit request from a menu/focused action to apply `displayMode` to
    /// the live Map camera. Camera callbacks may update the binding without
    /// creating a reciprocal request.
    let presentationRequest: Int
    let controlBottomInset: CGFloat
    /// When set, replaces the binding's value on appear.
    let defaultDisplayMode: RouteMapDisplayMode?
    /// When false, fit/pitch updates jump without animation (Reduce Motion).
    let animateCamera: Bool
    /// While non-nil, the camera goes where this says (Follow Runner). The
    /// owner changes it a few times a second, never once a replay tick.
    let followTarget: RunnerFollowTarget?
    /// Called when the user moves, turns, tilts or zooms the map.
    let onUserCameraChange: () -> Void

    /// The imagery under the routes: one saved choice for every route map.
    @AppStorage(RouteMapStyleChoice.storageKey) private var style = RouteMapStyleChoice.standard
    @State private var position: MapCameraPosition = .automatic
    @State private var currentCamera: MapCamera?
    @State private var visibleRegion: MKCoordinateRegion?
    @State private var followDistance: CLLocationDistance?
    /// The target that the 3D camera glides to along the route.
    @State private var glideTarget: RunnerFollowTarget?
    /// Starts a glide. Two glides can have the same target, with a seek
    /// between them.
    @State private var glideCount = 0
    @State private var aspectRatio: Double?
    @State private var fitState = RouteMapFitState()
    @Namespace private var mapScope
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        displayMode: Binding<RouteMapDisplayMode>,
        routes: [RouteMapLine],
        markers: [RouteMapMarker],
        areas: [RouteMapArea] = [],
        fitRequest: Int,
        presentationRequest: Int = 0,
        controlBottomInset: CGFloat,
        defaultDisplayMode: RouteMapDisplayMode? = nil,
        animateCamera: Bool = true,
        followTarget: RunnerFollowTarget? = nil,
        onUserCameraChange: @escaping () -> Void = {}
    ) {
        self._displayMode = displayMode
        self.routes = routes
        self.markers = markers
        self.areas = areas
        self.fitRequest = fitRequest
        self.presentationRequest = presentationRequest
        self.controlBottomInset = controlBottomInset
        self.defaultDisplayMode = defaultDisplayMode
        self.animateCamera = animateCamera
        self.followTarget = followTarget
        self.onUserCameraChange = onUserCameraChange
    }

    /// The gray of a stretch without data disappears on photographs, so it
    /// is white there.
    private func lineColor(_ lineStyle: RouteMapLineStyle) -> Color {
        if style.showsImagery, case .metric(_, .noData) = lineStyle {
            return .white.opacity(0.85)
        }
        return lineStyle.swiftUIColor
    }

    private var shouldAnimateCamera: Bool {
        animateCamera && !reduceMotion
    }

    var body: some View {
        Map(position: $position, scope: mapScope) {
            // Render order: areas (heatmap) → routes → markers.
            ForEach(areas) { area in
                if area.coordinates.count >= 3 {
                    MapPolygon(coordinates: area.coordinates.map(\.mapKitCoordinate))
                        .foregroundStyle(heatmapFill(intensity: area.normalizedIntensity))
                        .stroke(Color.clear, lineWidth: 0)
                }
            }

            ForEach(routes) { route in
                if route.coordinates.count >= 2 {
                    MapPolyline(coordinates: route.coordinates.map(\.mapKitCoordinate))
                        .stroke(lineColor(route.style), lineWidth: route.style.lineWidth + style.extraLineWidth)
                }
            }

            ForEach(markers) { marker in
                Annotation(marker.title, coordinate: marker.coordinate.mapKitCoordinate) {
                    ZStack {
                        Circle()
                            .fill(marker.style.swiftUIColor)
                            .frame(width: 20, height: 20)
                        Circle()
                            .stroke(.white, lineWidth: 2)
                            .frame(width: 20, height: 20)
                        Text(marker.style.glyph)
                            .font(AppDesign.Typography.compactLabel.weight(.bold))
                            .foregroundStyle(marker.style == .current ? .black : .white)
                    }
                    .accessibilityLabel(marker.title)
                }
            }
        }
        .mapStyle(style.mapStyle)
        // No default controls: they would show under the scoped ones below.
        .mapControls {}
        .overlay(alignment: .bottomTrailing) {
            // MapKit's own controls, scoped to this map. The pitch toggle shows
            // the current 2D/3D state; tilting it ends in onMapCameraChange,
            // which updates `displayMode` like any other pitch change. One row
            // keeps them inside the map at the 720 × 552 pt window minimum,
            // where a column would be taller than the map.
            HStack(alignment: .bottom, spacing: AppDesign.Spacing.small) {
                MapPitchToggle(scope: mapScope)
                MapCompass(scope: mapScope)
                MapZoomStepper(scope: mapScope)
            }
            .controlSize(.regular)
            .padding()
            .padding(.bottom, controlBottomInset)
        }
        // MapKit gives a new `position` its own short animation, whatever
        // `withAnimation` asks for, and turns the map at once. Only keyframes
        // take the time that the runner takes.
        .mapCameraKeyframeAnimator(trigger: glideCount) { camera in
            let duration = glideTarget?.animationSeconds ?? 0
            KeyframeTrack(\MapCamera.centerCoordinate) {
                LinearKeyframe(glideTarget?.coordinate ?? camera.centerCoordinate, duration: duration)
            }
            KeyframeTrack(\MapCamera.heading) {
                LinearKeyframe(
                    RunnerFollowCamera.heading(glideTarget?.heading, nearestTo: camera.heading), duration: duration
                )
            }
        }
        // Around the overlay too: outside the scope, the controls show but do
        // nothing.
        .mapScope(mapScope)
        // A resized map keeps its camera, which can leave the route outside it.
        // Fit again, unless the user has moved the map, also before a 2D/3D
        // command, or the camera has followed the runner since the last fit.
        .onGeometryChange(for: Double.self) { geometry in
            geometry.size.height > 0 ? geometry.size.width / geometry.size.height : 1
        } action: { newRatio in
            aspectRatio = newRatio
            // MapKit gets the new size only after this action. A fit made here
            // would be drawn for the old size, and then cut or left too small.
            Task {
                if fitState.refitsOnResize(positionedByUser: position.positionedByUser) {
                    fitContent(animated: false)
                }
            }
        }
        .onMapCameraChange(frequency: .onEnd) { context in
            currentCamera = context.camera
            visibleRegion = context.region
            let newMode: RouteMapDisplayMode = context.camera.pitch >= 10 ? .threeD : .twoD
            if displayMode != newMode {
                displayMode = newMode
            }
        }
        .onAppear {
            if let defaultDisplayMode {
                displayMode = defaultDisplayMode
            }
            fitContent(animated: false)
        }
        .onChange(of: routes) { oldRoutes, newRoutes in
            // Metric color swaps change line count/styles but not overall bounds.
            // Only re-fit when the geographic envelope changes (new workout / gap layout).
            let oldRect = RouteMapContent.mapRect(routes: oldRoutes, areas: areas)
            let newRect = RouteMapContent.mapRect(routes: newRoutes, areas: areas)
            if shouldRefit(from: oldRect, to: newRect) {
                fitContent(animated: false)
            }
        }
        .onChange(of: areas) { _, _ in
            fitContent(animated: false)
        }
        .onChange(of: fitRequest) { _, _ in
            fitContent(animated: shouldAnimateCamera)
        }
        .onChange(of: followTarget) { _, target in
            if let target {
                follow(target)
            } else {
                followDistance = nil
            }
        }
        .onChange(of: position.positionedByUser) { _, byUser in
            if byUser {
                onUserCameraChange()
            }
        }
        .onChange(of: presentationRequest) { _, _ in
            if let followTarget {
                follow(followTarget, isNewStart: true)
            } else {
                updatePitch(displayMode, animated: shouldAnimateCamera)
            }
        }
    }

    private func shouldRefit(from oldRect: MKMapRect?, to newRect: MKMapRect?) -> Bool {
        switch (oldRect, newRect) {
        case (nil, nil):
            return false
        case (nil, _), (_, nil):
            return true
        case let (old?, new?):
            if old.isNull || new.isNull { return true }
            // Relative change in center or size beyond a small tolerance.
            let cx = abs(old.midX - new.midX) / max(old.width, 1)
            let cy = abs(old.midY - new.midY) / max(old.height, 1)
            let dw = abs(old.width - new.width) / max(old.width, 1)
            let dh = abs(old.height - new.height) / max(old.height, 1)
            return cx > 0.02 || cy > 0.02 || dw > 0.02 || dh > 0.02
        }
    }

    private func fitContent(animated: Bool) {
        fitState.didFit()
        guard let rect = RouteMapContent.fittedMapRect(routes: routes, areas: areas, aspectRatio: aspectRatio) else {
            position = .automatic
            return
        }

        let newPosition: MapCameraPosition
        if displayMode == .threeD,
           let plan = RouteMapContent.cameraPlan(routes: routes, areas: areas) {
            newPosition = .camera(MapCamera(
                centerCoordinate: plan.center,
                distance: plan.distance,
                heading: 0,
                pitch: displayMode.cameraPitch
            ))
        } else {
            newPosition = .rect(rect)
        }

        if animated {
            withAnimation { position = newPosition }
        } else {
            position = newPosition
        }
    }

    /// Moves the camera to the runner. In 3D the camera stays on the runner
    /// and turns with the direction of travel. In 2D it stays north up and
    /// moves only when the runner leaves the middle of the map.
    ///
    /// `isNewStart` moves the camera whatever the map shows: the first target,
    /// and a 2D/3D change while it follows.
    private func follow(_ target: RunnerFollowTarget, isNewStart: Bool = false) {
        fitState.didFollowRunner()
        let distance = followDistance ?? RunnerFollowCamera.cameraDistance(current: currentCamera?.distance)
        let isFirstTarget = isNewStart || followDistance == nil
        followDistance = distance
        let isThreeD = displayMode == .threeD
        if !isThreeD, !isFirstTarget, !target.isJump,
           let visibleRegion, visibleRegion.holdsInMiddle(target.coordinate) {
            return
        }
        // Along the route the camera glides; a seek or a 2D move is a short one.
        if isThreeD, !isFirstTarget, !target.isJump, shouldAnimateCamera {
            glideTarget = target
            glideCount += 1
            return
        }
        let newPosition = MapCameraPosition.camera(MapCamera(
            centerCoordinate: target.coordinate,
            distance: distance,
            heading: isThreeD ? (target.heading ?? currentCamera?.heading ?? 0) : 0,
            pitch: displayMode.cameraPitch
        ))
        guard shouldAnimateCamera else {
            position = newPosition
            return
        }
        withAnimation {
            position = newPosition
        }
    }

    private func updatePitch(_ mode: RouteMapDisplayMode, animated: Bool) {
        guard let camera = currentCamera else {
            fitContent(animated: animated)
            return
        }
        guard abs(camera.pitch - mode.cameraPitch) >= 1 else { return }

        fitState.willSetPitch(positionedByUser: position.positionedByUser)
        let newPosition = MapCameraPosition.camera(MapCamera(
            centerCoordinate: camera.centerCoordinate,
            distance: camera.distance,
            heading: camera.heading,
            pitch: mode.cameraPitch
        ))
        if animated {
            withAnimation { position = newPosition }
        } else {
            position = newPosition
        }
    }
}

private extension RouteMapStyleChoice {
    var mapStyle: MapStyle {
        switch self {
        case .standard: .standard(elevation: .realistic)
        case .satellite: .imagery(elevation: .realistic)
        case .hybrid: .hybrid(elevation: .realistic)
        }
    }
}

extension MKCoordinateRegion {
    /// True when `coordinate` is inside the middle 60% of the region each
    /// way, so a map that shows the region need not move to keep it in view.
    nonisolated func holdsInMiddle(_ coordinate: CLLocationCoordinate2D) -> Bool {
        abs(coordinate.latitude - center.latitude) <= span.latitudeDelta * 0.3
            && abs(coordinate.longitude - center.longitude) <= span.longitudeDelta * 0.3
    }
}
