import AppIntents
import Foundation

/// Finds library runs for Shortcuts and Spotlight.
///
/// Because the query lists every run, Shortcuts makes the Find Runs action,
/// and filters, sorts and limits the runs itself.
struct RunEntityQuery: EntityStringQuery, EnumerableEntityQuery {
    static let findIntentDescription: IntentDescription? = IntentDescription(
        LocalizedStringResource("Finds runs in your RunPlay Studio library by name, date, distance, time, pace, heart rate or tag.")
    )

    /// How many runs the Shortcuts picker shows before the user types.
    nonisolated static let suggestionLimit = 30

    @Dependency private var appState: AppState

    /// The runs with these IDs. A deleted run is left out, so the system
    /// reports that it no longer exists.
    func entities(for identifiers: [UUID]) async throws -> [RunEntity] {
        let runs = Dictionary(uniqueKeysWithValues: await appState.libraryRuns().map { ($0.id, $0) })
        return identifiers.compactMap { runs[$0] }
    }

    func allEntities() async throws -> [RunEntity] {
        await appState.libraryRuns()
    }

    func entities(matching string: String) async throws -> [RunEntity] {
        await appState.libraryRuns().filter { $0.matches(string) }
    }

    /// The newest runs.
    func suggestedEntities() async throws -> [RunEntity] {
        Array(await appState.libraryRuns().prefix(Self.suggestionLimit))
    }
}
