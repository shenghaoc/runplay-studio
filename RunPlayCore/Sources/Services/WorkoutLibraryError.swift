import Foundation

/// Errors that can occur during workout library operations.
public enum WorkoutLibraryError: Error, LocalizedError, Equatable {
    /// The manifest file is missing or unreadable.
    case manifestMissing(String)
    /// The manifest data is corrupted.
    case manifestCorrupted(String)
    /// A workout file referenced by the manifest is missing.
    case workoutFileMissing(UUID)
    /// A workout file is corrupted and cannot be decoded.
    case workoutCorrupted(UUID, String)
    /// A file write failed.
    case writeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .manifestMissing(let detail):
            return coreLocalized("Library manifest missing: \(detail)")
        case .manifestCorrupted(let detail):
            return coreLocalized("Library manifest corrupted: \(detail)")
        case .workoutFileMissing(let id):
            return coreLocalized("Workout file missing for ID: \(id.uuidString)")
        case .workoutCorrupted(let id, let detail):
            return coreLocalized("Workout \(id.uuidString) corrupted: \(detail)")
        case .writeFailed(let detail):
            return coreLocalized("Write failed: \(detail)")
        }
    }
}
