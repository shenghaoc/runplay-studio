import RunPlayCore
import SwiftUI

/// Caption naming a route colour mode this workout cannot show, and why.
struct RouteColorModeUnavailableNote: View {
    let mode: WorkoutRouteColorMode

    var body: some View {
        Text("\(mode.displayName): \(mode.unavailableReason ?? studioLocalized("Unavailable"))")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
