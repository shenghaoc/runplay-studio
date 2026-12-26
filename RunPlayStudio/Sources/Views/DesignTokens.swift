import RunPlayCore
import SwiftUI

/// Central design tokens for RunPlay Studio.
///
/// Views use these tokens for the shared colors, spacing and typography, which
/// keeps the visual language cohesive.
enum AppDesign {

    // MARK: - Color Palette

    /// Primary brand blue — used for primary route, key actions, and emphasis.
    static let primaryBlue = Color(hex: 0x0A84FF)

    /// Warm comparison orange — used for comparison route and secondary emphasis.
    static let comparisonOrange = Color(hex: 0xFF9F0A)

    /// Energetic green — used for start markers, elevation, better deltas.
    static let energeticGreen = Color(hex: 0x30D158)

    /// Alert red — used for finish markers, worse deltas, heart rate.
    static let alertRed = Color(hex: 0xFF453A)

    /// Soft purple — used for cadence, descent segments.
    static let softPurple = Color(hex: 0xBF5AF2)

    /// Warm yellow — used for current position, caution states.
    static let warmYellow = Color(hex: 0xFFD60A)

    // MARK: - Semantic Metric Colors

    enum MetricColor {
        static let distance = primaryBlue
        static let duration = Color(hex: 0x64D2FF)
        /// Slightly lighter blue than distance, so pace/distance are distinguishable.
        static let pace = Color(hex: 0x409CFF)
        static let speed = comparisonOrange
        static let elevation = energeticGreen
        static let heartRate = alertRed
        static let cadence = softPurple
        /// Warm yellow is the power metric's semantic accent (DESIGN.md).
        static let power = Color(hex: 0xFFD60A)
        static let split = comparisonOrange
    }

    // MARK: - Route metric sequential palettes (native map)

    /// Sequential palettes for single-workout route metric coloring.
    ///
    /// Hex stops match `RouteMetricPalette` in RunPlayCore. Heatmap density
    /// colors remain separate and must not be reused here.
    enum RouteMetric {
        static let noData = Color(hex: RouteMetricPalette.noDataHex, opacity: RouteMetricPalette.noDataOpacity)

        static func color(mode: WorkoutRouteColorMode, bucket: RouteMetricColorBucket) -> Color {
            switch bucket {
            case .noData:
                return noData
            case .level(let index):
                let stops = RouteMetricPalette.hexStops(for: mode)
                guard !stops.isEmpty else { return primaryBlue }
                let clamped = min(max(0, index), stops.count - 1)
                return Color(hex: stops[clamped])
            }
        }

        static func stops(for mode: WorkoutRouteColorMode) -> [Color] {
            RouteMetricPalette.hexStops(for: mode).map { Color(hex: $0) }
        }
    }

    // MARK: - Semantic Helpers

    /// Green for a negative delta (less time, a faster pace) and red for a positive
    /// one. Secondary for no delta, or one smaller than `threshold`.
    static func deltaColor(_ delta: Double?, threshold: Double = 0.5) -> Color {
        guard let d = delta, d.isFinite, abs(d) >= threshold else { return .secondary }
        return d < 0 ? energeticGreen : alertRed
    }

    // MARK: - Spacing Scale

    enum Spacing {
        /// 2pt — hairline gaps
        static let xxSmall: CGFloat = 2
        /// 4pt — tight gaps within components
        static let xSmall: CGFloat = 4
        /// 6pt — compact gaps
        static let small: CGFloat = 6
        /// 8pt — default inner padding
        static let medium: CGFloat = 8
        /// 12pt — standard component spacing
        static let large: CGFloat = 12
        /// 16pt — section-level spacing
        static let xLarge: CGFloat = 16
        /// 20pt — generous section gaps
        static let xxLarge: CGFloat = 20
        /// 24pt — major section separation
        static let xxxLarge: CGFloat = 24
    }

    // MARK: - Window Layout

    /// Window and split-pane minimums. A workspace's split minimums must fit
    /// inside the window minimum alongside the navigation sidebar, or the
    /// narrower pane is squeezed past its own minimum and its trailing
    /// content clips off-window.
    enum WindowLayout {
        /// Minimum window content size declared by `ContentView`.
        static let minimumContentWidth: CGFloat = 720
        static let minimumContentHeight: CGFloat = 500
        /// Width the navigation sidebar occupies at the minimum window size.
        static let sidebarAllowance: CGFloat = 240
        /// In a narrower window the All Runs inspector hides the sidebar, so
        /// the table keeps its date and name columns.
        static let sidebarAndInspectorWidth: CGFloat = 900

        /// Space a workspace's own split panes may divide between them.
        static var workspaceWidthBudget: CGFloat {
            minimumContentWidth - sidebarAllowance
        }

        /// Routes workspace split minimums.
        static let routeListMinWidth: CGFloat = 180
        static let routeDetailMinWidth: CGFloat = 300
    }

    // MARK: - Corner Radius

    enum Radius {
        /// 6pt — small badges, tags, banners
        static let small: CGFloat = 6
        /// 8pt — cards, map legends
        static let medium: CGFloat = 8
        /// 12pt — panels, maps, overlays
        static let large: CGFloat = 12
    }

    // MARK: - Typography
    //
    // Semantic type tokens with clear role assignments.
    // Uses SwiftUI's semantic text styles; macOS has no Dynamic Type.
    // Weights are assigned by role, not by feel:
    //   .bold     — primary data, hero values
    //   .semibold — section heads, metric values
    //   .medium   — labels, captions, secondary text
    //   .regular  — body prose (default .body)

    enum Typography {
        /// Display — the title of a route group's detail.
        /// `.largeTitle` ~26pt on macOS.
        static let display = Font.system(.largeTitle, design: .rounded, weight: .bold)

        /// Section heading — card titles, chart headers, detail view headers.
        /// `.title2` ~17pt on macOS.
        static let heading2 = Font.title2.weight(.semibold)

        /// Sub-section heading — titles of the comparison and heatmap empty states.
        /// `.title3` ~15pt on macOS.
        static let heading3 = Font.title3.weight(.semibold)

        /// Section headline — panel titles, picker labels, filter bars.
        /// `.headline` ~13pt semibold on macOS.
        static let sectionHeadline = Font.headline.weight(.semibold)

        /// Primary body text — prose, descriptions, list rows.
        static let body = Font.body

        /// Body text with semibold weight — emphasis in prose.
        static let bodySemibold = Font.body.weight(.semibold)

        /// Secondary / helper text — chart footnotes, hints, metadata.
        /// `.subheadline` ~11pt on macOS.
        static let secondary = Font.subheadline

        /// Large metric value — prominent data numbers (title3 at ~15pt).
        /// Used for the metrics in the run header.
        static let metricLarge = Font.system(.title3, design: .rounded, weight: .semibold)

        /// Standard metric value — data numbers in badges, cards, and tables.
        /// `.callout` ~12pt semibold on macOS.
        static let metricValue = Font.callout.weight(.semibold)

        /// Metric label — label text beneath metric values.
        /// `.caption` ~10pt medium on macOS.
        static let metricLabel = Font.caption.weight(.medium)

        /// Compact metric — tighter data numbers for badge / sidebar contexts.
        /// `.caption` ~10pt medium on macOS (same font as metricLabel, different context).
        static let compactMetric = Font.caption.weight(.medium)

        /// Compact label — smallest label text for tight spaces.
        /// `.caption2` ~10pt medium on macOS. Minimum readable size.
        static let compactLabel = Font.caption2.weight(.medium)

        /// Monospaced number caption — compact aligned digits.
        static let monoCaption = Font.caption.monospacedDigit()

        /// Empty-state icon — decorative symbol in empty views.
        /// A fixed 40pt, light weight.
        static let emptyStateIcon = Font.system(size: 40, weight: .light)
    }

    // MARK: - Background Treatments

    /// Opaque grouped surface. Avoids muddy transparency over maps and charts.
    static var panelBackground: some ShapeStyle { .background }

    /// Card background: the system's secondary background.
    static var cardBackground: some ShapeStyle { .background.secondary }

    /// The stable canvas behind every analysis workspace.
    static var workspaceBackground: some ShapeStyle { .windowBackground }
}

// MARK: - Color Hex Initializer

extension Color {
    init(hex: UInt, opacity: Double = 1.0) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: opacity
        )
    }
}

// MARK: - Shared Metric Components

/// Unified metric display — shows a label, value, and optional icon with a semantic color.
///
/// Supports two layout modes:
/// - `.centered` (default) — used in compact badge contexts like the live metrics panel.
/// - `.leading` — the same stack, aligned to its leading edge.
struct MetricDisplay: View {
    enum Layout {
        case centered, leading
    }

    let label: String
    let value: String
    var icon: String? = nil
    var color: Color = .primary
    var layout: Layout = .centered

    var body: some View {
        VStack(alignment: alignment, spacing: AppDesign.Spacing.xxSmall) {
            if let icon {
                Image(systemName: icon)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(color.opacity(0.7))
            }

            Text(value)
                .font(AppDesign.Typography.metricValue.monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Text(label)
                .font(AppDesign.Typography.compactLabel)
                .foregroundStyle(.tertiary)
        }
    }

    private var alignment: HorizontalAlignment {
        layout == .leading ? .leading : .center
    }
}

// MARK: - View Modifiers

extension View {
    /// Applies the standard panel background: system background fill clipped to a large rounded rect.
    ///
    /// Use this on any panel, card, or container that should sit on the workspace background
    /// with the system's standard surface color and a consistent corner radius.
    func panelBackground() -> some View {
        background(AppDesign.panelBackground)
            .clipShape(RoundedRectangle(cornerRadius: AppDesign.Radius.large))
    }
}
