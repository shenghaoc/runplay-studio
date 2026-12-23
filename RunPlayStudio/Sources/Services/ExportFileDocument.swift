import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// A SwiftUI file-export document that writes already-rendered bytes, or a
/// finished file, unchanged. The export views use it to replace AppKit save
/// panels.
struct ExportFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }

    /// Every type the app exports. The save panel adds the file extension of
    /// the exported type only if the document declares that type here.
    static var writableContentTypes: [UTType] { [.json, .commaSeparatedText, .png, .mpeg4Movie] }

    private enum Source {
        case data(Data)
        case file(URL)
    }

    private let source: Source

    init(data: Data) {
        source = .data(data)
    }

    init(fileURL: URL) {
        source = .file(fileURL)
    }

    init(configuration: ReadConfiguration) throws {
        source = .data(configuration.file.regularFileContents ?? Data())
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        switch source {
        case .data(let data): FileWrapper(regularFileWithContents: data)
        case .file(let url): try FileWrapper(url: url)
        }
    }
}

/// True when the user dismissed a file importer or exporter panel.
func isUserFilePanelCancellation(_ error: Error) -> Bool {
    let nsError = error as NSError
    return nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError
}
