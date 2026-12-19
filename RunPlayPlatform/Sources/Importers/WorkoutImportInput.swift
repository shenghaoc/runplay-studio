import Foundation
import RunPlayCore

/// Platform-neutral data-based import request.
///
/// Prefer this over temporary files when activity bytes already live in memory
/// (e.g. archive entries). URL-based import remains supported and delegates
/// here after local-file validation.
public struct WorkoutImportInput: Sendable {
    public let data: Data
    /// Lowercase file extension without a leading dot (e.g. `"gpx"`, `"fit"`).
    public let fileExtension: String
    public let suggestedName: String
    public let provenance: WorkoutImportProvenance?

    public init(
        data: Data,
        fileExtension: String,
        suggestedName: String,
        provenance: WorkoutImportProvenance? = nil
    ) {
        self.data = data
        self.fileExtension = fileExtension.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        self.suggestedName = suggestedName
        self.provenance = provenance
    }
}

extension WorkoutImporting {
    /// The bytes and workout name of a local workout file, as every file
    /// importer reads them: the URL is checked, the read stops at the source
    /// byte limit, and the workout takes the file's name without its extension.
    func localFileSource(at url: URL) throws -> (data: Data, suggestedName: String) {
        try validateLocalFile(url)
        let data = try readBoundedSourceData(at: url)
        return (data, url.deletingPathExtension().lastPathComponent)
    }

    /// The bytes and workout name of an in-memory import, as every file
    /// importer checks them: the byte count must be within the source limit,
    /// and the workout takes the suggested name without its extension, or
    /// "Imported Run" when the caller suggests none.
    func inMemorySource(_ input: WorkoutImportInput) throws -> (data: Data, suggestedName: String) {
        try WorkoutImportResourceLimits.validateSourceByteCount(input.data.count)
        return (
            input.data,
            input.suggestedName.isEmpty
                ? platformLocalized("Imported Run")
                : (input.suggestedName as NSString).deletingPathExtension
        )
    }
}
