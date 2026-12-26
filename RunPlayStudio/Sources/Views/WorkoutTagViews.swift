import SwiftUI
import RunPlayCore

// MARK: - Color mapping

extension WorkoutTagColor {
    /// Light/dark presentation colors (supplemental to the tag name).
    var swiftUIColor: Color {
        switch self {
        case .blue: return .blue
        case .cyan: return .teal
        case .green: return .green
        case .yellow: return .yellow
        case .orange: return .orange
        case .red: return .red
        case .purple: return .purple
        case .gray: return .gray
        }
    }

    var displayName: String {
        switch self {
        case .blue: return studioLocalized("Blue")
        case .cyan: return studioLocalized("Cyan")
        case .green: return studioLocalized("Green")
        case .yellow: return studioLocalized("Yellow")
        case .orange: return studioLocalized("Orange")
        case .red: return studioLocalized("Red")
        case .purple: return studioLocalized("Purple")
        case .gray: return studioLocalized("Gray")
        }
    }
}

// MARK: - Chip

/// Compact native tag chip: visible name + supplemental color.
struct WorkoutTagChip: View {
    let name: String
    let color: WorkoutTagColor
    var isCompact: Bool = true

    var body: some View {
        Text(name)
            .font(isCompact ? AppDesign.Typography.compactLabel : .caption.weight(.medium))
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, isCompact ? 6 : 8)
            .padding(.vertical, isCompact ? 2 : 3)
            .background(color.swiftUIColor.opacity(0.22), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(color.swiftUIColor.opacity(0.55), lineWidth: 1)
            )
            .foregroundStyle(.primary)
            .accessibilityLabel("Tag \(name)")
            .help(name)
    }
}

/// Bounded chip row for table cells and summaries.
struct WorkoutTagChipRow: View {
    let tags: [WorkoutTag]
    var limit: Int = WorkoutLibraryEntry.visibleTagChipLimit

    var body: some View {
        if tags.isEmpty {
            Text("—")
                .foregroundStyle(.secondary)
                .accessibilityLabel("No tags")
        } else {
            HStack(spacing: 4) {
                ForEach(tags.prefix(limit)) { tag in
                    WorkoutTagChip(name: tag.name, color: tag.color)
                }
                if tags.count > limit {
                    Text("+\(tags.count - limit)")
                        .font(AppDesign.Typography.compactLabel)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("\(tags.count - limit) more tags")
                }
            }
            .help(tags.map(\.name).joined(separator: ", "))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(tags.map(\.name).joined(separator: ", "))
        }
    }
}

// MARK: - Single tag editor

struct WorkoutTagEditorSheet: View {
    let availableTags: [WorkoutTag]
    let initialSelected: Set<UUID>
    let title: String
    let onCancel: () -> Void
    /// Saves the ticked tags, and closes the sheet when that worked.
    let onSave: (Set<UUID>) async -> Void
    /// Creates a tag in the library. Nil when that failed.
    let onCreateTag: (String, WorkoutTagColor) async -> WorkoutTag?
    let onManageTags: () -> Void
    @Binding var errorMessage: String?

    @State private var selected: Set<UUID>
    @State private var search = ""
    @State private var newTagName = ""
    @State private var newTagColor: WorkoutTagColor = .default
    /// True while a tag is created or the ticks are saved. One waits for the
    /// other: a save must not close the sheet before a new tag is ticked.
    @State private var isBusy = false
    @FocusState private var isNamingTag: Bool

    init(
        availableTags: [WorkoutTag],
        initialSelected: Set<UUID>,
        title: String = studioLocalized("Edit Tags"),
        onCancel: @escaping () -> Void,
        onSave: @escaping (Set<UUID>) async -> Void,
        onCreateTag: @escaping (String, WorkoutTagColor) async -> WorkoutTag?,
        onManageTags: @escaping () -> Void,
        errorMessage: Binding<String?>
    ) {
        self.availableTags = availableTags
        self.initialSelected = initialSelected
        self.title = title
        self.onCancel = onCancel
        self.onSave = onSave
        self.onCreateTag = onCreateTag
        self.onManageTags = onManageTags
        self._errorMessage = errorMessage
        _selected = State(initialValue: initialSelected)
    }

    private func matchesSearch(_ tag: WorkoutTag) -> Bool {
        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty
            || WorkoutOrganizationNameFolding.fold(tag.name).contains(WorkoutOrganizationNameFolding.fold(trimmed))
    }

    private var canCreateTag: Bool {
        !isBusy && !newTagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A new tag is ticked, and the other ticks stay. After a failure the
    /// name stays, so it can be corrected.
    private func createTag() {
        isBusy = true
        Task {
            defer { isBusy = false }
            guard let tag = await onCreateTag(newTagName, newTagColor) else { return }
            selected.insert(tag.id)
            newTagName = ""
            newTagColor = .default
            if !matchesSearch(tag) { search = "" }
        }
    }

    private func save() {
        isBusy = true
        Task {
            await onSave(selected)
            isBusy = false
        }
    }

    private var isChanged: Bool {
        selected != initialSelected
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.medium) {
            Text(title)
                .font(.title2.weight(.semibold))

            TextField("Search tags", text: $search)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Search tags")

            List {
                ForEach(availableTags.filter(matchesSearch)) { tag in
                    Toggle(isOn: Binding(
                        get: { selected.contains(tag.id) },
                        set: { on in
                            if on { selected.insert(tag.id) } else { selected.remove(tag.id) }
                        }
                    )) {
                        HStack {
                            WorkoutTagChip(name: tag.name, color: tag.color, isCompact: false)
                            Spacer()
                        }
                    }
                    .toggleStyle(.checkbox)
                    .accessibilityLabel("\(tag.name) tag")
                }
            }
            .frame(minHeight: 220)

            HStack {
                TextField("New tag name", text: $newTagName)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("New tag name")
                    .focused($isNamingTag)
                Picker("Color", selection: $newTagColor) {
                    ForEach(WorkoutTagColor.allCases, id: \.self) { color in
                        Text(color.displayName).tag(color)
                    }
                }
                .frame(width: 120)
                // Return in the name field creates the tag; elsewhere it saves.
                Button("Create", action: createTag)
                    .keyboardShortcut(isNamingTag ? .defaultAction : nil)
                    .disabled(!canCreateTag)
            }

            Button("Manage Tags…", action: onManageTags)

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .font(.callout)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(isNamingTag ? nil : .defaultAction)
                    .disabled(!isChanged || isBusy)
            }
        }
        .padding(AppDesign.Spacing.large)
        .frame(minWidth: 420, minHeight: 420)
    }
}

// MARK: - Bulk tag editor (tri-state)

enum BulkTagState: Equatable {
    case allApplied
    case noneApplied
    case mixed
}

struct BulkWorkoutTagEditorSheet: View {
    let availableTags: [WorkoutTag]
    let workoutCount: Int
    /// Initial state per tag ID.
    let initialStates: [UUID: BulkTagState]
    let onCancel: () -> Void
    /// The tags to add to every run and the tags to remove from every run. A tag
    /// whose state did not change is in neither.
    let onSave: (_ add: Set<UUID>, _ remove: Set<UUID>) -> Void
    @Binding var errorMessage: String?

    @State private var states: [UUID: BulkTagState]

    init(
        availableTags: [WorkoutTag],
        workoutCount: Int,
        initialStates: [UUID: BulkTagState],
        onCancel: @escaping () -> Void,
        onSave: @escaping (_ add: Set<UUID>, _ remove: Set<UUID>) -> Void,
        errorMessage: Binding<String?>
    ) {
        self.availableTags = availableTags
        self.workoutCount = workoutCount
        self.initialStates = initialStates
        self.onCancel = onCancel
        self.onSave = onSave
        self._errorMessage = errorMessage
        _states = State(initialValue: initialStates)
    }

    private var isChanged: Bool {
        states != initialStates
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.medium) {
            Text("Edit Tags for \(workoutCount) Runs")
                .font(.title2.weight(.semibold))

            Text("Mixed tags are applied to all selected runs when activated.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            List {
                ForEach(availableTags) { tag in
                    // A native checkbox draws and announces the mixed state.
                    Toggle(sources: checkboxSources(for: tag.id), isOn: \.self) {
                        WorkoutTagChip(name: tag.name, color: tag.color, isCompact: false)
                    }
                    .toggleStyle(.checkbox)
                    .accessibilityLabel(tag.name)
                    .accessibilityHint("Activate to change assignment for all selected runs")
                }
            }
            .frame(minHeight: 240)

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .font(.callout)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { commit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isChanged)
            }
        }
        .padding(AppDesign.Spacing.large)
        .frame(minWidth: 440, minHeight: 420)
    }

    /// Two bindings whose agreement is the tag's state: both on for all
    /// runs, both off for none, one of each for mixed. `Toggle(sources:)`
    /// shows that as checked, unchecked or mixed, and writes every source,
    /// so choosing a mixed tag applies it to all runs.
    private func checkboxSources(for tagID: UUID) -> [Binding<Bool>] {
        let state = states[tagID] ?? .noneApplied
        // Binding wants a Sendable setter; a main-actor closure is one.
        let set: @MainActor (Bool) -> Void = { states[tagID] = $0 ? .allApplied : .noneApplied }
        return [
            Binding(get: { state != .noneApplied }, set: set),
            Binding(get: { state == .allApplied }, set: set),
        ]
    }

    private func commit() {
        var add = Set<UUID>()
        var remove = Set<UUID>()
        for tag in availableTags {
            let initial = initialStates[tag.id] ?? .noneApplied
            let final = states[tag.id] ?? .noneApplied
            if final == initial { continue }
            switch final {
            case .allApplied:
                add.insert(tag.id)
            case .noneApplied:
                remove.insert(tag.id)
            case .mixed:
                break
            }
        }
        onSave(add, remove)
    }
}

// MARK: - Manage tags

struct ManageTagsSheet: View {
    let tags: [WorkoutTag]
    let assignmentCounts: [UUID: Int]
    let onClose: () -> Void
    let onCreate: (String, WorkoutTagColor) async -> Bool
    let onUpdate: (UUID, String, WorkoutTagColor) async -> Bool
    let onDelete: (UUID) async -> Bool
    let onReorder: ([UUID]) async -> Bool
    @Binding var errorMessage: String?

    /// Create-row draft. Kept separate from edit so Return/default-action
    /// never submits the wrong form, and canceling an edit cannot pollute Create.
    @State private var createName = ""
    @State private var createColor: WorkoutTagColor = .default
    @State private var editName = ""
    @State private var editColor: WorkoutTagColor = .default
    @State private var editingID: UUID?
    @State private var tagPendingDelete: WorkoutTag?
    @State private var orderedIDs: [UUID]
    @State private var reorderGeneration = 0

    init(
        tags: [WorkoutTag],
        assignmentCounts: [UUID: Int],
        onClose: @escaping () -> Void,
        onCreate: @escaping (String, WorkoutTagColor) async -> Bool,
        onUpdate: @escaping (UUID, String, WorkoutTagColor) async -> Bool,
        onDelete: @escaping (UUID) async -> Bool,
        onReorder: @escaping ([UUID]) async -> Bool,
        errorMessage: Binding<String?>
    ) {
        self.tags = tags
        self.assignmentCounts = assignmentCounts
        self.onClose = onClose
        self.onCreate = onCreate
        self.onUpdate = onUpdate
        self.onDelete = onDelete
        self.onReorder = onReorder
        self._errorMessage = errorMessage
        _orderedIDs = State(initialValue: tags.map(\.id))
    }

    private var orderedTags: [WorkoutTag] {
        let byID = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
        return orderedIDs.compactMap { byID[$0] }
    }

    private var canCreateTag: Bool {
        editingID == nil
            && !createName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canSaveEdit: Bool {
        !editName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.medium) {
            Text("Manage Tags")
                .font(.title2.weight(.semibold))

            HStack {
                TextField("New tag name", text: $createName)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("New tag name")
                    .disabled(editingID != nil)
                Picker("Color", selection: $createColor) {
                    ForEach(WorkoutTagColor.allCases, id: \.self) { color in
                        Text(color.displayName).tag(color)
                    }
                }
                .frame(width: 120)
                .disabled(editingID != nil)
                Button("Create") {
                    Task {
                        let ok = await onCreate(createName, createColor)
                        if ok {
                            createName = ""
                            createColor = .default
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canCreateTag)
            }

            List {
                ForEach(orderedTags) { tag in
                    HStack {
                        if editingID == tag.id {
                            TextField("Name", text: $editName)
                                .textFieldStyle(.roundedBorder)
                            Picker("Color", selection: $editColor) {
                                ForEach(WorkoutTagColor.allCases, id: \.self) { color in
                                    Text(color.displayName).tag(color)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 100)
                            Button("Save") {
                                Task {
                                    let ok = await onUpdate(tag.id, editName, editColor)
                                    if ok {
                                        editingID = nil
                                        editName = ""
                                        editColor = .default
                                    }
                                }
                            }
                            .keyboardShortcut(.defaultAction)
                            .disabled(!canSaveEdit)
                            Button("Cancel") {
                                editingID = nil
                                editName = ""
                                editColor = .default
                            }
                        } else {
                            WorkoutTagChip(name: tag.name, color: tag.color, isCompact: false)
                            Text("\(assignmentCounts[tag.id] ?? 0) runs")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Edit") {
                                editingID = tag.id
                                editName = tag.name
                                editColor = tag.color
                            }
                            .disabled(editingID != nil)
                            Button("Delete", role: .destructive) {
                                tagPendingDelete = tag
                            }
                            .disabled(editingID != nil)
                        }
                    }
                }
                .onMove { source, destination in
                    let previous = orderedIDs
                    orderedIDs.move(fromOffsets: source, toOffset: destination)
                    let requested = orderedIDs
                    reorderGeneration &+= 1
                    let generation = reorderGeneration
                    Task {
                        let succeeded = await onReorder(requested)
                        if !succeeded, generation == reorderGeneration {
                            orderedIDs = previous
                        }
                    }
                }
            }
            .frame(minHeight: 260)

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .font(.callout)
            }

            HStack {
                Spacer()
                Button("Done", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(AppDesign.Spacing.large)
        .frame(minWidth: 480, minHeight: 460)
        .onChange(of: tags.map(\.id)) { _, newIDs in
            // Keep local order in sync when tags are created externally.
            let missing = newIDs.filter { !orderedIDs.contains($0) }
            orderedIDs.append(contentsOf: missing)
            orderedIDs.removeAll { !newIDs.contains($0) }
        }
        .alert("Delete Tag", item: $tagPendingDelete) { tag in
            Button("Cancel", role: .cancel) {}
            Button("Delete Tag", role: .destructive) {
                Task { _ = await onDelete(tag.id) }
            }
        } message: { tag in
            let count = assignmentCounts[tag.id] ?? 0
            Text(
                studioLocalized("Remove “\(tag.name)” from \(count) runs?")
                    + " " + studioLocalized("Smart collections that use this tag will drop that criterion.")
                    + " " + studioLocalized("Workouts themselves will not be deleted.")
            )
        }
    }
}

// MARK: - Save / manage smart collections

struct SaveSmartCollectionSheet: View {
    let suggestedSummary: String
    let onCancel: () -> Void
    let onSave: (String) -> Void
    @Binding var errorMessage: String?

    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.medium) {
            Text("Save as Smart Collection")
                .font(.title2.weight(.semibold))

            Text("Saves the current search, filters, tags, and sort. Membership updates automatically.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Text(suggestedSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Query summary: \(suggestedSummary)")

            TextField("Collection name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .accessibilityLabel("Collection name")

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .font(.callout)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { onSave(name) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(AppDesign.Spacing.large)
        .frame(minWidth: 420)
        .onAppear { focused = true }
    }
}

struct ManageSmartCollectionsSheet: View {
    let collections: [WorkoutSmartCollection]
    let tagsByID: [UUID: WorkoutTag]
    let onClose: () -> Void
    let onOpen: (UUID) -> Void
    let onRename: (UUID, String) async -> Bool
    let onDelete: (UUID) async -> Bool
    let onReorder: ([UUID]) async -> Bool
    @Binding var errorMessage: String?

    @State private var orderedIDs: [UUID]
    @State private var renamingID: UUID?
    @State private var renameDraft = ""
    @State private var pendingDelete: WorkoutSmartCollection?
    @State private var reorderGeneration = 0

    init(
        collections: [WorkoutSmartCollection],
        tagsByID: [UUID: WorkoutTag],
        onClose: @escaping () -> Void,
        onOpen: @escaping (UUID) -> Void,
        onRename: @escaping (UUID, String) async -> Bool,
        onDelete: @escaping (UUID) async -> Bool,
        onReorder: @escaping ([UUID]) async -> Bool,
        errorMessage: Binding<String?>
    ) {
        self.collections = collections
        self.tagsByID = tagsByID
        self.onClose = onClose
        self.onOpen = onOpen
        self.onRename = onRename
        self.onDelete = onDelete
        self.onReorder = onReorder
        self._errorMessage = errorMessage
        _orderedIDs = State(initialValue: collections.map(\.id))
    }

    private var orderedCollections: [WorkoutSmartCollection] {
        let byID = Dictionary(uniqueKeysWithValues: collections.map { ($0.id, $0) })
        return orderedIDs.compactMap { byID[$0] }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.medium) {
            Text("Smart Collections")
                .font(.title2.weight(.semibold))

            if orderedCollections.isEmpty {
                Text("No smart collections yet. Save the current All Runs query to create one.")
                    .foregroundStyle(.secondary)
            } else {
                List {
                    ForEach(orderedCollections) { collection in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                if renamingID == collection.id {
                                    TextField("Name", text: $renameDraft)
                                        .textFieldStyle(.roundedBorder)
                                    Button("Save") {
                                        Task {
                                            let ok = await onRename(collection.id, renameDraft)
                                            if ok {
                                                renamingID = nil
                                                renameDraft = ""
                                            }
                                        }
                                    }
                                    .keyboardShortcut(.defaultAction)
                                    .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                    Button("Cancel") {
                                        renamingID = nil
                                        renameDraft = ""
                                    }
                                } else {
                                    Text(collection.name)
                                        .font(.headline)
                                    Spacer()
                                    Button("Open") {
                                        onOpen(collection.id)
                                        onClose()
                                    }
                                    Button("Rename") {
                                        renamingID = collection.id
                                        renameDraft = collection.name
                                    }
                                    Button("Delete", role: .destructive) {
                                        pendingDelete = collection
                                    }
                                }
                            }
                            Text(
                                WorkoutSmartCollectionQuerySummary.make(
                                    query: collection.query,
                                    tagsByID: tagsByID
                                )
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        }
                        .padding(.vertical, 2)
                    }
                    .onMove { source, destination in
                        let previous = orderedIDs
                        orderedIDs.move(fromOffsets: source, toOffset: destination)
                        let requested = orderedIDs
                        reorderGeneration &+= 1
                        let generation = reorderGeneration
                        Task {
                            let succeeded = await onReorder(requested)
                            if !succeeded, generation == reorderGeneration {
                                orderedIDs = previous
                            }
                        }
                    }
                }
                .frame(minHeight: 280)
            }

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .font(.callout)
            }

            HStack {
                Spacer()
                Button("Done", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(AppDesign.Spacing.large)
        .frame(minWidth: 520, minHeight: 440)
        .onChange(of: collections.map(\.id)) { _, newIDs in
            let missing = newIDs.filter { !orderedIDs.contains($0) }
            orderedIDs.append(contentsOf: missing)
            orderedIDs.removeAll { !newIDs.contains($0) }
        }
        .alert("Delete Smart Collection", item: $pendingDelete) { collection in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                Task { _ = await onDelete(collection.id) }
            }
        } message: { collection in
            Text("Delete “\(collection.name)”? Workouts and tags are not affected.")
        }
    }
}
