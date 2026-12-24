import Accessibility
import RunPlayCore
import SwiftUI

/// Routes workspace: the list of automatically grouped routes on the left,
/// the selected route's progression on the right.
///
/// Rows come from the route-groups organization; the grouping passes run in the
/// store actor. Selecting a route also checks each run's direction, in
/// `RouteGroupsViewModel`. All manual controls (rename, merge, remove run, pin
/// representative) are context-menu actions; the detail also has a Rename
/// button.
struct RoutesView: View {
    var appState: AppState
    var viewModel: RouteGroupsViewModel

    @State private var renamingGroup: RouteGroupRow?
    @State private var renameDraft = ""

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if viewModel.rows.isEmpty {
                emptyState
            } else {
                HSplitView {
                    routeList
                        .frame(
                            minWidth: AppDesign.WindowLayout.routeListMinWidth,
                            idealWidth: 360,
                            maxWidth: 480
                        )
                        .layoutPriority(1)
                    routeDetail
                        .frame(
                            minWidth: AppDesign.WindowLayout.routeDetailMinWidth,
                            maxWidth: .infinity,
                            maxHeight: .infinity
                        )
                }
            }
        }
        .navigationTitle("Routes")
        .sheet(item: $renamingGroup) { row in
            RouteRenameSheet(
                initialName: row.displayName,
                isUserNamed: row.userNamed
            ) { newName in
                Task {
                    await viewModel.renameRouteGroup(id: row.id, name: newName)
                }
            }
        }
        .blocksBackgroundCommands(renamingGroup != nil)
    }

    // MARK: - Header

    private var headerText: String {
        let routes = studioLocalized("\(viewModel.rows.count) routes")
        guard viewModel.pendingAssignmentCount > 0 else { return routes }
        return "\(routes) · \(studioLocalized("\(viewModel.pendingAssignmentCount) runs awaiting analysis"))"
    }

    private var header: some View {
        HStack(spacing: AppDesign.Spacing.large) {
            Label(headerText, systemImage: "point.topleft.down.curvedto.point.bottomright.up")
                .font(AppDesign.Typography.sectionHeadline)

            Spacer()

            if viewModel.isAssigning {
                HStack(spacing: AppDesign.Spacing.small) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Analyzing routes…")
                        .font(AppDesign.Typography.compactLabel)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Analyzing routes")
            }

            if viewModel.isReclustering {
                HStack(spacing: AppDesign.Spacing.small) {
                    ProgressView(value: Double(viewModel.reclusterCompletedCount), total: Double(max(viewModel.reclusterTotalCount, 1)))
                        .frame(width: 140)
                    Text("\(viewModel.reclusterCompletedCount)/\(viewModel.reclusterTotalCount)")
                        .font(AppDesign.Typography.compactLabel)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("Cancel") {
                        viewModel.cancelRouteGroupRecluster()
                    }
                    .accessibilityHint("Stops the re-cluster and keeps the previous routes")
                }
                .accessibilityElement(children: .contain)
            } else {
                Button {
                    viewModel.reclusterRouteGroups()
                } label: {
                    Label("Re-cluster Routes", systemImage: "arrow.triangle.2.circlepath")
                }
                .help("Recompute every route group from scratch with progress and cancellation")
                .accessibilityLabel("Re-cluster routes")
                .accessibilityHint("Recomputes every route group from scratch")
                .disabled(!appState.hasPersistedLibrary || appState.workouts.isEmpty || viewModel.isRouteGroupPassRunning)
            }

            if let summary = viewModel.lastReclusterSummary {
                Text(summary)
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(AppDesign.Spacing.large)
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: AppDesign.Spacing.xLarge) {
            Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                .font(.system(size: 42))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("No routes yet")
                .font(AppDesign.Typography.sectionHeadline)
            Text(
                appState.hasPersistedLibrary && !appState.workouts.isEmpty
                    ? "Run route grouping across your library to find the routes you repeat."
                    : "Import runs first; routes group runs that follow substantially the same path."
            )
            .font(AppDesign.Typography.metricLabel)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            if appState.hasPersistedLibrary && !appState.workouts.isEmpty {
                Button {
                    viewModel.reclusterRouteGroups()
                } label: {
                    Label("Group Routes Now", systemImage: "wand.and.stars")
                        .padding(.horizontal, AppDesign.Spacing.xLarge)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityHint("Groups every library run onto routes")
                .disabled(viewModel.isRouteGroupPassRunning)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(AppDesign.Spacing.xxLarge)
    }

    // MARK: - Route list

    private var routeList: some View {
        List(viewModel.rows, selection: Binding(
            get: { viewModel.selectedGroupID },
            set: { viewModel.selectedGroupID = $0 }
        )) { row in
            RouteGroupListRow(row: row)
                .tag(row.id)
                .contextMenu {
                    Button {
                        renameDraft = row.userNamed ? row.displayName : ""
                        renamingGroup = row
                    } label: {
                        Label("Rename Route…", systemImage: "pencil")
                    }
                    .accessibilityHint("Rename this route")

                    mergeMenu(for: row)
                }
        }
    }

    /// Merge submenu listing every other group, capped at a bounded count to
    /// keep the menu usable in very large libraries.
    @ViewBuilder
    private func mergeMenu(for row: RouteGroupRow) -> some View {
        let others = viewModel.rows.filter { $0.id != row.id }.prefix(12)
        if others.isEmpty {
            Button {} label: {
                Label("Merge into…", systemImage: "arrow.merge.to.line")
            }
            .disabled(true)
        } else {
            Menu {
                ForEach(Array(others)) { other in
                    Button(other.displayName) {
                        Task {
                            await viewModel.mergeRouteGroups(sourceID: row.id, into: other.id)
                        }
                    }
                    .accessibilityHint("Merge this route into \(other.displayName)")
                }
            } label: {
                Label("Merge into…", systemImage: "arrow.merge.to.line")
            }
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var routeDetail: some View {
        if let groupID = viewModel.selectedGroupID {
            RouteGroupDetailView(
                appState: appState,
                viewModel: viewModel,
                groupID: groupID,
                onRename: { row in
                    renameDraft = row.userNamed ? row.displayName : ""
                    renamingGroup = row
                }
            )
            .id(groupID)
        } else {
            Text("Select a route to see its runs and pace progression")
                .font(AppDesign.Typography.metricLabel)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// One row of the route list.
private struct RouteGroupListRow: View {
    let row: RouteGroupRow

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.xSmall) {
            HStack(spacing: AppDesign.Spacing.small) {
                Text(row.displayName)
                    .font(AppDesign.Typography.sectionHeadline)
                Spacer()
                Text("\(row.runCount)")
                    .font(AppDesign.Typography.compactMetric)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            // A narrow list puts the date on its own line.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AppDesign.Spacing.large) {
                    lastRunDate
                    distanceAndBest
                }
                VStack(alignment: .leading, spacing: AppDesign.Spacing.xxSmall) {
                    lastRunDate
                    distanceAndBest
                }
            }
            .font(AppDesign.Typography.compactLabel)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
        }
        .padding(.vertical, AppDesign.Spacing.xSmall)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilitySummary)
    }

    @ViewBuilder
    private var lastRunDate: some View {
        if let last = row.lastRunDate {
            Text(last, format: .dateTime.month(.abbreviated).day().year())
        }
    }

    private var distanceAndBest: some View {
        HStack(spacing: AppDesign.Spacing.large) {
            Text(DisplayFormatter.formatDistance(row.representativeDistanceMeters))
            if let best = row.bestPaceSecondsPerKilometer {
                Text("Best \(DisplayFormatter.formatPaceShort(best))")
            }
        }
    }

    private var accessibilitySummary: String {
        var parts: [String] = [row.displayName]
        parts.append(studioLocalized("\(row.runCount) runs"))
        if let best = row.bestPaceSecondsPerKilometer {
            parts.append(String(
                format: String(localized: "route_group.row.best.ax", defaultValue: "best active pace %@", bundle: .main),
                DisplayFormatter.formatPace(best)
            ))
        }
        return parts.joined(separator: ", ")
    }
}

/// Rename sheet shared by the list context menu and the detail's Rename button.
private struct RouteRenameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    private let isUserNamed: Bool
    private let onCommit: (String?) -> Void

    init(initialName: String, isUserNamed: Bool, onCommit: @escaping (String?) -> Void) {
        _name = State(initialValue: isUserNamed ? initialName : "")
        self.isUserNamed = isUserNamed
        self.onCommit = onCommit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.large) {
            Text("Rename Route")
                .font(AppDesign.Typography.sectionHeadline)
            TextField("Route name", text: $name)
                .textFieldStyle(.roundedBorder)
                .help("A custom name for this route; leave empty to use the derived default")
            Text("Leave the name empty to return to the automatic description.")
                .font(AppDesign.Typography.compactLabel)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Rename") {
                    onCommit(name)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.count > 120)
            }
        }
        .padding(AppDesign.Spacing.xLarge)
        .frame(width: 360)
    }
}
