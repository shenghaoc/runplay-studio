import RunPlayCore
import SwiftUI

/// The All Runs inspector of one run: its name, notes, tags and source.
struct WorkoutInspectorView: View {
    let workout: WorkoutSummary
    @Bindable var draft: WorkoutDetailsDraft
    let tags: [WorkoutTag]
    /// False for a bundled demo.
    let isEditable: Bool
    /// The run whose name "Edit Details…" asked to edit.
    @Binding var nameFocusRequest: UUID?
    let editTags: () -> Void

    @FocusState private var focusedField: Field?

    private enum Field { case name, notes }

    var body: some View {
        Form {
            Section("Name") {
                TextField("Workout name", text: $draft.name, prompt: Text(workout.displayName))
                    .labelsHidden()
                    .focused($focusedField, equals: .name)
                    .onSubmit { focusedField = nil }
                    .disabled(!isEditable)
            }
            Section("Notes") {
                TextEditor(text: $draft.notes)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 100)
                    .focused($focusedField, equals: .notes)
                    .accessibilityLabel("Workout notes")
                    .disabled(!isEditable)
                if let error = draft.validationError ?? draft.saveError {
                    Text(error)
                        .foregroundStyle(.red)
                }
                if !isEditable {
                    Text("Details can only be edited for imported library workouts.")
                        .foregroundStyle(.secondary)
                }
            }
            Section("Tags") {
                WorkoutTagChipRow(tags: tags)
                Button("Edit Tags…", action: editTags)
                    .disabled(!isEditable)
                    .help(isEditable
                        ? Text("Edit tags for the selected library workout(s)")
                        : Text("Tags apply to imported library workouts, not bundled demos."))
            }
            Section("Source") {
                sourceDetails
            }
        }
        .formStyle(.grouped)
        .onChange(of: focusedField) { earlier, _ in
            if earlier != nil { draft.endEditing() }
        }
        .task(id: nameFocusRequest) {
            guard nameFocusRequest == workout.id else { return }
            focusedField = .name
            nameFocusRequest = nil
        }
    }

    @ViewBuilder
    private var sourceDetails: some View {
        if let date = workout.metadata.startDate {
            LabeledContent("Date", value: date.formatted(date: .abbreviated, time: .shortened))
        }
        LabeledContent("Format", value: workout.source.displayName)
        if let origin = workout.importProvenance?.provider.displayName {
            LabeledContent("Imported From", value: origin)
        }
        if let filename = workout.importProvenance?.originalFilename {
            LabeledContent("File", value: filename)
        }
        LabeledContent("Device", value: workout.metadata.deviceName ?? studioLocalized("Unavailable"))
    }
}

private extension WorkoutImportProvider {
    /// Nil when the library does not know how the run came in.
    var displayName: String? {
        switch self {
        case .singleFile: studioLocalized("Single file")
        case .stravaBulkExport: studioLocalized("Strava archive")
        case .appleHealthExport: studioLocalized("Apple Health export")
        case .garminConnect: BatchImportSession.garminName
        case .fitMultiSessionFile: studioLocalized("FIT file with several sessions")
        case .unknown: nil
        }
    }
}
