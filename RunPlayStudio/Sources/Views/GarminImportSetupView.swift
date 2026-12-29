import SwiftUI

/// The first step of a Garmin Connect import in the import screen: the API key
/// and the first day to import.
struct GarminImportSetupView: View {
    let setup: GarminImportSetup
    let isRemovingKey: Bool
    let onContinue: (_ newKey: String?, _ startDate: Date) -> Void
    let onRemoveKey: () async -> Void
    let onCancel: () -> Void

    @State private var key = ""
    @State private var isReplacingKey = false
    @State private var startDate: Date

    private static let keyPage = URL(string: "https://connect.garmin.com/app/settings/personalApiToken")

    init(
        setup: GarminImportSetup, isRemovingKey: Bool, onContinue: @escaping (String?, Date) -> Void,
        onRemoveKey: @escaping () async -> Void, onCancel: @escaping () -> Void
    ) {
        self.setup = setup
        self.isRemovingKey = isRemovingKey
        self.onContinue = onContinue
        self.onRemoveKey = onRemoveKey
        self.onCancel = onCancel
        _startDate = State(initialValue: setup.startDate)
    }

    private var needsKey: Bool { !setup.hasKey || setup.isKeyRejected || isReplacingKey }
    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.large) {
            Text("Import from Garmin Connect")
                .font(AppDesign.Typography.heading2)
                .accessibilityAddTraits(.isHeader)
            if setup.hasKey, !isReplacingKey {
                savedKey
            }
            if needsKey {
                keyEntry
            }
            DatePicker("Runs since", selection: $startDate, in: ...Date(), displayedComponents: .date)
            Text("The app asks Garmin for the list of your runs from this day and downloads the new ones. It uploads nothing.")
                .font(AppDesign.Typography.secondary)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(isRemovingKey)
                Button("Continue") { onContinue(needsKey ? trimmedKey : nil, startDate) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(isRemovingKey || (needsKey && trimmedKey.isEmpty))
            }
        }
        .padding(AppDesign.Spacing.large)
        .frame(width: 420)
    }

    private var savedKey: some View {
        HStack {
            if setup.isKeyRejected {
                Text("Garmin did not accept the API key in your keychain.")
            } else {
                Text("Your API key is saved in your keychain.")
            }
            Spacer()
            if !setup.isKeyRejected {
                Button("Replace…") { isReplacingKey = true }
                    .accessibilityLabel("Replace the API key")
            }
            Button("Remove", role: .destructive) { Task { await onRemoveKey() } }
                .accessibilityLabel("Remove the API key")
        }
        .disabled(isRemovingKey)
    }

    private var keyEntry: some View {
        VStack(alignment: .leading, spacing: AppDesign.Spacing.small) {
            SecureField("API key", text: $key)
            Text("Make a personal API key on Garmin’s website and paste it here. It is kept only in your keychain.")
                .font(AppDesign.Typography.secondary)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let page = Self.keyPage {
                Link("Open Garmin’s API key page", destination: page)
            }
        }
    }
}
