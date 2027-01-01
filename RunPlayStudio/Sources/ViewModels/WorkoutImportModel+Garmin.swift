import Foundation
import RunPlayCore

/// The first step of a Garmin Connect import: the key and the start date.
struct GarminImportSetup {
    /// Whether a key is in the keychain.
    var hasKey: Bool
    /// Whether Garmin refused the key in the keychain.
    var isKeyRejected: Bool
    /// The first day to import.
    var startDate: Date
}

// Import from Garmin Connect. After the setup it is a scan and an import like
// those of an archive.
extension WorkoutImportModel {

    /// Open the import screen on the Garmin setup.
    func beginGarminSetup() async {
        await waitForOpenedFiles()
        guard host?.operationState == .idle, !isPresentingImportSession, storeActor != nil, garminService != nil else { return }
        // The day of the newest run from Garmin, or one year ago.
        let newest = storedWorkouts.filter { $0.importProvenance?.provider == .garminConnect }
            .compactMap(\.metadata.startDate).max()
        let yearAgo = Calendar.current.date(byAdding: .year, value: -1, to: Date())
        garminSetup = GarminImportSetup(
            hasKey: garminKeyStore.hasKey(),
            isKeyRejected: wasGarminKeyRejected,
            startDate: newest ?? yearAgo ?? Date()
        )
    }

    /// List the runs from `startDate` on. A `newKey` replaces the saved key.
    func beginGarminScan(newKey: String?, from startDate: Date) {
        guard garminSetup != nil, !isRemovingGarminKey, host?.operationState == .idle, let garminService else { return }
        garminSetup = nil
        let keyStore = garminKeyStore
        startScan(named: BatchImportSession.garminName) { [weak self] in
            let key = try await Self.garminKey(newKey, in: keyStore)
            try Task.checkCancellation()
            guard let key else { throw GarminConnectError.keyRejected }
            await garminService.client.use(key: key)
            do {
                let scan = try await garminService.scan(from: startDate, existingWorkouts: self?.storedWorkouts ?? [])
                self?.wasGarminKeyRejected = false
                return BatchImportSession(fileURL: nil, source: .garminConnect(scan))
            } catch GarminConnectError.keyRejected {
                self?.wasGarminKeyRejected = true
                throw GarminConnectError.keyRejected
            }
        }
    }

    /// Saves `newKey`, or reads the saved key. Off the main actor, because
    /// macOS can ask the user first.
    @concurrent
    private nonisolated static func garminKey(_ newKey: String?, in store: GarminKeyStore) async throws -> String? {
        guard let newKey else { return try store.load() }
        try store.save(newKey)
        return newKey
    }

    @concurrent
    private nonisolated static func removeKey(in store: GarminKeyStore) async throws { try store.remove() }

    /// Delete the saved key, and forget it in memory.
    func removeGarminKey() async {
        guard !isRemovingGarminKey else { return }
        isRemovingGarminKey = true
        defer { isRemovingGarminKey = false }
        do {
            try await Self.removeKey(in: garminKeyStore)
            wasGarminKeyRejected = false
            garminSetup?.hasKey = false
            garminSetup?.isKeyRejected = false
        } catch {
            garminSetup = nil
            reportImportFailure(error.localizedDescription)
        }
        await garminService?.client.forgetKey()
    }
}
