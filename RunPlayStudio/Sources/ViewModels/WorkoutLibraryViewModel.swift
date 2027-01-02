import Foundation
import Observation
import RunPlayCore
import SwiftUI

/// UI-facing load state for the All Runs workspace.
enum WorkoutLibraryLoadState: Equatable {
    case idle
    case loading
    case ready
    case emptyLibrary
    case emptySearch(query: String)
    case emptyFilters
    case failed(String)
}

/// Whether All Runs is showing the manual query or a smart collection.
public enum WorkoutLibraryQueryContext: Equatable, Hashable, Sendable {
    case manual
    case smartCollection(id: UUID, isModified: Bool)
}

/// Session-only snapshot of the ordinary All Runs query.
private struct ManualQuerySnapshot: Equatable {
    var searchText: String
    var sort: WorkoutLibrarySort
    var favoriteFilter: WorkoutLibraryFavoriteFilter
    var sourceFilter: WorkoutLibrarySourceFilter
    var dateFilter: WorkoutLibraryDateFilter
    var customDateStart: Date
    var customDateEnd: Date
    var dataFilters: WorkoutLibraryDataFilters
    var tagFilter: WorkoutLibraryTagFilter
    var routeFilter: WorkoutLibraryRouteFilter
    var limits: WorkoutLibraryLimits
}

/// Dedicated view model for All Runs search, filter, sort, and result state.
///
/// Keeps heavy query work out of `AppState`. Search documents are in-memory only.
@Observable
final class WorkoutLibraryViewModel {
    private(set) var entries: [WorkoutLibraryEntry] = []
    private(set) var resultIDs: [UUID] = []
    private(set) var totalCount: Int = 0
    private(set) var filteredCount: Int = 0
    private(set) var loadState: WorkoutLibraryLoadState = .idle
    private(set) var favoriteIDs: Set<UUID> = []
    private(set) var tags: [WorkoutTag] = []
    private(set) var smartCollections: [WorkoutSmartCollection] = []
    /// Route groups used by the route filter menu (names resolve here).
    private(set) var routeGroups: [WorkoutRouteGroup] = []
    private(set) var queryContext: WorkoutLibraryQueryContext = .manual

    var searchText: String = "" {
        didSet { handleQueryMutation() }
    }
    var sort: WorkoutLibrarySort = .dateNewest {
        didSet { handleQueryMutation() }
    }
    var favoriteFilter: WorkoutLibraryFavoriteFilter = .all {
        didSet { handleQueryMutation() }
    }
    var sourceFilter: WorkoutLibrarySourceFilter = .all {
        didSet { handleQueryMutation() }
    }
    var dateFilter: WorkoutLibraryDateFilter = .allTime {
        didSet { handleQueryMutation() }
    }
    var customDateStart: Date = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date() {
        didSet { handleQueryMutation() }
    }
    var customDateEnd: Date = Date() {
        didSet { handleQueryMutation() }
    }
    var dataFilters: WorkoutLibraryDataFilters = .none {
        didSet { handleQueryMutation() }
    }
    var tagFilter: WorkoutLibraryTagFilter = .anyTags {
        didSet { handleQueryMutation() }
    }
    var routeFilter: WorkoutLibraryRouteFilter = .anyRoute {
        didSet { handleQueryMutation() }
    }
    var limits: WorkoutLibraryLimits = .none {
        didSet { handleQueryMutation() }
    }

    /// Multi-select table selection (Command/Shift-click).
    var tableSelection: Set<UUID> = []

    private var documents: [UUID: WorkoutLibrarySearchDocument] = [:]
    private var entryByID: [UUID: WorkoutLibraryEntry] = [:]
    private var tagAssignmentsByWorkout: [UUID: Set<UUID>] = [:]
    private var routeGroupIDByWorkout: [UUID: UUID] = [:]
    /// Merged-away groups seen in this session, following chained merges.
    private var mergedRouteGroupTargets: [UUID: UUID] = [:]
    @ObservationIgnored
    var queryTask: Task<Void, Never>?
    private var queryGeneration: UInt64 = 0
    private var lastPublishedKey: QueryCacheKey?
    private var isBatchingQueryChanges = false
    private var isApplyingSavedQuery = false
    /// The working query as it was when the open collection last matched it.
    private var unmodifiedQuery: WorkoutLibrarySavedQuery?
    private var manualQuerySnapshot: ManualQuerySnapshot?
    private let queryService: any WorkoutLibraryQuerying
    let calendar: Calendar
    let plainWordSearch: PlainWordSearch
    private let announcementPolicy: AccessibilityAnnouncementPolicy
    /// Injected clock for relative filters (tests).
    var nowProvider: () -> Date = { Date() }
    /// Test seam: called on the main actor after a query result is published.
    var onQueryPublished: (() -> Void)?

    init(
        queryService: any WorkoutLibraryQuerying = WorkoutLibraryQueryService(),
        calendar: Calendar = .current,
        plainWordReader: PlainWordReader = .onDevice,
        announcementPolicy: AccessibilityAnnouncementPolicy
    ) {
        self.queryService = queryService
        self.calendar = calendar
        plainWordSearch = PlainWordSearch(reader: plainWordReader)
        self.announcementPolicy = announcementPolicy
    }

    deinit {
        queryTask?.cancel()
    }

    // MARK: - Library revisions

    /// Replace the full library used by All Runs (import, load, batch commit).
    func replaceLibrary(
        workouts: [WorkoutSummary],
        favoriteIDs: Set<UUID>,
        organization: WorkoutLibraryOrganizationSnapshot = .empty
    ) {
        self.favoriteIDs = favoriteIDs
        applyOrganizationSnapshot(organization, schedule: false)
        rebuildEntries(from: workouts)
        // Re-apply active collection query if still present.
        if case .smartCollection(let id, _) = queryContext {
            if let collection = smartCollections.first(where: { $0.id == id }) {
                if case .smartCollection(_, true) = queryContext {
                    // Keep modified working query; only refresh results.
                    scheduleQuery(force: true)
                } else {
                    applySavedQuery(collection.query, markUnmodifiedCollectionID: id)
                }
                return
            } else {
                // Collection deleted externally — return to manual without clobbering snapshot.
                queryContext = .manual
            }
        }
        scheduleQuery(force: true)
    }

    /// Apply a single workout mutation (metadata) without full rebuild of unrelated documents.
    func applyWorkoutUpdate(_ workout: WorkoutSummary) {
        guard let index = entries.firstIndex(where: { $0.id == workout.id }) else {
            return
        }
        let tagIDs = tagAssignmentsByWorkout[workout.id] ?? []
        let entry = WorkoutLibraryEntry.make(
            from: workout,
            libraryIndex: entries[index].libraryIndex,
            isFavorite: favoriteIDs.contains(workout.id),
            tagIDs: tagIDs,
            tagsByID: tagsByID,
            routeGroupID: routeGroupIDByWorkout[workout.id]
        )
        entries[index] = entry
        entryByID[entry.id] = entry
        documents[entry.id] = WorkoutLibrarySearchDocument.make(from: entry, calendar: calendar)
        scheduleQuery(force: true)
    }

    func applyFavoriteChange(workoutID: UUID, isFavorite: Bool) {
        if isFavorite {
            favoriteIDs.insert(workoutID)
        } else {
            favoriteIDs.remove(workoutID)
        }
        if let index = entries.firstIndex(where: { $0.id == workoutID }) {
            let updated = entries[index].withFavorite(isFavorite)
            entries[index] = updated
            entryByID[updated.id] = updated
        }
        scheduleQuery(force: true)
    }

    func applyTagDefinitions(_ tags: [WorkoutTag]) {
        let oldByID = tagsByID
        self.tags = tags
        let newByID = tagsByID

        // Rebuild documents only for workouts whose assigned tag names changed.
        var affected: Set<UUID> = []
        for (workoutID, tagIDs) in tagAssignmentsByWorkout {
            for tagID in tagIDs {
                let oldName = oldByID[tagID]?.name
                let newName = newByID[tagID]?.name
                if oldName != newName {
                    affected.insert(workoutID)
                    break
                }
            }
        }
        if !affected.isEmpty {
            rebuildTagsOnEntries(workoutIDs: affected)
            // Color-only changes do not need a query rerun for text search.
            scheduleQuery(force: true)
        }
    }

    func applyWorkoutTagChange(workoutID: UUID, tagIDs: Set<UUID>) {
        if tagIDs.isEmpty {
            tagAssignmentsByWorkout.removeValue(forKey: workoutID)
        } else {
            tagAssignmentsByWorkout[workoutID] = tagIDs
        }
        rebuildTagsOnEntries(workoutIDs: [workoutID])
        scheduleQuery(force: true)
    }

    func applyBulkWorkoutTagChange(changes: [UUID: Set<UUID>]) {
        guard !changes.isEmpty else { return }
        for (workoutID, tagIDs) in changes {
            if tagIDs.isEmpty {
                tagAssignmentsByWorkout.removeValue(forKey: workoutID)
            } else {
                tagAssignmentsByWorkout[workoutID] = tagIDs
            }
        }
        rebuildTagsOnEntries(workoutIDs: Set(changes.keys))
        scheduleQuery(force: true)
    }

    func applySmartCollectionChange(_ collections: [WorkoutSmartCollection]) {
        smartCollections = collections
        guard case .smartCollection(let id, let modified) = queryContext else { return }
        if let collection = collections.first(where: { $0.id == id }) {
            if !modified {
                // Name-only or external update while unmodified: re-sync query.
                applySavedQuery(collection.query, markUnmodifiedCollectionID: id)
            }
        } else {
            // Collection deleted — leave current working filters as manual.
            queryContext = .manual
            manualQuerySnapshot = nil
        }
    }

    func applyOrganizationSnapshot(
        _ organization: WorkoutLibraryOrganizationSnapshot,
        schedule: Bool = true
    ) {
        tags = organization.tags
        smartCollections = organization.smartCollections
        tagAssignmentsByWorkout = organization.tagIDsByWorkout
        routeGroups = organization.routeGroups
        var mappedRouteGroupIDs: [UUID: UUID] = [:]
        mappedRouteGroupIDs.reserveCapacity(organization.routeGroupAssignments.count)
        for assignment in organization.routeGroupAssignments {
            if let groupID = assignment.groupID {
                mappedRouteGroupIDs[assignment.workoutID] = groupID
            }
        }
        routeGroupIDByWorkout = mappedRouteGroupIDs
        if schedule {
            // Entries may already exist (e.g. live organisation-only update).
            rebuildTagsOnEntries(workoutIDs: Set(entries.map(\.id)))
            rebuildRouteMembershipOnEntries()
            scheduleQuery(force: true)
        }
    }

    /// Record a completed merge so live filters and queries restored from a
    /// snapshot still naming the source resolve to the surviving target.
    func redirectMergedRouteGroup(sourceID: UUID, into targetID: UUID) {
        var targets = mergedRouteGroupTargets
        for (source, currentTarget) in targets where currentTarget == sourceID {
            targets[source] = targetID
        }
        targets[sourceID] = targetID
        mergedRouteGroupTargets = targets
        let redirected = Self.redirectingMergedGroup(
            from: routeFilter,
            known: routeGroups,
            mergedTargets: targets
        )
        if redirected != routeFilter {
            // The open collection follows the merge too, so it is not edited.
            if unmodifiedQuery?.filter.route == routeFilter { unmodifiedQuery?.filter.route = redirected }
            isBatchingQueryChanges = true
            routeFilter = redirected
            isBatchingQueryChanges = false
        }
    }

    /// The route filter, and the merges it follows.
    struct RouteFilterState {
        let filter: WorkoutLibraryRouteFilter
        /// Whether the filter is that of All Runs, not of an open collection.
        let isManual: Bool
        let mergedTargets: [UUID: UUID]
    }

    var routeFilterState: RouteFilterState {
        RouteFilterState(
            filter: routeFilter,
            isManual: queryContext == .manual,
            mergedTargets: mergedRouteGroupTargets
        )
    }

    /// Forgets the merges recorded since `earlier`, and brings its filter back
    /// unless the user has changed the filter since `later`.
    func restoreRouteFilter(_ earlier: RouteFilterState, ifStill later: RouteFilterState) {
        mergedRouteGroupTargets = earlier.mergedTargets
        // A collection opened since has put the filter of All Runs aside. One
        // that was open before holds a filter that the edit did not change.
        if earlier.isManual, earlier.filter != later.filter, manualQuerySnapshot?.routeFilter == later.filter {
            manualQuerySnapshot?.routeFilter = earlier.filter
        }
        var restored = routeFilter == later.filter ? earlier.filter : routeFilter
        // An open collection shows what it holds now, whenever it was opened.
        if case .smartCollection(let id, false) = queryContext,
           let collection = smartCollections.first(where: { $0.id == id }) {
            restored = Self.redirectingMergedGroup(
                from: collection.query.filter.route,
                known: routeGroups,
                mergedTargets: mergedRouteGroupTargets
            )
            unmodifiedQuery?.filter.route = restored
        }
        guard restored != routeFilter else { return }
        isBatchingQueryChanges = true
        routeFilter = restored
        isBatchingQueryChanges = false
        scheduleQuery(force: true)
    }

    /// Re-apply current route-group membership onto existing entries after an
    /// organization-only update (pass result, manual mutation).
    private func rebuildRouteMembershipOnEntries() {
        guard !entries.isEmpty else { return }
        var rebuilt = false
        for index in entries.indices {
            let id = entries[index].id
            let membership = routeGroupIDByWorkout[id]
            if entries[index].routeGroupID != membership {
                entries[index] = entries[index].withRouteGroupID(membership)
                entryByID[id] = entries[index]
                rebuilt = true
            }
        }
        if rebuilt {
            // A route filter restricting to a removed group must not keep
            // matching nothing silently. A merged-away group follows its
            // surviving target.
            if case .group(let groupID) = routeFilter,
               !routeGroups.contains(where: { $0.id == groupID }) {
                let redirected = Self.redirectingMergedGroup(
                    from: routeFilter,
                    known: routeGroups,
                    mergedTargets: mergedRouteGroupTargets
                )
                if redirected != routeFilter {
                    isBatchingQueryChanges = true
                    routeFilter = redirected
                    isBatchingQueryChanges = false
                }
            }
        }
    }

    func removeWorkout(id: UUID) {
        favoriteIDs.remove(id)
        tagAssignmentsByWorkout.removeValue(forKey: id)
        routeGroupIDByWorkout.removeValue(forKey: id)
        entries.removeAll { $0.id == id }
        entryByID.removeValue(forKey: id)
        documents.removeValue(forKey: id)
        for i in entries.indices {
            if entries[i].libraryIndex != i {
                let updated = entries[i].withLibraryIndex(i)
                entries[i] = updated
                entryByID[updated.id] = updated
            }
        }
        tableSelection.remove(id)
        scheduleQuery(force: true)
    }

    func entry(for id: UUID) -> WorkoutLibraryEntry? {
        entryByID[id]
    }

    var tagsByID: [UUID: WorkoutTag] {
        Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
    }

    var matchingEntries: [WorkoutLibraryEntry] {
        resultIDs.compactMap { entryByID[$0] }
    }

    var activeFilterCount: Int {
        currentFilter.activeFilterCount
    }

    var hasActiveSearchOrFilters: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !currentFilter.isDefault
    }

    var activeSmartCollection: WorkoutSmartCollection? {
        guard case .smartCollection(let id, _) = queryContext else { return nil }
        return smartCollections.first { $0.id == id }
    }

    var isCollectionModified: Bool {
        if case .smartCollection(_, true) = queryContext { return true }
        return false
    }

    func clearSearch() {
        searchText = ""
    }

    func clearFilters() {
        updateQueryState {
            favoriteFilter = .all
            sourceFilter = .all
            dateFilter = .allTime
            dataFilters = .none
            tagFilter = .anyTags
            routeFilter = .anyRoute
            limits = .none
        }
    }

    func clearSearchAndFilters() {
        updateQueryState {
            searchText = ""
            favoriteFilter = .all
            sourceFilter = .all
            dateFilter = .allTime
            dataFilters = .none
            tagFilter = .anyTags
            routeFilter = .anyRoute
            limits = .none
        }
    }

    /// Show the complete favourites collection from the sidebar overflow action.
    func showAllFavorites() {
        // Favourites destination is a manual All Runs query.
        if case .smartCollection = queryContext {
            returnToManualQuery(clearSnapshot: true)
        }
        updateQueryState {
            searchText = ""
            favoriteFilter = .favoritesOnly
            sourceFilter = .all
            dateFilter = .allTime
            dataFilters = .none
            tagFilter = .anyTags
            routeFilter = .anyRoute
            limits = .none
        }
    }

    /// Replace the search, filters and sort order in one update.
    func replaceQuery(searchText: String, filter: WorkoutLibraryFilter, sort: WorkoutLibrarySort) {
        updateQueryState {
            self.searchText = searchText
            self.sort = sort
            favoriteFilter = filter.favorite
            sourceFilter = filter.source
            dataFilters = filter.data
            tagFilter = filter.tags
            routeFilter = filter.route
            limits = filter.limits ?? .none
            (customDateStart, customDateEnd) = rememberedCustomDates(for: filter.date)
            dateFilter = filter.date
        }
    }

    func announce(_ event: AccessibilityAnnouncementEvent) {
        announcementPolicy.handle(event)
    }

    func retryQuery() {
        scheduleQuery(force: true)
    }

    // MARK: - Smart collection navigation

    /// Open a smart collection from the sidebar or manager.
    func openSmartCollection(id: UUID) {
        guard let collection = smartCollections.first(where: { $0.id == id }) else { return }
        if case .manual = queryContext {
            manualQuerySnapshot = captureManualSnapshot()
        } else if case .smartCollection(let currentID, _) = queryContext, currentID != id {
            // Switching collections does not overwrite the stashed manual query.
        }
        applySavedQuery(collection.query, markUnmodifiedCollectionID: id)
    }

    /// Return to ordinary All Runs, restoring the stashed manual query when present.
    ///
    /// When `clearSnapshot` is true (normal All Runs exit from a collection), the
    /// snapshot is consumed so a later All Runs selection cannot overwrite live
    /// manual edits with a stale stash.
    func returnToManualQuery(clearSnapshot: Bool = false) {
        queryContext = .manual
        if let snapshot = manualQuerySnapshot {
            applySnapshot(snapshot)
        } else {
            scheduleQuery(force: true)
        }
        if clearSnapshot {
            manualQuerySnapshot = nil
        }
    }

    /// Restore the saved query of the active collection.
    func revertActiveCollection() {
        guard case .smartCollection(let id, true) = queryContext,
              let collection = smartCollections.first(where: { $0.id == id }) else {
            return
        }
        applySavedQuery(collection.query, markUnmodifiedCollectionID: id)
    }

    /// Capture the current working query as a saved query.
    func currentSavedQuery() -> WorkoutLibrarySavedQuery {
        WorkoutLibrarySavedQuery.capture(
            searchText: searchText,
            filter: currentFilter,
            sort: sort
        )
    }

    /// Live runtime query for the current All Runs context (manual query or
    /// the active smart collection's working query), for scope-following
    /// features such as Trends.
    func currentRuntimeQuery() -> WorkoutLibraryQuery {
        WorkoutLibraryQuery(
            searchText: searchText,
            filter: currentFilter,
            sort: sort,
            now: nowProvider(),
            calendar: calendar
        )
    }

    /// Search documents backing the entries, for scope-following features.
    var searchDocuments: [UUID: WorkoutLibrarySearchDocument] {
        documents
    }

    /// Apply one Trends period as the All Runs date filter, preserving the
    /// current search/tag scope. Editing a smart collection this way marks it
    /// Modified through the normal query-mutation path.
    ///
    /// `end` is the period's exclusive end instant; it is stepped back one
    /// second so the query service's inclusive end-of-day normalization lands
    /// exactly on the period boundary.
    func applyTrendsPeriodFilter(start: Date, end: Date) {
        updateQueryState {
            dateFilter = .custom(start: start, end: end.addingTimeInterval(-1))
            customDateStart = start
            customDateEnd = end.addingTimeInterval(-1)
        }
    }

    // MARK: - Custom date range row

    /// The From and To dates that the row under the All Runs controls edits,
    /// or nil while the date filter is a preset. `end` is nil while the range
    /// has no To date.
    var customDateRange: (start: Date, end: Date?)? {
        guard case .custom(let start, let end) = dateFilter else { return nil }
        return (start, end)
    }

    /// The dates the From picker offers: none after the To day. The query
    /// compares calendar days, so a range may start and end on the same day.
    var customDateStartChoices: ClosedRange<Date> {
        guard let end = customDateRange?.end,
              let day = calendar.dateInterval(of: .day, for: end) else {
            return Date.distantPast...Date.distantFuture
        }
        // The day's own interval is right across a daylight-saving change,
        // including on a day that starts at 01:00.
        return Date.distantPast...max(Date.distantPast, day.end.addingTimeInterval(-1))
    }

    /// The dates the To picker offers: none before the From day.
    var customDateEndChoices: ClosedRange<Date> {
        guard let start = customDateRange?.start else { return Date.distantPast...Date.distantFuture }
        return min(calendar.startOfDay(for: start), Date.distantFuture)...Date.distantFuture
    }

    /// Pick the From date of the custom range. A date after the To day
    /// becomes the last second of that day.
    func pickCustomDateStart(_ date: Date) {
        guard let range = customDateRange else { return }
        let start = min(date, customDateStartChoices.upperBound)
        guard start != range.start else { return }
        updateQueryState {
            customDateStart = start
            customDateEnd = max(customDateEnd, calendar.startOfDay(for: start))
            dateFilter = .custom(start: start, end: range.end)
        }
    }

    /// Pick the To date of the custom range, or nil for a range with no To
    /// date. A date before the From day becomes the start of that day.
    func setCustomDateEnd(_ date: Date?) {
        guard let range = customDateRange else { return }
        let end = date.map { max($0, customDateEndChoices.lowerBound) }
        guard end != range.end else { return }
        updateQueryState {
            // With To off, its picker keeps the date the range had.
            customDateEnd = end ?? range.end ?? customDateEnd
            dateFilter = .custom(start: range.start, end: end)
        }
    }

    /// After a successful Update Collection persistence, mark unmodified and sync.
    func markActiveCollectionUpdated(_ collection: WorkoutSmartCollection) {
        if let index = smartCollections.firstIndex(where: { $0.id == collection.id }) {
            smartCollections[index] = collection
        } else {
            smartCollections.append(collection)
        }
        queryContext = .smartCollection(id: collection.id, isModified: false)
        unmodifiedQuery = currentSavedQuery()
    }

    /// After creating a collection from the current query, open it unmodified.
    func didCreateSmartCollection(_ collection: WorkoutSmartCollection) {
        if let index = smartCollections.firstIndex(where: { $0.id == collection.id }) {
            smartCollections[index] = collection
        } else {
            smartCollections.append(collection)
        }
        // Stash the pre-collection manual working query once, then pin this
        // collection as the active (unmodified) context. Filters already match
        // the saved query because creation captured `currentSavedQuery()`.
        if case .manual = queryContext {
            manualQuerySnapshot = captureManualSnapshot()
        }
        queryContext = .smartCollection(id: collection.id, isModified: false)
        unmodifiedQuery = currentSavedQuery()
    }

    func didDeleteSmartCollection(id: UUID) {
        smartCollections.removeAll { $0.id == id }
        if case .smartCollection(let activeID, _) = queryContext, activeID == id {
            // Keep working filters as the new manual query.
            queryContext = .manual
            manualQuerySnapshot = nil
        }
    }

    // MARK: - Private

    var currentFilter: WorkoutLibraryFilter {
        // Keep the optional bounds captured by a saved query. The date picker
        // state is only a UI editing aid; rebuilding every custom filter from
        // it would turn a one-sided persisted range into a two-sided range.
        let date = dateFilter
        return WorkoutLibraryFilter(
            favorite: favoriteFilter,
            date: date,
            source: sourceFilter,
            data: dataFilters,
            tags: tagFilter,
            route: routeFilter,
            limits: limits.isActive ? limits : nil
        )
    }

    private func captureManualSnapshot() -> ManualQuerySnapshot {
        ManualQuerySnapshot(
            searchText: searchText,
            sort: sort,
            favoriteFilter: favoriteFilter,
            sourceFilter: sourceFilter,
            dateFilter: dateFilter,
            customDateStart: customDateStart,
            customDateEnd: customDateEnd,
            dataFilters: dataFilters,
            tagFilter: tagFilter,
            routeFilter: routeFilter,
            limits: limits
        )
    }

    private func applySnapshot(_ snapshot: ManualQuerySnapshot) {
        updateQueryState {
            searchText = snapshot.searchText
            sort = snapshot.sort
            favoriteFilter = snapshot.favoriteFilter
            sourceFilter = snapshot.sourceFilter
            dateFilter = snapshot.dateFilter
            customDateStart = snapshot.customDateStart
            customDateEnd = snapshot.customDateEnd
            dataFilters = snapshot.dataFilters
            limits = snapshot.limits
            tagFilter = Self.droppingDeletedTags(from: snapshot.tagFilter, known: tags)
            routeFilter = Self.redirectingMergedGroup(
                from: snapshot.routeFilter,
                known: routeGroups,
                mergedTargets: mergedRouteGroupTargets
            )
        }
    }

    /// A snapshot taken before a tag was deleted still names it. Drop the
    /// deleted IDs as deleting a tag does for the live filter, so the
    /// restored filter and its menu subtitle agree.
    static func droppingDeletedTags(
        from filter: WorkoutLibraryTagFilter,
        known tags: [WorkoutTag]
    ) -> WorkoutLibraryTagFilter {
        guard case .selected(let tagIDs, let match) = filter else { return filter }
        let remaining = tagIDs.filter { id in tags.contains { $0.id == id } }
        return remaining.isEmpty ? .anyTags : .selected(tagIDs: remaining, match: match)
    }

    /// A snapshot or saved collection made before a route group was merged
    /// or removed still names it. Resolve a merged-away group to its target;
    /// only an otherwise removed group falls back to Any Route.
    static func redirectingMergedGroup(
        from filter: WorkoutLibraryRouteFilter,
        known groups: [WorkoutRouteGroup],
        mergedTargets: [UUID: UUID]
    ) -> WorkoutLibraryRouteFilter {
        guard case .group(let groupID) = filter else { return filter }
        var resolved = groupID
        var visited = Set<UUID>()
        while let target = mergedTargets[resolved], visited.insert(resolved).inserted {
            resolved = target
        }
        if resolved != groupID {
            return groups.contains(where: { $0.id == resolved }) ? .group(resolved) : .anyRoute
        }
        return groups.contains(where: { $0.id == groupID }) ? filter : .anyRoute
    }

    /// The custom dates to remember for `filter`: a custom range's own
    /// dates, and for a range with no To date the remembered one, not before
    /// the From day. For a preset, the current remembered dates.
    private func rememberedCustomDates(
        for filter: WorkoutLibraryDateFilter
    ) -> (start: Date, end: Date) {
        guard case .custom(let start, let end) = filter else {
            return (customDateStart, customDateEnd)
        }
        return (start, end ?? max(customDateEnd, calendar.startOfDay(for: start)))
    }

    private func applySavedQuery(
        _ query: WorkoutLibrarySavedQuery,
        markUnmodifiedCollectionID id: UUID
    ) {
        isApplyingSavedQuery = true
        isBatchingQueryChanges = true
        searchText = query.searchText
        sort = query.sort
        favoriteFilter = query.filter.favorite
        sourceFilter = query.filter.source
        dataFilters = query.filter.data
        tagFilter = query.filter.tags
        limits = query.filter.limits ?? .none
        // A collection can still name a group since merged or removed; a
        // merged-away group resolves to its target.
        routeFilter = Self.redirectingMergedGroup(
            from: query.filter.route,
            known: routeGroups,
            mergedTargets: mergedRouteGroupTargets
        )
        if case .custom = query.filter.date {
            let remembered = rememberedCustomDates(for: query.filter.date)
            customDateStart = remembered.start
            customDateEnd = remembered.end
        }
        dateFilter = query.filter.date
        queryContext = .smartCollection(id: id, isModified: false)
        unmodifiedQuery = currentSavedQuery()
        isBatchingQueryChanges = false
        isApplyingSavedQuery = false
        scheduleQuery(force: true)
    }

    private func handleQueryMutation() {
        guard !isBatchingQueryChanges else { return }
        markCollectionModifiedIfNeeded()
        scheduleQuery()
    }

    /// SwiftUI controls also write back the value they show, for example the
    /// date pickers after Revert. Only a query that differs from the
    /// collection's makes the collection Modified.
    private func markCollectionModifiedIfNeeded() {
        guard !isApplyingSavedQuery, case .smartCollection(let id, false) = queryContext,
              currentSavedQuery() != unmodifiedQuery else { return }
        queryContext = .smartCollection(id: id, isModified: true)
    }

    private func rebuildEntries(from workouts: [WorkoutSummary]) {
        var built: [WorkoutLibraryEntry] = []
        built.reserveCapacity(workouts.count)
        var docs: [UUID: WorkoutLibrarySearchDocument] = [:]
        var byID: [UUID: WorkoutLibraryEntry] = [:]
        let tagMap = tagsByID
        for (index, workout) in workouts.enumerated() {
            let tagIDs = tagAssignmentsByWorkout[workout.id] ?? []
            let entry = WorkoutLibraryEntry.make(
                from: workout,
                libraryIndex: index,
                isFavorite: favoriteIDs.contains(workout.id),
                tagIDs: tagIDs,
                tagsByID: tagMap,
                routeGroupID: routeGroupIDByWorkout[workout.id]
            )
            built.append(entry)
            byID[entry.id] = entry
            docs[entry.id] = WorkoutLibrarySearchDocument.make(from: entry, calendar: calendar)
        }
        entries = built
        entryByID = byID
        documents = docs
        totalCount = built.count
    }

    private func rebuildTagsOnEntries(workoutIDs: Set<UUID>) {
        let tagMap = tagsByID
        for id in workoutIDs {
            guard let index = entries.firstIndex(where: { $0.id == id }) else { continue }
            let tagIDs = tagAssignmentsByWorkout[id] ?? []
            let names = WorkoutLibraryEntry.orderedTagNames(tagIDs: tagIDs, tagsByID: tagMap)
            let updated = entries[index].withTags(tagIDs: tagIDs, tagNames: names)
            entries[index] = updated
            entryByID[id] = updated
            documents[id] = WorkoutLibrarySearchDocument.make(from: updated, calendar: calendar)
        }
    }

    /// Whether `key` is the published query and its result is on screen.
    private func isPublished(_ key: QueryCacheKey) -> Bool {
        key == lastPublishedKey && (loadState == .ready || loadState == .emptyLibrary
            || loadState == .emptySearch(query: searchText) || loadState == .emptyFilters)
    }

    /// A query keeps the previous results on screen while it runs; any other
    /// state shows loading.
    private func showLoadingUnlessShowingResults() {
        switch loadState {
        case .ready, .emptySearch, .emptyFilters:
            break
        case .idle, .loading, .emptyLibrary, .failed:
            loadState = .loading
        }
    }

    private func scheduleQuery(force: Bool = false) {
        guard !isBatchingQueryChanges else { return }

        plainWordSearch.libraryWillQuery(currentSavedQuery(), collectionID: activeCollectionID)
        queryTask?.cancel()
        queryGeneration &+= 1
        let generation = queryGeneration

        let query = WorkoutLibraryQuery(
            searchText: searchText,
            filter: currentFilter,
            sort: sort,
            now: nowProvider(),
            calendar: calendar
        )
        let key = QueryCacheKey(
            entries: entries,
            query: query,
            context: queryContext
        )
        if !force, isPublished(key) {
            return
        }

        let snapshotEntries = entries
        let snapshotDocs = documents
        let service = queryService

        if snapshotEntries.isEmpty {
            resultIDs = []
            filteredCount = 0
            totalCount = 0
            loadState = .emptyLibrary
            lastPublishedKey = key
            tableSelection = []
            announcementPolicy.handle(.queryResultPublished(count: 0))
            onQueryPublished?()
            return
        }

        showLoadingUnlessShowingResults()

        queryTask = Task { [weak self] in
            do {
                let result = try await service.execute(
                    entries: snapshotEntries,
                    documents: snapshotDocs,
                    query: query
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.queryGeneration == generation else { return }
                    self.publish(result: result, key: key)
                }
            } catch is CancellationError {
                // Superseded.
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.queryGeneration == generation else { return }
                    self.loadState = .failed(error.localizedDescription)
                }
            }
        }
    }

    /// Publish one query after a related set of search/filter mutations.
    private func updateQueryState(_ update: () -> Void) {
        isBatchingQueryChanges = true
        update()
        isBatchingQueryChanges = false
        markCollectionModifiedIfNeeded()
        scheduleQuery(force: true)
    }

    private func publish(result: WorkoutLibraryQueryResult, key: QueryCacheKey) {
        resultIDs = result.matchingIDs
        totalCount = result.totalCount
        filteredCount = result.filteredCount
        lastPublishedKey = key

        if result.totalCount == 0 {
            loadState = .emptyLibrary
        } else if result.filteredCount == 0 {
            let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                loadState = .emptySearch(query: trimmed)
            } else {
                loadState = .emptyFilters
            }
        } else {
            loadState = .ready
        }

        // Drop stale table selection when rows leave the result set.
        let matching = Set(result.matchingIDs)
        tableSelection = tableSelection.intersection(matching)
        announcementPolicy.handle(
            .queryResultPublished(count: result.filteredCount)
        )
        onQueryPublished?()
    }

    /// Cache key covering IDs, metadata/tag revisions, favourites, and full query.
    struct QueryCacheKey: Hashable {
        struct EntryRevision: Hashable {
            let id: UUID
            let nameNotesRevision: String
            let tagRevision: String
            let isFavorite: Bool
            let libraryIndex: Int
        }

        let revisions: [EntryRevision]
        let searchText: String
        let filter: WorkoutLibraryFilter
        let sort: WorkoutLibrarySort
        let nowHour: Int
        let context: WorkoutLibraryQueryContext

        init(
            entries: [WorkoutLibraryEntry],
            query: WorkoutLibraryQuery,
            context: WorkoutLibraryQueryContext
        ) {
            self.revisions = entries.map {
                EntryRevision(
                    id: $0.id,
                    nameNotesRevision: $0.nameNotesRevision,
                    tagRevision: $0.tagRevision,
                    isFavorite: $0.isFavorite,
                    libraryIndex: $0.libraryIndex
                )
            }
            self.searchText = query.searchText
            self.filter = query.filter
            self.sort = query.sort
            self.nowHour = Int(query.now.timeIntervalSince1970 / 3600)
            self.context = context
        }
    }
}
