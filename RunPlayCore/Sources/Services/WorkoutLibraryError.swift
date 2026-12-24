import Foundation

/// Errors that can occur during workout library operations.
public enum WorkoutLibraryError: Error, LocalizedError, Equatable {
    /// The library's store cannot be opened or read.
    case libraryUnreadable(String)
    /// The store has no data for this workout, or the library does not list it.
    case workoutMissing(UUID)
    /// The workout's data cannot be decoded, or carries another workout's ID.
    case workoutCorrupted(UUID, String)
    /// A write to the store failed; nothing was changed.
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .libraryUnreadable(let detail):
            return coreLocalized("The library cannot be read: \(detail)")
        case .workoutMissing(let id):
            return coreLocalized("Workout data missing for ID: \(id.uuidString)")
        case .workoutCorrupted(let id, let detail):
            return coreLocalized("Workout \(id.uuidString) corrupted: \(detail)")
        case .writeFailed(let detail):
            return coreLocalized("Write failed: \(detail)")
        }
    }
}
