import AppIntents
import Foundation
import RunPlayCore
import UniformTypeIdentifiers

/// Imports run files into the library, for example from a folder automation in
/// Shortcuts. It runs in the background and shows nothing in the app.
struct ImportRunIntent: AppIntent {
    static let title = LocalizedStringResource("Import Run")
    static let description = IntentDescription(LocalizedStringResource(
        "Imports GPX, TCX or FIT files into your RunPlay Studio library and returns the new runs. A run that is already in the library is skipped."
    ))
    static let supportedModes: IntentModes = .background

    /// Any file type: another app can declare its own type for .fit or .tcx.
    /// `RunFile` checks the file name.
    @Parameter(title: "Files", supportedContentTypes: [.data])
    var files: [IntentFile]

    @Dependency private var appState: AppState

    func perform() async throws -> some IntentResult & ReturnsValue<[RunEntity]> {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ImportRun-\(UUID().uuidString)", isDirectory: true)
        return .result(value: try await Self.importRuns(files, into: appState, copiesIn: folder))
    }

    /// Imports the files. Copies of files without a place on disk go in
    /// `folder`, which is deleted at the end. A file that cannot be copied does
    /// not stop the others.
    static func importRuns(
        _ files: [IntentFile], into appState: AppState, copiesIn folder: URL
    ) async throws -> [RunEntity] {
        defer { try? FileManager.default.removeItem(at: folder) }
        var runFiles: [RunFile] = []
        var rejected: [String] = []
        for (index, file) in files.enumerated() {
            do {
                if let runFile = try await RunFile(file, copiesInto: folder.appendingPathComponent(String(index))) {
                    runFiles.append(runFile)
                } else {
                    rejected.append(studioLocalized("\(file.filename): this is not a GPX, TCX or FIT file."))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                rejected.append(RunFilesImportError.failure(of: file.filename, reason: error.localizedDescription))
            }
        }
        return try await appState.importRunsFromOutside(runFiles, rejected: rejected)
    }
}

/// A file that a shortcut passes, on disk and with a supported extension.
nonisolated struct RunFile: Sendable {
    let url: URL
    var name: String { url.lastPathComponent }

    static let supportedExtensions: Set<String> = ["gpx", "tcx", "fit"]

    init(url: URL) { self.url = url }

    /// The file itself, or a copy of its data in `folder` when it has no file
    /// on disk. Nil for another kind of file.
    @concurrent
    init?(_ file: IntentFile, copiesInto folder: URL) async throws {
        if let url = file.fileURL, Self.supportedExtensions.contains(url.pathExtension.lowercased()) {
            self.url = url
            return
        }
        // The name comes from outside, so it must not name another folder.
        var name = (file.filename as NSString).lastPathComponent
        if !Self.supportedExtensions.contains((name as NSString).pathExtension.lowercased()) {
            guard let type = file.type?.preferredFilenameExtension, Self.supportedExtensions.contains(type) else { return nil }
            name += "." + type
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appendingPathComponent(name)
        try file.data.write(to: url)
    }
}

/// Which files `ImportRunIntent` could not import, and why. The other files
/// are in the library.
nonisolated struct RunFilesImportError: Error, Equatable, CustomLocalizedStringResourceConvertible {
    var failures: [String]
    var importedCount: Int

    /// The line for one file. A reason that names the file stands alone.
    static func failure(of name: String, reason: String) -> String {
        reason.contains(name) ? reason : studioLocalized("\(name): \(reason)")
    }

    var message: String {
        let imported = importedCount > 0 ? [studioLocalized("Imported \(importedCount) runs.")] : []
        return (failures + imported).joined(separator: "\n")
    }

    /// The text is translated already, so it is its own key.
    var localizedStringResource: LocalizedStringResource {
        LocalizedStringResource(stringLiteral: message)
    }
}
