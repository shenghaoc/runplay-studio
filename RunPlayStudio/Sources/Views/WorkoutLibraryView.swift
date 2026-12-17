import AppKit
import SwiftUI
import RunPlayCore

/// All Runs workspace: searchable, filterable library table.
struct WorkoutLibraryView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var viewModel: WorkoutLibraryViewModel
    @ObservedObject var organization: LibraryOrganizationModel

    @State private var workoutToDelete: WorkoutSummary?
    @State private var metadataEditorWorkout: WorkoutSummary?
    @State private var tagEditorWorkoutIDs: Set<UUID>?
    @State private var showManageTags = false
    @State private var showCreateTag = false
    @State private var showSaveCollection = false
    @State private var collectionToDelete: WorkoutSmartCollection?
    @State private var collectionDeleteError: String?
    @State private var createTagName = ""
    @State private var createTagColor: WorkoutTagColor = .default
    @FocusState private var searchFocused: Bool

    private var canOpenSelection: Bool {
        viewModel.tableSelection.count == 1
            && viewModel.tableSelection.first.map { selectedID in
                appState.workouts.contains { $0.id == selectedID }
            } == true
    }

    private var persistedSelection: Set<UUID> {
        viewModel.tableSelection.intersection(appState.libraryWorkoutIDs)
    }

    private var isPresentingCommandBlockingUI: Bool {
        workoutToDelete != nil
            || metadataEditorWorkout != nil
            || tagEditorWorkoutIDs != nil
            || showManageTags
            || showCreateTag
            || showSaveCollection
            || appState.showSmartCollectionsManager
            || collectionToDelete != nil
            || collectionDeleteError != nil
    }

    private var libraryActions: LibraryActions {
        LibraryActions(
            isAvailable: { true },
            focusSearch: { searchFocused = true },
            canOpenSelection: { canOpenSelection },
            openSelection: openSelectedWorkout,
            canEditTags: { !persistedSelection.isEmpty },
            editTags: {
                guard !persistedSelection.isEmpty else { return }
                organization.organizationEditError = nil
                tagEditorWorkoutIDs = persistedSelection
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            controls
            Divider()
            content
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle(navigationTitle)
        .focusSection()
        .focusedSceneValue(\.libraryActions, libraryActions)
        .blocksBackgroundCommands(isPresentingCommandBlockingUI)
        .onReceive(viewModel.objectWillChange) { _ in
            appState.requestSessionSave()
        }
        .onExitCommand {
            if searchFocused, !viewModel.searchText.isEmpty {
                viewModel.clearSearch()
            }
        }
        .alert("Delete Run", isPresented: Binding(
            get: { workoutToDelete != nil },
            set: { if !$0 { workoutToDelete = nil } }
        )) {
            Button("Cancel", role: .cancel) { workoutToDelete = nil }
            Button("Delete", role: .destructive) {
                if let workout = workoutToDelete {
                    Task { await appState.deleteWorkout(id: workout.id) }
                }
                workoutToDelete = nil
            }
        } message: {
            if let workout = workoutToDelete {
                Text("Delete RunPlay Studio’s stored copy of \"\(workout.displayName)\"? The original imported file will not be changed.")
            }
        }
        .sheet(item: $metadataEditorWorkout) { workout in
            WorkoutMetadataEditorSheet(
                workout: workout,
                onCancel: { metadataEditorWorkout = nil },
                onSave: { name, notes in
                    Task {
                        let ok = await organization.updateWorkoutMetadata(
                            workoutID: workout.id,
                            name: name,
                            notes: notes
                        )
                        if ok {
                            metadataEditorWorkout = nil
                        }
                    }
                },
                errorMessage: Binding(
                    get: { organization.metadataEditError },
                    set: { organization.metadataEditError = $0 }
                )
            )
        }
        .sheet(isPresented: Binding(
            get: { tagEditorWorkoutIDs != nil },
            set: { if !$0 { tagEditorWorkoutIDs = nil } }
        )) {
            tagEditorSheet
        }
        .sheet(isPresented: $showManageTags) {
            ManageTagsSheet(
                tags: organization.tags,
                assignmentCounts: assignmentCounts,
                onClose: { showManageTags = false },
                onCreate: { name, color in
                    let tag = await organization.createTag(name: name, color: color)
                    return tag != nil
                },
                onUpdate: { id, name, color in
                    let tag = await organization.updateTag(id: id, name: name, color: color)
                    return tag != nil
                },
                onDelete: { id in
                    await organization.deleteTag(id: id)
                },
                onReorder: { ids in
                    await organization.reorderTags(ids)
                },
                errorMessage: Binding(
                    get: { organization.organizationEditError },
                    set: { organization.organizationEditError = $0 }
                )
            )
        }
        .sheet(isPresented: $showCreateTag) {
            createTagSheet
        }
        .sheet(isPresented: $showSaveCollection) {
            SaveSmartCollectionSheet(
                suggestedSummary: WorkoutSmartCollectionQuerySummary.make(
                    query: viewModel.currentSavedQuery(),
                    tagsByID: viewModel.tagsByID
                ),
                onCancel: { showSaveCollection = false },
                onSave: { name in
                    Task {
                        organization.organizationEditError = nil
                        let created = await organization.createSmartCollection(
                            name: name,
                            query: viewModel.currentSavedQuery()
                        )
                        if created != nil {
                            showSaveCollection = false
                        }
                    }
                },
                errorMessage: Binding(
                    get: { organization.organizationEditError },
                    set: { organization.organizationEditError = $0 }
                )
            )
        }
        .sheet(isPresented: $appState.showSmartCollectionsManager) {
            ManageSmartCollectionsSheet(
                collections: organization.smartCollections,
                tagsByID: viewModel.tagsByID,
                onClose: { appState.showSmartCollectionsManager = false },
                onOpen: { id in
                    appState.navigation.showSmartCollection(id: id)
                },
                onRename: { id, name in
                    guard let existing = organization.smartCollections.first(where: { $0.id == id }) else {
                        return false
                    }
                    let updated = await organization.updateSmartCollection(
                        id: id,
                        name: name,
                        query: existing.query
                    )
                    return updated != nil
                },
                onDelete: { id in
                    await organization.deleteSmartCollection(id: id)
                },
                onReorder: { ids in
                    await organization.reorderSmartCollections(ids)
                },
                errorMessage: Binding(
                    get: { organization.organizationEditError },
                    set: { organization.organizationEditError = $0 }
                )
            )
        }
        .alert("Delete Smart Collection", isPresented: Binding(
            get: { collectionToDelete != nil },
            set: { if !$0 { collectionToDelete = nil } }
        )) {
            Button("Cancel", role: .cancel) { collectionToDelete = nil }
            Button("Delete", role: .destructive) {
                guard let collection = collectionToDelete else { return }
                collectionToDelete = nil
                Task { @MainActor in
                    let succeeded = await organization.deleteSmartCollection(id: collection.id)
                    if !succeeded {
                        collectionDeleteError = organization.organizationEditError
                            ?? studioLocalized("The smart collection could not be deleted.")
                    }
                }
            }
        } message: {
            if let collection = collectionToDelete {
                Text("Delete “\(collection.name)”? Workouts and tags are not affected.")
            }
        }
        .alert("Unable to Delete Smart Collection", isPresented: Binding(
            get: { collectionDeleteError != nil },
            set: { if !$0 { collectionDeleteError = nil } }
        )) {
            Button("OK") { collectionDeleteError = nil }
        } message: {
            Text(collectionDeleteError ?? studioLocalized("The smart collection could not be deleted."))
        }
    }

    private var navigationTitle: String {
        if let collection = viewModel.activeSmartCollection {
            return collection.name
        }
        return studioLocalized("All Runs")
    }

    private var assignmentCounts: [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for entry in viewModel.entries {
            for tagID in entry.tagIDs {
                counts[tagID, default: 0] += 1
            }
        }
        return counts
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: AppDesign.Spacing.small) {
                    Text(navigationTitle)
                        .font(.title2.weight(.semibold))
                    if viewModel.isCollectionModified {
                        Text("Modified")
                            .font(AppDesign.Typography.compactLabel.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.2), in: Capsule())
                            .accessibilityLabel("Collection modified")
                    }
                }
                Text(resultSummary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(resultSummary)
            }
            Spacer()
            if case .smartCollection = viewModel.queryContext {
                collectionActions
            }
        }
        .padding(.horizontal, AppDesign.Spacing.large)
        .padding(.vertical, AppDesign.Spacing.medium)
    }

    @ViewBuilder
    private var collectionActions: some View {
        HStack(spacing: AppDesign.Spacing.small) {
            if viewModel.isCollectionModified {
                Button("Revert") {
                    viewModel.revertActiveCollection()
                }
                .help("Restore the saved collection query")
                .accessibilityLabel("Restore the saved collection query")
                Button("Update Collection") {
                    Task { _ = await organization.updateActiveSmartCollectionFromCurrentQuery() }
                }
                .help("Save the current search and filters to this collection")
                .accessibilityLabel("Save the current search and filters to this collection")
                .keyboardShortcut(.defaultAction)
            }
            if let collection = viewModel.activeSmartCollection {
                Button("Rename…") {
                    // Lightweight rename via the manage sheet focused flow.
                    appState.showSmartCollectionsManager = true
                }
                Button("Delete…", role: .destructive) {
                    collectionToDelete = collection
                }
            }
        }
    }

    private var resultSummary: String {
        if viewModel.totalCount == 0 {
            return studioLocalized("No runs in your library")
        }
        if viewModel.filteredCount == viewModel.totalCount {
            return studioLocalized("\(viewModel.totalCount) runs")
        }
        return studioLocalized("\(viewModel.filteredCount) of \(viewModel.totalCount) runs")
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
            HStack(spacing: AppDesign.Spacing.medium) {
                TextField("Search runs", text: $viewModel.searchText)
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                    .accessibilityLabel("Search runs")
                    .frame(maxWidth: 360)
                    .onSubmit { /* keep focus; filtering is live */ }

                Menu {
                    Picker("Sort", selection: $viewModel.sort) {
                        ForEach(WorkoutLibrarySort.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
                .help("Sort library results")

                filterMenu

                if viewModel.hasActiveSearchOrFilters {
                    Button("Clear") {
                        viewModel.clearSearchAndFilters()
                    }
                    .help("Clear search and filters")
                    .accessibilityLabel("Clear search and filters")
                }

                Spacer()

                if organization.canManageOrganization {
                    Menu {
                        Button("Save as Smart Collection…") {
                            organization.organizationEditError = nil
                            showSaveCollection = true
                        }
                        Button("Manage Tags…") {
                            organization.organizationEditError = nil
                            showManageTags = true
                        }
                        Button("Manage Smart Collections…") {
                            organization.organizationEditError = nil
                            appState.showSmartCollectionsManager = true
                        }
                    } label: {
                        Label("Organise", systemImage: "folder.badge.gearshape")
                    }
                    .help("Tags and smart collections")
                }
            }

            if let customDateRange = viewModel.customDateRange {
                customDateRangeRow(customDateRange)
            }

            if viewModel.activeFilterCount > 0 {
                Text("\(viewModel.activeFilterCount) filters active")
                    .font(AppDesign.Typography.compactLabel)
                    .foregroundStyle(.secondary)
            }

            if let bulkLabel = bulkTagActionLabel {
                HStack {
                    Button(bulkLabel) {
                        tagEditorWorkoutIDs = viewModel.persistedSelectedWorkoutIDs(
                            libraryIDs: appState.libraryWorkoutIDs
                        )
                    }
                    Spacer()
                }
            }
        }
        .padding(.horizontal, AppDesign.Spacing.large)
        .padding(.vertical, AppDesign.Spacing.small)
    }

    private var bulkTagActionLabel: String? {
        let ids = viewModel.persistedSelectedWorkoutIDs(libraryIDs: appState.libraryWorkoutIDs)
        guard ids.count > 1 else { return nil }
        return studioLocalized("Edit Tags for \(ids.count) Runs…")
    }

    private var filterMenu: some View {
        Menu {
            Picker("Favourites", selection: $viewModel.favoriteFilter) {
                ForEach(WorkoutLibraryFavoriteFilter.allCases, id: \.self) { filter in
                    Text(filter.displayName).tag(filter)
                }
            }

            Picker("Source", selection: $viewModel.sourceFilter) {
                ForEach(WorkoutLibrarySourceFilter.allCases, id: \.self) { filter in
                    Text(filter.displayName).tag(filter)
                }
            }

            Menu("Date") {
                // Toggles, not Buttons: the menu draws a Toggle row's check
                // mark and exposes it as the item's AX mark character, so the
                // active range is marked. Choosing a row applies its range
                // even when it is already checked, as the Buttons did.
                Toggle("All Time", isOn: dateMenuCheck(.allTime))
                Toggle("Last 30 Days", isOn: dateMenuCheck(.last30Days))
                Toggle("Last 90 Days", isOn: dateMenuCheck(.last90Days))
                Toggle("Current Calendar Year", isOn: dateMenuCheck(.currentCalendarYear))
                Toggle("Custom Date Range…", isOn: dateMenuCheck(.customRange))
            }

            Divider()

            Toggle(
                "Has Heart Rate",
                isOn: Binding(
                    get: { viewModel.dataFilters.requiresHeartRate },
                    set: { value in
                        var filters = viewModel.dataFilters
                        filters.requiresHeartRate = value
                        viewModel.dataFilters = filters
                    }
                )
            )
            Toggle(
                "Has Corrected Elevation",
                isOn: Binding(
                    get: { viewModel.dataFilters.requiresCorrectedElevation },
                    set: { value in
                        var filters = viewModel.dataFilters
                        filters.requiresCorrectedElevation = value
                        viewModel.dataFilters = filters
                    }
                )
            )
            Toggle(
                "Has Recorded Laps",
                isOn: Binding(
                    get: { viewModel.dataFilters.requiresRecordedLaps },
                    set: { value in
                        var filters = viewModel.dataFilters
                        filters.requiresRecordedLaps = value
                        viewModel.dataFilters = filters
                    }
                )
            )

            Divider()
            tagFilterMenu

            Divider()
            routeFilterMenu

            Divider()
            Button("Clear Filters") { viewModel.clearFilters() }
                .help("Clear all active filters")
                .accessibilityLabel("Clear all active filters")
        } label: {
            Label(
                viewModel.activeFilterCount > 0
                    ? "Filters (\(viewModel.activeFilterCount))"
                    : "Filters",
                systemImage: "line.3.horizontal.decrease.circle"
            )
        }
        .help("Filter the library")
    }

    /// The check mark on `choice`'s row in the Date submenu, read from and
    /// written to the library's date filter. Custom Date Range… takes the
    /// From and To pickers' dates.
    private func dateMenuCheck(_ choice: WorkoutLibraryDateMenuChoice) -> Binding<Bool> {
        choice.menuCheck(
            filter: { viewModel.dateFilter },
            customRange: { (viewModel.customDateStart, viewModel.customDateEnd) },
            setFilter: { viewModel.dateFilter = $0 }
        )
    }

    /// The From and To row under the controls while a custom date range is
    /// active. A `DatePicker` inside a macOS menu is drawn as a disabled item,
    /// so the range is edited here, in a row like the Personal Heatmap's,
    /// rather than under Filters ▸ Date. Each bound has a checkbox: a smart
    /// collection's one-sided range shows its open side unchecked, and the
    /// side stays open while the other one is edited.
    private func customDateRangeRow(_ range: WorkoutLibraryCustomDateRange) -> some View {
        HStack(spacing: AppDesign.Spacing.large) {
            customDateBoundControls(
                .start,
                in: range,
                title: Text("From"),
                pickerLabel: Text("Custom range start"),
                help: Text("Limit the range to runs on or after the From date")
            )
            customDateBoundControls(
                .end,
                in: range,
                title: Text("To"),
                pickerLabel: Text("Custom range end"),
                help: Text("Limit the range to runs on or before the To date")
            )
            Spacer()
        }
    }

    private func customDateBoundControls(
        _ bound: WorkoutLibraryCustomDateRange.Bound,
        in range: WorkoutLibraryCustomDateRange,
        title: Text,
        pickerLabel: Text,
        help: Text
    ) -> some View {
        // The only bound that is on stays on: a custom range keeps a date.
        let isLocked = range.includes(bound) && !range.canExclude(bound)
        return HStack(spacing: AppDesign.Spacing.small) {
            Toggle(isOn: customDateBoundIncluded(bound)) { title }
                .toggleStyle(.checkbox)
                .disabled(isLocked)
                .help(
                    isLocked
                        ? Text("A custom range needs a From or To date. Choose Filters ▸ Date ▸ All Time to include every run.")
                        : help
                )
            // The label names the picker for VoiceOver; the checkbox beside
            // it shows From or To.
            DatePicker(
                selection: customDateBoundDate(bound),
                in: viewModel.customDateSelectableDates(for: bound),
                displayedComponents: .date
            ) {
                pickerLabel
            }
            .labelsHidden()
            .disabled(!range.includes(bound))
        }
    }

    /// The checkbox of one bound of the custom range: on while the bound
    /// limits the range.
    private func customDateBoundIncluded(_ bound: WorkoutLibraryCustomDateRange.Bound) -> Binding<Bool> {
        Binding(
            get: { viewModel.customDateRange?.includes(bound) ?? false },
            set: { viewModel.setCustomDateBound(bound, isIncluded: $0) }
        )
    }

    /// The picker of one bound of the custom range: the bound's date, or its
    /// remembered date while the bound is off.
    private func customDateBoundDate(_ bound: WorkoutLibraryCustomDateRange.Bound) -> Binding<Date> {
        Binding(
            get: {
                viewModel.customDateRange?.pickerDate(for: bound)
                    ?? (bound == .start ? viewModel.customDateStart : viewModel.customDateEnd)
            },
            set: { viewModel.pickCustomDate($0, for: bound) }
        )
    }

    @ViewBuilder
    private var tagFilterMenu: some View {
        Menu("Tags") {
            // While tags are selected neither row is checked: the Match
            // submenus below mark the selection.
            Toggle("Any Tags", isOn: tagMenuCheck(.anyTags))
            Toggle("Untagged Only", isOn: tagMenuCheck(.untaggedOnly))
            if !organization.tags.isEmpty {
                Divider()
                // Toggles, not Buttons with a checkmark image: a macOS menu
                // flattens an HStack label to its first Text and drops the
                // image, but draws a Toggle row's check mark itself and
                // exposes it as the item's AX mark character.
                Menu("Match Any Selected") {
                    ForEach(organization.tags) { tag in
                        Toggle(tag.name, isOn: tagMenuCheck(tag, match: .any))
                    }
                }
                Menu("Match All Selected") {
                    ForEach(organization.tags) { tag in
                        Toggle(tag.name, isOn: tagMenuCheck(tag, match: .all))
                    }
                }
            }
        }
    }

    /// The check mark on `tag`'s row in the `match` submenu, read from and
    /// written to the library's tag filter.
    private func tagMenuCheck(_ tag: WorkoutTag, match: WorkoutLibraryTagMatchMode) -> Binding<Bool> {
        WorkoutLibraryTagFilter.menuCheck(
            for: tag.id,
            match: match,
            filter: { viewModel.tagFilter },
            setFilter: { viewModel.tagFilter = $0 }
        )
    }

    /// The check mark on `choice`'s row in the Tags submenu, read from and
    /// written to the library's tag filter.
    private func tagMenuCheck(_ choice: WorkoutLibraryTagMenuChoice) -> Binding<Bool> {
        choice.menuCheck(
            filter: { viewModel.tagFilter },
            setFilter: { viewModel.tagFilter = $0 }
        )
    }

    /// Route filter submenu: any route, runs not on a route, or one group.
    /// Groups are capped to keep the menu usable; the Routes workspace is
    /// the full browser.
    @ViewBuilder
    private var routeFilterMenu: some View {
        // Derived names are set-level: a name is only disambiguated against the
        // whole sibling set, so derive once over every group and index by id.
        // Deriving over the `prefix(15)` window instead would name a group
        // bare here while the Routes workspace shows it with a token, and
        // deriving per row would re-derive the entire set O(n²) times.
        let names = derivedRouteGroupNames
        // Run count and date span under each name, from one pass over the
        // library entries — the same membership the filter evaluates.
        let details = RouteGroupMenuDetail.details(for: viewModel.entries)
        Menu("Route") {
            Toggle("Any Route", isOn: routeMenuCheck(.anyRoute))
                .accessibilityHint("Do not restrict by route")
            Toggle("Not on a Route", isOn: routeMenuCheck(.ungroupedOnly))
                .accessibilityHint("Show runs that are not currently on any route")
            let candidates = viewModel.routeGroups.prefix(15)
            if !candidates.isEmpty {
                Divider()
                ForEach(Array(candidates)) { group in
                    // A Toggle, not a Button with a checkmark image: the
                    // menu draws its own checkmark (and VoiceOver reports
                    // the state), while the label's first Text becomes the
                    // item title and the second its subtitle. An HStack
                    // label would flatten the subtitle away. Choosing the
                    // checked route again keeps it selected.
                    Toggle(isOn: Binding(
                        get: { viewModel.routeFilter == .group(group.id) },
                        set: { _ in viewModel.routeFilter = .group(group.id) }
                    )) {
                        Text(Self.routeFilterMenuName(for: group, derivedNames: names))
                        if let detail = details[group.id] {
                            Text(detail.subtitle())
                        }
                    }
                    .accessibilityHint("Show only runs on this route")
                }
            }
        }
    }

    /// The check mark on `choice`'s row in the Route submenu, read from and
    /// written to the library's route filter.
    private func routeMenuCheck(_ choice: WorkoutLibraryRouteMenuChoice) -> Binding<Bool> {
        choice.menuCheck(
            filter: { viewModel.routeFilter },
            setFilter: { viewModel.routeFilter = $0 }
        )
    }

    /// Collision-aware derived names for every route group, computed from the
    /// persisted representative summaries (no snapshot loads on the filter
    /// path).
    private var derivedRouteGroupNames: [UUID: String] {
        WorkoutRouteGroup.derivedDisplayNames(
            for: viewModel.routeGroups,
            loopClosureDistanceMeters: WorkoutRouteGroup.defaultLoopClosureDistanceMeters
        )
    }

    /// Menu label for one route group: the user name, else its entry in the
    /// set-level derived names, else the plain fallback.
    static func routeFilterMenuName(
        for group: WorkoutRouteGroup,
        derivedNames: [UUID: String]
    ) -> String {
        if let name = group.name, !name.isEmpty {
            return name
        }
        return derivedNames[group.id]
            ?? String(localized: "route_group.unnamed", defaultValue: "Route", bundle: .main)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch viewModel.loadState {
        case .idle:
            ProgressView("Loading library…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("Loading library")
        case .loading:
            if viewModel.resultIDs.isEmpty {
                ProgressView("Loading library…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Loading library")
            } else {
                libraryTable
            }
        case .emptyLibrary:
            emptyLibraryState
        case .emptySearch(let query):
            emptySearchState(query: query)
        case .emptyFilters:
            emptyFiltersState
        case .failed(let message):
            VStack(spacing: AppDesign.Spacing.medium) {
                Text("Could not update results")
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Retry") { viewModel.retryQuery() }
                    .help("Retry loading the library")
                    .accessibilityLabel("Retry loading the library")
                    .keyboardShortcut(.defaultAction)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding()
        case .ready:
            libraryTable
        }
    }

    private var emptyLibraryState: some View {
        VStack(spacing: AppDesign.Spacing.medium) {
            Image(systemName: "figure.run")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("No runs yet")
                .font(.title3.weight(.semibold))
            Text("Import a GPX, TCX, FIT, or JSON file, a Strava archive, or an Apple Health export.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack {
                Button("Import File…") { appState.showImporter = true }
                    .keyboardShortcut("i", modifiers: .command)
                    .help("Import a GPX, TCX, FIT, or JSON workout file")
                    .accessibilityLabel("Import workout file")
                Button("Import Strava Archive…") { appState.showArchiveImporter = true }
                    .help("Import workouts from a Strava bulk-export archive")
                    .accessibilityLabel("Import Strava Archive")
                Button("Import Apple Health Export…") { appState.showAppleHealthImporter = true }
                    .help("Review and import workouts from an Apple Health export.zip")
                    .accessibilityLabel("Import Apple Health Export")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func emptySearchState(query: String) -> some View {
        VStack(spacing: AppDesign.Spacing.medium) {
            Text("No runs match “\(query)”")
                .font(.title3.weight(.semibold))
            Button("Clear Search") { viewModel.clearSearch() }
                .help("Clear search query")
                .accessibilityLabel("Clear search query")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var emptyFiltersState: some View {
        VStack(spacing: AppDesign.Spacing.medium) {
            Text("No runs match the selected filters.")
                .font(.title3.weight(.semibold))
            Button("Clear Filters") { viewModel.clearFilters() }
                .help("Clear all active filters")
                .accessibilityLabel("Clear all active filters")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    /// One run's open, favourite, details, tags and delete actions, or tag
    /// editing for several library runs.
    @ViewBuilder
    private func libraryContextMenu(for ids: Set<UUID>) -> some View {
        let persisted = ids.intersection(appState.libraryWorkoutIDs)
        if ids.count == 1, let id = ids.first,
           let entry = viewModel.entry(for: id),
           let workout = appState.workout(id: id) {
            Button("Open") { appState.navigation.openWorkoutFromLibrary(workout) }
            Divider()
            if organization.canFavorite(workout) {
                Button(entry.isFavorite ? "Unfavourite" : "Favourite") {
                    Task { await organization.setFavorite(!entry.isFavorite, workoutID: id) }
                }
            } else {
                Button("Favourite") {}
                    .disabled(true)
                    .help("Favourites apply to imported library workouts, not bundled demos.")
            }
            if organization.canEditLibraryMetadata(workout) {
                Button("Edit Details…") {
                    organization.metadataEditError = nil
                    metadataEditorWorkout = workout
                }
            } else {
                Button("Edit Details…") {}
                    .disabled(true)
                    .help("Details can only be edited for imported library workouts.")
            }
            if organization.canTag(workout) {
                Button("Edit Tags…") {
                    organization.organizationEditError = nil
                    tagEditorWorkoutIDs = [id]
                }
            } else {
                Button("Edit Tags…") {}
                    .disabled(true)
                    .help("Tags apply to imported library workouts, not bundled demos.")
            }
            Divider()
            Button("Delete", role: .destructive) {
                workoutToDelete = workout
            }
        } else if persisted.count > 1 {
            Button("Edit Tags for \(persisted.count) Runs…") {
                organization.organizationEditError = nil
                tagEditorWorkoutIDs = persisted
            }
        }
    }

    private var libraryTable: some View {
        Table(viewModel.matchingEntries, selection: $viewModel.tableSelection) {
            TableColumn("") { entry in
                Image(systemName: entry.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(entry.isFavorite ? Color.yellow : Color.secondary)
                    .accessibilityLabel(entry.isFavorite ? "Favourite" : "Not a favourite")
            }
            .width(24)

            TableColumn("Date") { entry in
                Text(Self.formatDate(entry.startDate))
                    .font(.body.monospacedDigit())
                    .accessibilityLabel(Self.formatDate(entry.startDate))
            }
            .width(min: 100, ideal: Self.dateColumnWidth())

            TableColumn("Name") { entry in
                Text(entry.displayName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(entry.notes ?? entry.displayName)
                    .accessibilityLabel(entry.displayName)
            }
            .width(min: 140, ideal: 220)

            TableColumn("Tags") { entry in
                let tags = entry.tagIDs.compactMap { viewModel.tagsByID[$0] }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                WorkoutTagChipRow(tags: tags)
            }
            .width(min: 100, ideal: 160)

            TableColumn("Distance") { entry in
                Text(Self.formatDistance(entry.totalDistanceMeters))
                    .font(.body.monospacedDigit())
            }
            .width(min: 80, ideal: 90)

            TableColumn("Active Pace") { entry in
                Text(Self.formatPace(entry.activePaceSecondsPerKilometer))
                    .font(.body.monospacedDigit())
            }
            .width(min: 90, ideal: 100)

            TableColumn("Elapsed") { entry in
                Text(Self.formatElapsed(entry.totalElapsedSeconds))
                    .font(.body.monospacedDigit())
            }
            .width(min: 70, ideal: 80)

            TableColumn("Source") { entry in
                Text(entry.source.displayName)
            }
            .width(min: 50, ideal: 60)

            TableColumn("Device") { entry in
                Text(entry.deviceName ?? studioLocalized("Unavailable"))
                    .lineLimit(1)
                    .foregroundStyle(entry.deviceName == nil ? .secondary : .primary)
                    .accessibilityLabel(entry.deviceName ?? studioLocalized("Device unavailable"))
            }
            .width(min: 80, ideal: 120)
        }
        .accessibilityLabel(
            viewModel.tableSelection.isEmpty
                ? "All Runs table"
                : "All Runs table, \(viewModel.tableSelection.count) selected"
        )
        .contextMenu(forSelectionType: UUID.self) { ids in
            libraryContextMenu(for: ids)
        } primaryAction: { ids in
            // Double-click opens the clicked workout even if multi-selected.
            if let id = ids.first,
               let workout = appState.workout(id: id) {
                appState.navigation.openWorkoutFromLibrary(workout)
            }
        }
        .onDeleteCommand {
            // Delete only when exactly one row is selected.
            guard viewModel.tableSelection.count == 1,
                  let id = viewModel.tableSelection.first,
                  let workout = appState.workout(id: id) else {
                return
            }
            workoutToDelete = workout
        }
        .onKeyPress(.return) {
            // Return opens only when exactly one workout is selected.
            guard libraryActions.canOpenSelection() else {
                return .ignored
            }
            libraryActions.openSelection()
            return .handled
        }
        .focusable()
        .padding(.horizontal, AppDesign.Spacing.small)
    }

    private func openSelectedWorkout() {
        guard viewModel.tableSelection.count == 1,
              let id = viewModel.tableSelection.first,
              let workout = appState.workout(id: id) else {
            return
        }
        appState.navigation.openWorkoutFromLibrary(workout)
    }

    // MARK: - Tag editor sheets

    @ViewBuilder
    private var tagEditorSheet: some View {
        if let ids = tagEditorWorkoutIDs {
            if ids.count == 1, let id = ids.first {
                WorkoutTagEditorSheet(
                    availableTags: organization.tags,
                    initialSelected: viewModel.entry(for: id)?.tagIDs ?? [],
                    title: studioLocalized("Edit Tags"),
                    onCancel: { tagEditorWorkoutIDs = nil },
                    onSave: { selected in
                        Task {
                            let ok = await organization.setTags(selected, forWorkoutID: id)
                            if ok { tagEditorWorkoutIDs = nil }
                        }
                    },
                    onCreateTag: {
                        // Dismiss the tag editor before presenting the create
                        // sheet; SwiftUI cannot reliably stack both sheets
                        // from the same parent presentation transaction.
                        tagEditorWorkoutIDs = nil
                        Task { @MainActor in
                            await Task.yield()
                            showCreateTag = true
                        }
                    },
                    onManageTags: {
                        tagEditorWorkoutIDs = nil
                        showManageTags = true
                    },
                    errorMessage: Binding(
                        get: { organization.organizationEditError },
                        set: { organization.organizationEditError = $0 }
                    )
                )
            } else {
                let states = bulkStates(for: ids)
                BulkWorkoutTagEditorSheet(
                    availableTags: organization.tags,
                    workoutCount: ids.count,
                    initialStates: states,
                    onCancel: { tagEditorWorkoutIDs = nil },
                    onSave: { add, remove in
                        Task {
                            let ok = await organization.updateTags(
                                workoutIDs: ids,
                                addTagIDs: add,
                                removeTagIDs: remove
                            )
                            if ok { tagEditorWorkoutIDs = nil }
                        }
                    },
                    errorMessage: Binding(
                        get: { organization.organizationEditError },
                        set: { organization.organizationEditError = $0 }
                    )
                )
            }
        }
    }

    private func bulkStates(for workoutIDs: Set<UUID>) -> [UUID: BulkTagState] {
        var result: [UUID: BulkTagState] = [:]
        for tag in organization.tags {
            var applied = 0
            for id in workoutIDs {
                if viewModel.entry(for: id)?.tagIDs.contains(tag.id) == true {
                    applied += 1
                }
            }
            if applied == 0 {
                result[tag.id] = .noneApplied
            } else if applied == workoutIDs.count {
                result[tag.id] = .allApplied
            } else {
                result[tag.id] = .mixed
            }
        }
        return result
    }

    private var createTagSheet: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.medium) {
            Text("Create Tag")
                .font(.title2.weight(.semibold))
            TextField("Tag name", text: $createTagName)
                .textFieldStyle(.roundedBorder)
            Picker("Color", selection: $createTagColor) {
                ForEach(WorkoutTagColor.allCases, id: \.self) { color in
                    Text(color.displayName).tag(color)
                }
            }
            if let error = organization.organizationEditError {
                Text(error)
                    .foregroundStyle(.red)
                    .font(.callout)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    showCreateTag = false
                    createTagName = ""
                }
                .keyboardShortcut(.cancelAction)
                Button("Create") {
                    Task {
                        let tag = await organization.createTag(name: createTagName, color: createTagColor)
                        if tag != nil {
                            createTagName = ""
                            createTagColor = .default
                            showCreateTag = false
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(createTagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(AppDesign.Spacing.large)
        .frame(minWidth: 360)
    }

    // MARK: - Formatting

    private static let missing = "—"

    private static func formatDate(_ date: Date?) -> String {
        guard let date else { return missing }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    /// Wide enough for the longest date `locale` writes. The widest month and
    /// day numerals, with a morning and an evening time, are formatted the way
    /// the cells format a date and measured, so "2026年6月25日 下午3:49" is not
    /// cut to "2026年6月25日 1…". Cells always use the app's language; `locale`
    /// is a parameter so a test can size the column for each language.
    static func dateColumnWidth(locale: Locale = .autoupdatingCurrent) -> CGFloat {
        let calendar = Calendar.current
        let samples = [10, 22].compactMap { hour in
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: hour, minute: 28))
        }
        let style = Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale)
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let text = TextMeasure.widest(of: samples.map { $0.formatted(style) }, font: font)
        return max(130, text + 12)
    }

    private static func formatDistance(_ meters: Double) -> String {
        guard meters.isFinite, meters > 0 else { return missing }
        return DisplayFormatter.formatDistance(meters)
    }

    private static func formatPace(_ secondsPerKm: Double) -> String {
        guard secondsPerKm.isFinite, secondsPerKm > 0 else { return missing }
        return DisplayFormatter.formatPace(secondsPerKm)
    }

    private static func formatElapsed(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return missing }
        return DisplayFormatter.formatDuration(seconds)
    }
}

// MARK: - Metadata editor

struct WorkoutMetadataEditorSheet: View {
    let workout: WorkoutSummary
    let onCancel: () -> Void
    let onSave: (String?, String?) -> Void
    @Binding var errorMessage: String?

    @State private var name: String
    @State private var notes: String
    @FocusState private var focusedField: Field?

    private enum Field { case name, notes }

    private let policy = WorkoutMetadataEditingPolicy.default

    init(
        workout: WorkoutSummary,
        onCancel: @escaping () -> Void,
        onSave: @escaping (String?, String?) -> Void,
        errorMessage: Binding<String?>
    ) {
        self.workout = workout
        self.onCancel = onCancel
        self.onSave = onSave
        self._errorMessage = errorMessage
        _name = State(initialValue: workout.metadata.name ?? "")
        _notes = State(initialValue: workout.metadata.notes ?? "")
    }

    private var isChanged: Bool {
        let originalName = workout.metadata.name ?? ""
        let originalNotes = workout.metadata.notes ?? ""
        return name != originalName || notes != originalNotes
    }

    private var validationError: String? {
        do {
            _ = try policy.normalize(name: name, notes: notes)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private var canSave: Bool {
        isChanged && validationError == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.medium) {
            Text("Edit Details")
                .font(.title2.weight(.semibold))

            Text("Name")
                .font(.headline)
            TextField("Workout name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focusedField, equals: .name)
                .accessibilityLabel("Workout name")
            Text("Up to \(policy.maxNameScalars) characters. Leave empty for automatic naming.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Text("Notes")
                .font(.headline)
            TextEditor(text: $notes)
                .font(.body)
                .frame(minHeight: 140)
                .border(Color.secondary.opacity(0.3))
                .focused($focusedField, equals: .notes)
                .accessibilityLabel("Workout notes")
            Text("Up to \(policy.maxNotesScalars) characters.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let validationError {
                Text(validationError)
                    .foregroundStyle(.red)
                    .font(.callout)
            }
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .font(.callout)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    onSave(name, notes)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(AppDesign.Spacing.large)
        .frame(minWidth: 420, minHeight: 360)
        .onAppear { focusedField = .name }
    }
}
