import SwiftUI
import RunPlayCore

/// Unified sidebar selection so Library destinations and workouts share one
/// native `List` selection binding (keyboard navigation, focus ring, VoiceOver).
enum SidebarSelection: Hashable {
    case allRuns
    case personalHeatmap
    case trends
    case personalRecords
    case routeGroups
    case smartCollection(UUID)
    case workout(UUID)
}

/// Sidebar showing library destinations and bounded workout sections.
struct SidebarView: View {
    let workouts: [WorkoutSummary]
    let favoriteIDs: Set<UUID>
    let smartCollections: [WorkoutSmartCollection]
    let libraryCount: Int
    let totalFavoriteCount: Int
    /// Looks up a workout by id in the library that owns the workouts.
    let workoutWithID: (UUID) -> WorkoutSummary?
    @Binding var selection: SidebarSelection?
    var onImport: () -> Void
    var onArchiveImport: (() -> Void)? = nil
    var watchFolderCoordinator: WatchFolderCoordinator? = nil
    var onDelete: ((WorkoutSummary) -> Void)?
    var onShowAllFavorites: (() -> Void)? = nil
    var onManageSmartCollections: (() -> Void)? = nil

    @State private var workoutToDelete: WorkoutSummary?

    private var sections: (
        favorites: [WorkoutSummary],
        recent: [WorkoutSummary],
        selectedOverflow: WorkoutSummary?
    ) {
        let selectedID: UUID? = {
            if case .workout(let id) = selection { return id }
            return nil
        }()
        return WorkoutLibrarySidebarPolicy.sidebarSections(
            workouts: workouts,
            favoriteIDs: favoriteIDs,
            selectedWorkoutID: selectedID
        )
    }

    private var visibleCollections: [WorkoutSmartCollection] {
        Array(smartCollections.prefix(WorkoutLibrarySidebarPolicy.smartCollectionCap))
    }

    private var hasMoreCollections: Bool {
        smartCollections.count > WorkoutLibrarySidebarPolicy.smartCollectionCap
    }

    /// The visible smart collections, and a link to all of them when some
    /// are hidden.
    @ViewBuilder
    private var smartCollectionsSection: some View {
        if !smartCollections.isEmpty {
            Section {
                ForEach(visibleCollections) { collection in
                    Label(collection.name, systemImage: "rectangle.stack")
                        .tag(SidebarSelection.smartCollection(collection.id))
                        .help("Open smart collection “\(collection.name)”")
                        .accessibilityLabel("Smart collection \(collection.name)")
                }
                if hasMoreCollections {
                    Button {
                        onManageSmartCollections?()
                    } label: {
                        Label("All Smart Collections…", systemImage: "rectangle.stack.badge.person.crop")
                    }
                    .accessibilityLabel("Show all smart collections")
                }
            } header: {
                Text("Smart Collections")
                    .font(AppDesign.Typography.compactLabel)
                    .textCase(.uppercase)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    /// The Import menu and, when watch folders run, the recent-imports button,
    /// as separate toolbar items: inside one HStack the Recent Imports button
    /// drew no icon (#178), and the Import menu exposed its raw symbol name as
    /// its title (#194).
    @ToolbarContentBuilder
    private var importToolbarItems: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button(action: onImport) {
                    Label("Import File…", systemImage: "doc.badge.plus")
                }
                .keyboardShortcut("i", modifiers: .command)
                if let onArchiveImport {
                    Button(action: onArchiveImport) {
                        Label("Import Strava Archive…", systemImage: "archivebox")
                    }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                }
            } label: {
                Label {
                    Text("Import")
                } icon: {
                    DecorativeMenuSymbol.image(systemName: "plus")
                }
            }
            .help("Import a workout file or Strava archive")
            .accessibilityLabel("Import")
        }
        if let watchFolderCoordinator {
            ToolbarItem(placement: .primaryAction) {
                RecentImportsToolbarButton(coordinator: watchFolderCoordinator)
            }
        }
    }

    var body: some View {
        List(selection: $selection) {
            Section {
                Label {
                    HStack {
                        Text("All Runs")
                        Spacer()
                        if libraryCount > 0 {
                            Text("\(libraryCount)")
                                .font(AppDesign.Typography.compactLabel)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                } icon: {
                    Image(systemName: "list.bullet")
                }
                .tag(SidebarSelection.allRuns)
                .help("Browse, search, and organise your full local library")
                .accessibilityLabel("All Runs, \(libraryCount) runs")

                Label("Personal Heatmap", systemImage: "square.grid.3x3.fill")
                    .tag(SidebarSelection.personalHeatmap)
                    .help("Show where you run most often across your local library (⌘⇧H)")
                    .accessibilityLabel("Personal Heatmap")
                    .accessibilityHint("Shows a density map of places you have run across your workout library")

                Label("Trends", systemImage: "chart.bar.xaxis")
                    .tag(SidebarSelection.trends)
                    .help("Analyse your whole library over time (⌘⇧R)")
                    .accessibilityLabel("Trends")
                    .accessibilityHint("Shows distance, pace, heart rate, and ascent trends across your workout library over time")

                Label("Records", systemImage: "stopwatch")
                    .tag(SidebarSelection.personalRecords)
                    .help("Show your fastest fixed-distance windows, longest run, and biggest ascent across your local library (⌘⇧P)")
                    .accessibilityLabel("Records")
                    .accessibilityHint("Shows personal records across your workout library, scoped to the whole library or a filtered subset")

                Label("Routes", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
                    .tag(SidebarSelection.routeGroups)
                    .help("Group runs that follow the same route and show progression on each (⌘⇧G)")
                    .accessibilityLabel("Routes")
                    .accessibilityHint("Groups runs that follow substantially the same route and shows pace progression on each route")
            } header: {
                Text("Library")
                    .font(AppDesign.Typography.compactLabel)
                    .textCase(.uppercase)
                    .foregroundStyle(.tertiary)
            }

            smartCollectionsSection

            let bounded = sections

            if !bounded.favorites.isEmpty {
                Section {
                    ForEach(bounded.favorites) { workout in
                        WorkoutRow(workout: workout, showsFavorite: true)
                            .tag(SidebarSelection.workout(workout.id))
                            .contextMenu {
                                Button(role: .destructive) {
                                    workoutToDelete = workout
                                } label: {
                                    Label("Delete Run", systemImage: "trash")
                                }
                            }
                    }
                    if WorkoutLibrarySidebarPolicy.hasMoreFavorites(favoriteCount: totalFavoriteCount) {
                        Button {
                            onShowAllFavorites?()
                        } label: {
                            Label("All Favourites…", systemImage: "star")
                        }
                        .accessibilityLabel("Show all favourites in All Runs")
                    }
                } header: {
                    Text("Favourites")
                        .font(AppDesign.Typography.compactLabel)
                        .textCase(.uppercase)
                        .foregroundStyle(.tertiary)
                }
            }

            if !bounded.recent.isEmpty {
                Section {
                    ForEach(bounded.recent) { workout in
                        WorkoutRow(workout: workout)
                            .tag(SidebarSelection.workout(workout.id))
                            .contextMenu {
                                Button(role: .destructive) {
                                    workoutToDelete = workout
                                } label: {
                                    Label("Delete Run", systemImage: "trash")
                                }
                            }
                    }
                } header: {
                    Text("Recent")
                        .font(AppDesign.Typography.compactLabel)
                        .textCase(.uppercase)
                        .foregroundStyle(.tertiary)
                }
            }

            if let selected = bounded.selectedOverflow {
                Section {
                    WorkoutRow(workout: selected)
                        .tag(SidebarSelection.workout(selected.id))
                        .contextMenu {
                            Button(role: .destructive) {
                                workoutToDelete = selected
                            } label: {
                                Label("Delete Run", systemImage: "trash")
                            }
                        }
                } header: {
                    Text("Selected Run")
                        .font(AppDesign.Typography.compactLabel)
                        .textCase(.uppercase)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 220, ideal: 248, max: 320)
        .onDeleteCommand {
            if case .workout(let id) = selection,
               let workout = workoutWithID(id) {
                workoutToDelete = workout
            }
        }
        .navigationTitle("RunPlay Studio")
        .toolbar {
            importToolbarItems
        }
        .alert("Delete Run", isPresented: Binding(
            get: { workoutToDelete != nil },
            set: { if !$0 { workoutToDelete = nil } }
        )) {
            Button("Cancel", role: .cancel) { workoutToDelete = nil }
            Button("Delete", role: .destructive) {
                if let workout = workoutToDelete {
                    onDelete?(workout)
                }
                workoutToDelete = nil
            }
        } message: {
            if let workout = workoutToDelete {
                Text("Delete RunPlay Studio’s stored copy of \"\(workout.displayName)\"? The original imported file will not be changed.")
            }
        }
    }
}

// MARK: - Workout Row

struct WorkoutRow: View {
    let workout: WorkoutSummary
    var showsFavorite: Bool = false

    var body: some View {
        HStack(spacing: AppDesign.Spacing.medium) {
            Image(systemName: showsFavorite ? "star.fill" : "figure.run.circle.fill")
                .font(.title3)
                .foregroundStyle(showsFavorite ? Color.yellow.opacity(0.9) : accentColor)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AppDesign.Spacing.xSmall) {
                Text(workout.displayName)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: AppDesign.Spacing.small) {
                    metricPill(icon: "figure.run", value: workout.summary.formattedDistance)
                    metadataSeparator
                    metricPill(icon: "clock", value: workout.summary.formattedElapsed)
                        .help("Elapsed time, including pauses and recording gaps.")
                        .accessibilityLabel("Elapsed \(workout.summary.formattedElapsed)")

                    if let avgHR = AverageHeartRateDisplay.value(for: workout.summary) {
                        metadataSeparator
                        metricPill(
                            icon: "heart.fill",
                            value: DisplayFormatter.formatHeartRate(avgHR),
                            color: AppDesign.MetricColor.heartRate
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, AppDesign.Spacing.xSmall)
        .help(workout.displayName)
    }

    private func metricPill(icon: String, value: String, color: Color = .secondary) -> some View {
        HStack(spacing: AppDesign.Spacing.xxSmall) {
            Image(systemName: icon)
                .font(AppDesign.Typography.compactLabel)
                .foregroundStyle(color.opacity(0.8))
            Text(value)
                .font(AppDesign.Typography.compactLabel)
                .foregroundStyle(color)
                .lineLimit(1)
        }
    }

    private var metadataSeparator: some View {
        Text("·")
            .font(AppDesign.Typography.compactLabel)
            .foregroundStyle(.quaternary)
            .accessibilityHidden(true)
    }

    private var accentColor: Color {
        if AverageHeartRateDisplay.value(for: workout.summary) != nil {
            return AppDesign.MetricColor.heartRate.opacity(0.6)
        }
        return AppDesign.MetricColor.distance.opacity(0.4)
    }
}
