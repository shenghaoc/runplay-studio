import SwiftUI
import RunPlayCore

/// All Runs workspace: searchable, filterable library table.
struct WorkoutLibraryView: View {
    @Bindable var appState: AppState
    @Bindable var viewModel: WorkoutLibraryViewModel
    var organization: LibraryOrganizationModel

    @State private var workoutToDelete: WorkoutSummary?
    @State private var tagEditorWorkoutIDs: Set<UUID>?
    @State private var showManageTags = false
    @State private var showSaveCollection = false
    @State private var collectionToDelete: WorkoutSmartCollection?
    @State private var collectionDeleteError: String?
    @State private var collectionToRename: WorkoutSmartCollection?
    @State private var collectionNameDraft = ""
    /// A failed rename that waits until the name alert has closed.
    @State private var pendingRenameError: String?
    @State private var collectionRenameError: String?
    @FocusState private var searchFocused: Bool
    static let inspectorStorageKey = "runplay.libraryInspector"
    /// The inspector's state is per window, and it starts closed.
    @SceneStorage(inspectorStorageKey) private var showsInspector = false
    @State private var nameFocusRequest: UUID?
    /// Tells this page's menu actions from those of an earlier page.
    @State private var pageID = UUID()

    init(appState: AppState, viewModel: WorkoutLibraryViewModel, organization: LibraryOrganizationModel) {
        self.appState = appState
        self.viewModel = viewModel
        self.organization = organization
    }

    private var detailsEditor: WorkoutDetailsEditor { appState.detailsEditor }

    /// The one selected run, which the inspector shows.
    private var inspectedWorkout: WorkoutSummary? {
        guard viewModel.tableSelection.count == 1, let id = viewModel.tableSelection.first else { return nil }
        return appState.workout(id: id)
    }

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
            || tagEditorWorkoutIDs != nil
            || showManageTags
            || showSaveCollection
            || appState.showSmartCollectionsManager
            || collectionToDelete != nil
            || collectionDeleteError != nil
            || collectionToRename != nil
            || collectionRenameError != nil
    }

    private var libraryActions: LibraryActions {
        LibraryActions(
            owners: [ObjectIdentifier(appState), ObjectIdentifier(viewModel), ObjectIdentifier(organization)],
            pageID: pageID,
            isAvailable: { appState.workspaceMode == .workoutLibrary },
            focusSearch: { searchFocused = true },
            canOpenSelection: { canOpenSelection },
            openSelection: openSelectedWorkout,
            canEditTags: { !persistedSelection.isEmpty },
            editTags: {
                guard !persistedSelection.isEmpty else { return }
                openTagEditor(for: persistedSelection)
            }
        )
    }

    /// The search field's tokens: the tags that the Tags filter selects.
    private var tagTokens: Binding<[WorkoutTag]> {
        Binding(
            get: { viewModel.tagFilter.tokenTags(from: organization.tags) },
            set: { viewModel.tagFilter = viewModel.tagFilter.settingTokenTags($0) }
        )
    }

    /// Opens the tag editor without the error of an earlier edit.
    private func openTagEditor(for workoutIDs: Set<UUID>) {
        organization.organizationEditError = nil
        tagEditorWorkoutIDs = workoutIDs
    }

    var body: some View {
        VStack(spacing: 0) {
            if viewModel.activeSmartCollection != nil {
                collectionBar
                Divider()
            }
            controls
                // A long line wraps before the results get their space.
                .layoutPriority(1)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(AppDesign.workspaceBackground)
        .navigationTitle(navigationTitle)
        .navigationSubtitle(resultSummary)
        .focusSection()
        .focusedSceneValue(\.libraryActions, libraryActions)
        .blocksBackgroundCommands(isPresentingCommandBlockingUI)
        // The system search field of the window toolbar. A tag of the Tags
        // filter is a token in it, and the field suggests the other tags.
        .searchable(
            text: $viewModel.searchText,
            tokens: tagTokens,
            suggestedTokens: .constant(viewModel.tagFilter.suggestedTokenTags(from: organization.tags)),
            placement: .toolbar,
            prompt: Text("Search runs")
        ) { tag in
            Text(tag.name)
        }
        .searchFocused($searchFocused)
        .onSubmit(of: .search) { viewModel.plainWordSearch.start(in: viewModel) }
        .inspector(isPresented: $showsInspector) {
            inspector
                .inspectorColumnWidth(min: 220, ideal: 260, max: 400)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showsInspector.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.trailing")
                }
                .help("Show or hide the details of the selected run")
            }
        }
        .onChange(of: inspectedWorkout, initial: true) { _, workout in
            detailsEditor.show(workout)
        }
        .onChange(of: showsInspector, initial: true) { _, isShown in
            detailsEditor.isShown = isShown
        }
        .onDisappear {
            detailsEditor.isShown = false
            viewModel.plainWordSearch.cancel()
        }
        .alert("Delete Run", item: $workoutToDelete) { workout in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                Task { await appState.deleteWorkout(id: workout.id) }
            }
        } message: { workout in
            Text("Delete RunPlay Studio’s stored copy of \"\(workout.displayName)\"? The original imported file will not be changed.")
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
                onRename: renameCollection,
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
        .alert("Delete Smart Collection", item: $collectionToDelete) { collection in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                Task { @MainActor in
                    let succeeded = await organization.deleteSmartCollection(id: collection.id)
                    if !succeeded {
                        collectionDeleteError = organization.organizationEditError
                            ?? studioLocalized("The smart collection could not be deleted.")
                    }
                }
            }
        } message: { collection in
            Text("Delete “\(collection.name)”? Workouts and tags are not affected.")
        }
        .alert("Unable to Delete Smart Collection", item: $collectionDeleteError) { _ in
            Button("OK") {}
        } message: { error in
            Text(error)
        }
        .alert("Rename Smart Collection", item: $collectionToRename) { collection in
            TextField("Name", text: $collectionNameDraft)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                let name = collectionNameDraft
                Task {
                    guard await !renameCollection(id: collection.id, name: name) else { return }
                    pendingRenameError = organization.organizationEditError
                        ?? studioLocalized("The smart collection could not be renamed.")
                    if NSApp.windows.allSatisfy({ $0.attachedSheet == nil }) { showRenameError() }
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(collectionNameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        // An alert that opens while the last one is still closing stays empty.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { _ in
            showRenameError()
        }
        .alert("Unable to Rename Smart Collection", item: $collectionRenameError) { _ in
            Button("OK") {}
        } message: { error in
            Text(error)
        }
    }

    private func renameCollection(id: UUID, name: String) async -> Bool {
        guard let existing = organization.smartCollections.first(where: { $0.id == id }) else { return false }
        return await organization.updateSmartCollection(id: id, name: name, query: existing.query) != nil
    }

    private func showRenameError() {
        guard let error = pendingRenameError else { return }
        pendingRenameError = nil
        collectionRenameError = error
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

    // MARK: - Smart collection

    private var collectionBar: some View {
        HStack {
            if viewModel.isCollectionModified {
                Text("Modified")
                    .font(AppDesign.Typography.compactLabel.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.2), in: Capsule())
                    .accessibilityLabel("Collection modified")
            }
            Spacer()
            collectionActions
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
                    collectionNameDraft = collection.name
                    collectionToRename = collection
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
                Menu {
                    Picker("Sort", selection: $viewModel.sort) {
                        ForEach(WorkoutLibrarySort.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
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

            if viewModel.limits.isActive {
                limitsRow
            }

            if let summary = viewModel.plainWordSummary {
                HStack(alignment: .firstTextBaseline, spacing: AppDesign.Spacing.small) {
                    // No fixed vertical size: the inspector measures the page at
                    // its narrowest, and a long line would then make the page
                    // taller than the window.
                    Text("Searched for: \(summary)")
                    Button("Undo") { viewModel.plainWordSearch.undo(in: viewModel) }
                        .help("Go back to your words and filters")
                }
            }

            if persistedSelection.count > 1 {
                HStack {
                    bulkTagButton
                    Spacer()
                }
            }
        }
        .padding(.horizontal, AppDesign.Spacing.large)
        .padding(.vertical, AppDesign.Spacing.small)
    }

    @ViewBuilder
    private var bulkTagButton: some View {
        if persistedSelection.count > 1 {
            Button("Edit Tags for \(persistedSelection.count) Runs…") {
                openTagEditor(for: persistedSelection)
            }
        }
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

            Menu {
                // Toggles, not Buttons: the menu draws a Toggle row's check
                // mark and exposes it as the item's AX mark character, so the
                // active range is marked. Choosing a row applies its range
                // even when it is already checked.
                Toggle("All Time", isOn: dateMenuCheck(.allTime))
                Toggle("Last 30 Days", isOn: dateMenuCheck(.last30Days))
                Toggle("Last 90 Days", isOn: dateMenuCheck(.last90Days))
                Toggle("Current Calendar Year", isOn: dateMenuCheck(.currentCalendarYear))
                Toggle("Custom Date Range…", isOn: dateMenuCheck(.customRange))
            } label: {
                Text("Date")
                Text(WorkoutLibraryFilterMenuSubtitle.date(viewModel.dateFilter))
            }

            Divider()

            Toggle("Has Heart Rate", isOn: $viewModel.dataFilters.requiresHeartRate)
            Toggle("Has Corrected Elevation", isOn: $viewModel.dataFilters.requiresCorrectedElevation)
            Toggle("Has Recorded Laps", isOn: $viewModel.dataFilters.requiresRecordedLaps)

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
    /// rather than under Filters ▸ Date. From is always set. To has a
    /// checkbox: off, the range has no To date.
    private func customDateRangeRow(_ range: (start: Date, end: Date?)) -> some View {
        HStack(spacing: AppDesign.Spacing.large) {
            HStack(spacing: AppDesign.Spacing.small) {
                Text("From")
                // The label names the picker for VoiceOver.
                DatePicker(
                    selection: Binding(
                        get: { range.start },
                        set: { viewModel.pickCustomDateStart($0) }
                    ),
                    in: viewModel.customDateStartChoices,
                    displayedComponents: .date
                ) {
                    Text("Custom range start")
                }
                .labelsHidden()
            }
            .help("Limit the range to runs on or after the From date")
            HStack(spacing: AppDesign.Spacing.small) {
                Toggle("To", isOn: Binding(
                    get: { range.end != nil },
                    set: { viewModel.setCustomDateEnd($0 ? viewModel.customDateEnd : nil) }
                ))
                .toggleStyle(.checkbox)
                .help("Limit the range to runs on or before the To date")
                DatePicker(
                    selection: Binding(
                        get: { range.end ?? viewModel.customDateEnd },
                        set: { viewModel.setCustomDateEnd($0) }
                    ),
                    in: viewModel.customDateEndChoices,
                    displayedComponents: .date
                ) {
                    Text("Custom range end")
                }
                .labelsHidden()
                .disabled(range.end == nil)
            }
            Spacer()
        }
    }

    /// The active distance, elapsed time and pace limits, each with a button
    /// that removes it.
    private var limitsRow: some View {
        HStack(spacing: AppDesign.Spacing.large) {
            if let summary = viewModel.limits.distanceSummary {
                limitItem(summary) { viewModel.limits.distanceMeters = nil }
            }
            if let summary = viewModel.limits.elapsedSummary {
                limitItem(summary) { viewModel.limits.elapsedSeconds = nil }
            }
            if let summary = viewModel.limits.activePaceSummary {
                limitItem(summary) { viewModel.limits.activePaceSecondsPerKilometer = nil }
            }
            Spacer()
        }
    }

    private func limitItem(_ summary: String, remove: @escaping () -> Void) -> some View {
        HStack(spacing: AppDesign.Spacing.small) {
            Text(summary)
                .monospacedDigit()
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("Remove this limit")
            .accessibilityLabel("Remove limit: \(summary)")
        }
    }

    @ViewBuilder
    private var tagFilterMenu: some View {
        Menu {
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
        } label: {
            Text("Tags")
            Text(WorkoutLibraryFilterMenuSubtitle.tags(viewModel.tagFilter, tags: organization.tags))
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
        // Run count and date span under each name, from one pass over the
        // library entries — the same membership the filter evaluates.
        let details = RouteGroupMenuDetail.details(for: viewModel.entries)
        Menu {
            Toggle("Any Route", isOn: routeMenuCheck(.anyRoute))
                .accessibilityHint("Do not restrict by route")
            Toggle("Not on a Route", isOn: routeMenuCheck(.ungroupedOnly))
                .accessibilityHint("Show runs that are not currently on any route")
            let candidates = viewModel.routeGroups
            if !candidates.isEmpty {
                Divider()
                ForEach(candidates) { group in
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
                        Text(group.displayName)
                        if let detail = details[group.id] {
                            Text(detail.subtitle())
                        }
                    }
                    .accessibilityHint("Show only runs on this route")
                }
            }
        } label: {
            Text("Route")
            Text(WorkoutLibraryFilterMenuSubtitle.route(viewModel.routeFilter) { id in
                viewModel.routeGroups.first { $0.id == id }?.displayName
            })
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
            ContentUnavailableView {
                Text("Could not update results")
            } description: {
                Text(message)
            } actions: {
                Button("Retry") { viewModel.retryQuery() }
                    .help("Retry loading the library")
                    .accessibilityLabel("Retry loading the library")
                    .keyboardShortcut(.defaultAction)
            }
        case .ready:
            libraryTable
        }
    }

    private var emptyLibraryState: some View {
        ContentUnavailableView {
            Label("No runs yet", systemImage: "figure.run")
        } description: {
            Text("Import a GPX, TCX, FIT, or JSON file, a Strava archive, an Apple Health export, or your runs from Garmin Connect.")
        } actions: {
            VStack {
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
                Button("Import from Garmin Connect…") { Task { await appState.imports.beginGarminSetup() } }
                    .help("Download your runs from Garmin Connect with your own API key")
                    .accessibilityLabel("Import from Garmin Connect")
            }
        }
    }

    private func emptySearchState(query: String) -> some View {
        ContentUnavailableView {
            Text("No runs match “\(query)”")
        } description: {
            switch viewModel.plainWordSearch.phase {
            case .notUnderstood: plainWordExamples
            case .failed: Text(AccessibilityAnnouncementEvent.plainWordSearchFailed.message)
            case .idle, .reading, .applied: EmptyView()
            }
        } actions: {
            VStack {
                if viewModel.plainWordSearch.phase == .reading {
                    ProgressView("Turning your words into filters…")
                        .controlSize(.small)
                } else if viewModel.plainWordSearch.isOffered(in: viewModel) {
                    Button("Search in Plain Words") { viewModel.plainWordSearch.start(in: viewModel) }
                        .help("Turn these words into filters with Apple’s on-device model")
                    Text("Uses Apple Intelligence, which can misunderstand. Check the filters.")
                        .font(AppDesign.Typography.compactLabel)
                        .foregroundStyle(.secondary)
                }
                Button("Clear Search") { viewModel.clearSearch() }
                    .help("Clear search query")
                    .accessibilityLabel("Clear search query")
            }
        }
    }

    /// Sentences that ``PlainWordModelTests`` tries with the real model.
    private var plainWordExamples: some View {
        VStack(spacing: AppDesign.Spacing.small) {
            Text(AccessibilityAnnouncementEvent.plainWordSearchNotUnderstood.message)
            Text("You can say, for example:")
            Text("10 km runs under 50 minutes this year")
            Text("runs over 15 km since March")
            Text("fastest 5 km runs near Marina Bay")
        }
    }

    private var emptyFiltersState: some View {
        ContentUnavailableView {
            Text("No runs match the selected filters.")
        } actions: {
            Button("Clear Filters") { viewModel.clearFilters() }
                .help("Clear all active filters")
                .accessibilityLabel("Clear all active filters")
        }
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
                    viewModel.tableSelection = [id]
                    showsInspector = true
                    nameFocusRequest = id
                }
            } else {
                Button("Edit Details…") {}
                    .disabled(true)
                    .help("Details can only be edited for imported library workouts.")
            }
            if organization.canTag(workout) {
                Button("Edit Tags…") {
                    openTagEditor(for: [id])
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
                openTagEditor(for: persisted)
            }
        }
    }

    private func favoriteButton(for entry: WorkoutLibraryEntry) -> some View {
        let canChange = organization.canFavorite(entry)
        let action = entry.isFavorite ? Text("Remove from Favourites") : Text("Add to Favourites")
        return Button {
            Task { await organization.setFavorite(!entry.isFavorite, workoutID: entry.id) }
        } label: {
            Image(systemName: entry.isFavorite ? "star.fill" : "star")
                .foregroundStyle(entry.isFavorite ? Color.yellow : Color.secondary)
        }
        .buttonStyle(.borderless)
        .disabled(!canChange)
        .help(canChange ? action : Text("Favourites apply to imported library workouts, not bundled demos."))
        .accessibilityLabel(action)
    }

    private var libraryTable: some View {
        Table(viewModel.matchingEntries, selection: $viewModel.tableSelection, sortOrder: $viewModel.columnSort) {
            TableColumn("") { entry in
                favoriteButton(for: entry)
            }
            .width(24)

            TableColumn("Date", sortUsing: LibraryColumnSort(.date)) { entry in
                Text(Self.formatDate(entry.startDate))
                    .font(.body.monospacedDigit())
                    .accessibilityLabel(Self.formatDate(entry.startDate))
            }
            .width(min: 100, ideal: Self.dateColumnWidth)

            TableColumn("Name", sortUsing: LibraryColumnSort(.name)) { entry in
                Text(entry.displayName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(entry.notes ?? entry.displayName)
                    .accessibilityLabel(entry.displayName)
            }
            .width(min: 140, ideal: 185)

            TableColumn("Tags") { entry in
                WorkoutTagChipRow(tags: tags(of: entry.id))
            }
            .width(min: 100, ideal: 160)

            TableColumn("Distance", sortUsing: LibraryColumnSort(.distance)) { entry in
                Text(Self.formatDistance(entry.totalDistanceMeters))
                    .font(.body.monospacedDigit())
            }
            .width(min: 80, ideal: 90)

            TableColumn("Active Pace", sortUsing: LibraryColumnSort(.activePace)) { entry in
                Text(Self.formatPace(entry.activePaceSecondsPerKilometer))
                    .font(.body.monospacedDigit())
            }
            .width(min: 90, ideal: 100)

            TableColumn("Elapsed", sortUsing: LibraryColumnSort(.elapsed)) { entry in
                Text(Self.formatElapsed(entry.totalElapsedSeconds))
                    .font(.body.monospacedDigit())
            }
            .width(min: 70, ideal: 80)

            TableColumn("Source") { entry in
                Text(entry.source.displayName)
            }
            .width(min: Self.sourceColumnWidth, ideal: Self.sourceColumnWidth)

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
        .offersSelectedRows(CopiedRows.runs(viewModel.matchingEntries, selection: viewModel.tableSelection))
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

    // MARK: - Inspector

    @ViewBuilder
    private var inspector: some View {
        if let workout = inspectedWorkout, let draft = detailsEditor.draft, draft.workoutID == workout.id {
            TextUndoScope {
                WorkoutInspectorView(
                    workout: workout,
                    draft: draft,
                    tags: tags(of: workout.id),
                    isEditable: organization.canEditLibraryMetadata(workout),
                    nameFocusRequest: $nameFocusRequest,
                    editTags: { openTagEditor(for: [workout.id]) }
                )
            }
            .id(workout.id)
        } else if viewModel.tableSelection.count > 1 {
            ContentUnavailableView {
                Label("\(viewModel.tableSelection.count) runs selected", systemImage: "figure.run")
            } actions: {
                bulkTagButton
            }
        } else {
            ContentUnavailableView(
                "No Run Selected",
                systemImage: "figure.run",
                description: Text("Select a run to see its details.")
            )
        }
    }

    private func tags(of workoutID: UUID) -> [WorkoutTag] {
        guard let entry = viewModel.entry(for: workoutID) else { return [] }
        return entry.tagIDs.compactMap { viewModel.tagsByID[$0] }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: - Tag editor sheet

    @ViewBuilder
    private var tagEditorSheet: some View {
        if let ids = tagEditorWorkoutIDs {
            WorkoutTagEditorSheet(
                availableTags: organization.tags,
                workoutCount: ids.count,
                initialStates: tagStates(for: ids),
                onCancel: { tagEditorWorkoutIDs = nil },
                onSave: { add, remove in
                    let ok = await organization.updateTags(workoutIDs: ids, addTagIDs: add, removeTagIDs: remove)
                    if ok { tagEditorWorkoutIDs = nil }
                },
                onCreateTag: { name, color in
                    await organization.createTag(name: name, color: color)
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
        }
    }

    private func tagStates(for workoutIDs: Set<UUID>) -> [UUID: TagAssignmentState] {
        var result: [UUID: TagAssignmentState] = [:]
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

    // MARK: - Formatting

    private static let missing = "—"

    private static func formatDate(_ date: Date?) -> String {
        guard let date else { return missing }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    /// Wide enough for the longest date in English, Simplified Chinese and
    /// Traditional Chinese: "2026年10月10日 上午10:28" is not cut.
    static let dateColumnWidth: CGFloat = 190
    /// Fits "Apple Health", the longest source.
    static let sourceColumnWidth: CGFloat = 95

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
